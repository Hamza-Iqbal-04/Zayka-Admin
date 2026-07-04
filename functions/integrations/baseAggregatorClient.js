"use strict";

/**
 * baseAggregatorClient.js
 * ========================
 * Shared, production-grade HTTP infrastructure for all aggregator API clients.
 *
 * Features:
 *   - Per-aggregator OAuth2 token cache (in-memory, TTL-aware, avoids hammering token endpoints)
 *   - Circuit breaker (in-process state + Firestore persistence for cross-invocation continuity)
 *   - In-process rate limiter with 429-backoff handling
 *   - Axios-based HTTP with per-request timeout, structured error classification
 *   - Input/output schema validation helpers
 *   - Comprehensive structured logging
 */

const axios = require("axios");
const { logger } = require("firebase-functions");
const admin = require("firebase-admin");

// ─────────────────────────────────────────────────────────────────────────────
// Constants
// ─────────────────────────────────────────────────────────────────────────────

const DEFAULT_TIMEOUT_MS = 12000;        // 12s — generous but bounded
const DEFAULT_MAX_RETRIES = 3;
const DEFAULT_RETRY_BASE_DELAY_MS = 800;
const DEFAULT_RETRY_MAX_DELAY_MS = 10000;

// Circuit breaker thresholds
const CB_FAILURE_THRESHOLD = 5;          // Open circuit after N consecutive failures
const CB_HALF_OPEN_AFTER_MS = 60000;     // Try again after 60s in open state
const CB_FIRESTORE_SYNC_INTERVAL_MS = 30000; // Persist CB state every 30s

// Rate limiting — conservative client-side limits
// These are well below any real aggregator's server-side limits
const RATE_LIMIT_WINDOW_MS = 60000;      // 1 minute window
const RATE_LIMIT_MAX_REQUESTS = 30;      // 30 requests/min per aggregator

// ─────────────────────────────────────────────────────────────────────────────
// Token Cache
// ─────────────────────────────────────────────────────────────────────────────

/** @type {Map<string, {token: string, expiresAt: number}>} */
const _tokenCache = new Map();

/**
 * Get a cached token for the given cache key, or null if expired/missing.
 * @param {string} cacheKey
 * @returns {{token: string, expiresAt: number} | null}
 */
function getCachedToken(cacheKey) {
    const cached = _tokenCache.get(cacheKey);
    if (!cached) return null;
    // Expire 3 minutes early to avoid edge-case expirations mid-request
    if (Date.now() >= cached.expiresAt - 180000) {
        _tokenCache.delete(cacheKey);
        return null;
    }
    return cached;
}

/**
 * Store a token in the cache.
 * @param {string} cacheKey
 * @param {string} token
 * @param {number} expiresInSeconds  - Token TTL in seconds (from API response)
 */
function setCachedToken(cacheKey, token, expiresInSeconds) {
    const expiresAt = Date.now() + (expiresInSeconds * 1000);
    _tokenCache.set(cacheKey, { token, expiresAt });
}

/**
 * Invalidate a specific token cache entry (e.g., on 401 response).
 * @param {string} cacheKey
 */
function invalidateCachedToken(cacheKey) {
    _tokenCache.delete(cacheKey);
}

// ─────────────────────────────────────────────────────────────────────────────
// Circuit Breaker
// ─────────────────────────────────────────────────────────────────────────────

/**
 * In-process circuit breaker state per aggregator.
 * @type {Map<string, {state: 'closed'|'open'|'half-open', failures: number, openedAt: number, lastSyncAt: number}>}
 */
const _circuitBreakers = new Map();

function _getOrCreateCircuitBreaker(aggregatorId) {
    if (!_circuitBreakers.has(aggregatorId)) {
        _circuitBreakers.set(aggregatorId, {
            state: "closed",
            failures: 0,
            openedAt: 0,
            lastSyncAt: 0,
        });
    }
    return _circuitBreakers.get(aggregatorId);
}

/**
 * Check if a circuit breaker allows a request to proceed.
 * @param {string} aggregatorId
 * @returns {boolean} true if the request should be allowed
 */
function circuitBreakerAllows(aggregatorId) {
    const cb = _getOrCreateCircuitBreaker(aggregatorId);
    if (cb.state === "closed") return true;
    if (cb.state === "open") {
        if (Date.now() - cb.openedAt >= CB_HALF_OPEN_AFTER_MS) {
            cb.state = "half-open";
            logger.info(`[CircuitBreaker:${aggregatorId}] Moving to half-open — probing`);
            return true;
        }
        return false;
    }
    // half-open: allow one probe through
    return true;
}

/**
 * Record a successful call — reset failure counter.
 * @param {string} aggregatorId
 */
function circuitBreakerSuccess(aggregatorId) {
    const cb = _getOrCreateCircuitBreaker(aggregatorId);
    const wasOpen = cb.state !== "closed";
    cb.state = "closed";
    cb.failures = 0;
    cb.openedAt = 0;
    if (wasOpen) {
        logger.info(`[CircuitBreaker:${aggregatorId}] Circuit closed after successful probe`);
        _persistCircuitBreakerState(aggregatorId, cb).catch(() => {});
    }
}

/**
 * Record a failed call — may open the circuit.
 * @param {string} aggregatorId
 */
function circuitBreakerFailure(aggregatorId) {
    const cb = _getOrCreateCircuitBreaker(aggregatorId);
    cb.failures += 1;
    if (cb.state === "half-open" || cb.failures >= CB_FAILURE_THRESHOLD) {
        if (cb.state !== "open") {
            cb.state = "open";
            cb.openedAt = Date.now();
            logger.warn(`[CircuitBreaker:${aggregatorId}] Circuit OPENED after ${cb.failures} failures`);
            _persistCircuitBreakerState(aggregatorId, cb).catch(() => {});
        }
    }
}

/**
 * Persist circuit breaker state to Firestore so it survives Cloud Function instance recycling.
 * Fire-and-forget — does not block the request path.
 */
async function _persistCircuitBreakerState(aggregatorId, cb) {
    try {
        const db = admin.firestore();
        await db.collection("aggregators").doc(aggregatorId).update({
            "orderApiConfig.circuitBreakerState": cb.state,
            "orderApiConfig.circuitBreakerFailures": cb.failures,
            "orderApiConfig.circuitBreakerOpenedAt": cb.openedAt || null,
            "orderApiConfig.circuitBreakerUpdatedAt": admin.firestore.FieldValue.serverTimestamp(),
        });
    } catch (e) {
        // Best-effort — do not fail the main request path
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Rate Limiter
// ─────────────────────────────────────────────────────────────────────────────

/** @type {Map<string, number[]>} aggregatorId → sorted array of request timestamps */
const _rateLimitWindows = new Map();

/**
 * Check and consume a rate limit token.
 * @param {string} aggregatorId
 * @returns {{ allowed: boolean, retryAfterMs: number }}
 */
function rateLimitCheck(aggregatorId) {
    const now = Date.now();
    if (!_rateLimitWindows.has(aggregatorId)) {
        _rateLimitWindows.set(aggregatorId, []);
    }
    const window = _rateLimitWindows.get(aggregatorId);
    // Remove timestamps outside the current window
    const cutoff = now - RATE_LIMIT_WINDOW_MS;
    while (window.length > 0 && window[0] < cutoff) {
        window.shift();
    }
    if (window.length >= RATE_LIMIT_MAX_REQUESTS) {
        const oldestInWindow = window[0];
        const retryAfterMs = RATE_LIMIT_WINDOW_MS - (now - oldestInWindow) + 100;
        return { allowed: false, retryAfterMs };
    }
    window.push(now);
    return { allowed: true, retryAfterMs: 0 };
}

// ─────────────────────────────────────────────────────────────────────────────
// HTTP Error Classification
// ─────────────────────────────────────────────────────────────────────────────

class AggregatorApiError extends Error {
    /**
     * @param {string} message
     * @param {'auth' | 'not_found' | 'rate_limited' | 'client_error' | 'server_error' | 'network' | 'timeout'} type
     * @param {number | null} statusCode
     * @param {boolean} retryable
     */
    constructor(message, type, statusCode, retryable) {
        super(message);
        this.name = "AggregatorApiError";
        this.type = type;
        this.statusCode = statusCode;
        this.retryable = retryable;
    }
}

/**
 * Convert an axios error into a structured AggregatorApiError.
 * @param {Error} error
 * @returns {AggregatorApiError}
 */
function classifyAxiosError(error) {
    if (error.code === "ECONNABORTED" || error.code === "ETIMEDOUT") {
        return new AggregatorApiError(
            `Request timed out: ${error.message}`,
            "timeout", null, true
        );
    }
    if (!error.response) {
        // Network error — no response received
        return new AggregatorApiError(
            `Network error: ${error.message}`,
            "network", null, true
        );
    }
    const status = error.response.status;
    const body = error.response.data;
    const bodyMsg = typeof body === "object"
        ? (body?.message || body?.error || body?.detail || JSON.stringify(body).slice(0, 200))
        : String(body || "").slice(0, 200);
    const msg = `HTTP ${status}: ${bodyMsg}`;

    if (status === 401 || status === 403) {
        return new AggregatorApiError(msg, "auth", status, false);
    }
    if (status === 404) {
        return new AggregatorApiError(msg, "not_found", status, false);
    }
    if (status === 429) {
        return new AggregatorApiError(msg, "rate_limited", status, true);
    }
    if (status >= 400 && status < 500) {
        return new AggregatorApiError(msg, "client_error", status, false);
    }
    if (status >= 500) {
        return new AggregatorApiError(msg, "server_error", status, true);
    }
    return new AggregatorApiError(msg, "client_error", status, false);
}

// ─────────────────────────────────────────────────────────────────────────────
// Core HTTP Helper
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Execute an HTTP request with full retry + circuit breaker + rate limit support.
 *
 * @param {string} aggregatorId     - Used for circuit breaker / rate limit tracking
 * @param {string} label            - Human-readable label for logging (e.g. "fetchNewOrders")
 * @param {() => Promise<import('axios').AxiosResponse>} requestFn  - Axios call factory
 * @param {object} [opts]
 * @param {number} [opts.maxRetries]
 * @param {number} [opts.baseDelayMs]
 * @param {number} [opts.maxDelayMs]
 * @returns {Promise<import('axios').AxiosResponse>}
 */
async function executeRequest(aggregatorId, label, requestFn, opts = {}) {
    const maxRetries = opts.maxRetries ?? DEFAULT_MAX_RETRIES;
    const baseDelay = opts.baseDelayMs ?? DEFAULT_RETRY_BASE_DELAY_MS;
    const maxDelay = opts.maxDelayMs ?? DEFAULT_RETRY_MAX_DELAY_MS;

    // ── Circuit breaker check ──
    if (!circuitBreakerAllows(aggregatorId)) {
        throw new AggregatorApiError(
            `Circuit breaker is OPEN for ${aggregatorId} — skipping request to protect system`,
            "server_error", null, false
        );
    }

    // ── Rate limit check ──
    const rl = rateLimitCheck(aggregatorId);
    if (!rl.allowed) {
        logger.warn(`[${aggregatorId}][${label}] Rate limit reached. Retry after ${rl.retryAfterMs}ms`);
        await _sleep(rl.retryAfterMs);
    }

    let attempt = 0;
    while (true) {
        try {
            const response = await requestFn();
            circuitBreakerSuccess(aggregatorId);
            return response;
        } catch (rawError) {
            const error = rawError instanceof AggregatorApiError
                ? rawError
                : classifyAxiosError(rawError);

            attempt += 1;

            // On auth error — invalidate token cache (will force re-auth on next call)
            if (error.type === "auth") {
                invalidateCachedToken(aggregatorId);
            }

            if (!error.retryable || attempt > maxRetries) {
                circuitBreakerFailure(aggregatorId);
                logger.error(
                    `[${aggregatorId}][${label}] Non-retryable error or max retries exceeded after ${attempt} attempt(s):`,
                    { type: error.type, status: error.statusCode, message: error.message }
                );
                throw error;
            }

            // Exponential backoff with jitter
            let delay = Math.min(baseDelay * Math.pow(2, attempt - 1) + Math.random() * 500, maxDelay);
            // On 429 — respect Retry-After header if present
            if (error.type === "rate_limited" && rawError.response?.headers?.["retry-after"]) {
                const retryAfter = parseInt(rawError.response.headers["retry-after"], 10);
                if (!isNaN(retryAfter)) delay = Math.max(delay, retryAfter * 1000);
            }

            logger.warn(
                `[${aggregatorId}][${label}] Attempt ${attempt}/${maxRetries} failed (${error.type}). Retrying in ${Math.round(delay)}ms`
            );
            await _sleep(delay);
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Axios Instance Factory
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Create a pre-configured axios instance for an aggregator.
 * @param {string} baseURL
 * @param {number} [timeoutMs]
 * @returns {import('axios').AxiosInstance}
 */
function createAxiosInstance(baseURL, timeoutMs = DEFAULT_TIMEOUT_MS) {
    const instance = axios.create({
        baseURL,
        timeout: timeoutMs,
        headers: {
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "Zayka-POS/2.0 (aggregator-integration)",
        },
    });

    // Response logging interceptor (logs only on error for clean production logs)
    instance.interceptors.response.use(
        (response) => response,
        (error) => {
            const status = error.response?.status;
            const url = error.config?.url;
            if (status && status < 500) {
                logger.warn(`[axios] ${status} on ${url}: ${JSON.stringify(error.response?.data || {}).slice(0, 300)}`);
            }
            return Promise.reject(error);
        }
    );

    return instance;
}

// ─────────────────────────────────────────────────────────────────────────────
// Schema Validation Helpers
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Validate that a raw order object has the minimum required fields.
 * Returns an array of missing field names (empty if valid).
 * @param {object} order
 * @param {string[]} requiredFields
 * @returns {string[]}
 */
function validateOrderFields(order, requiredFields) {
    if (!order || typeof order !== "object") return ["<entire_object>"];
    return requiredFields.filter((field) => {
        const keys = field.split(".");
        let value = order;
        for (const key of keys) {
            if (value == null || typeof value !== "object") return true;
            value = value[key];
        }
        return value === undefined || value === null || value === "";
    });
}

// ─────────────────────────────────────────────────────────────────────────────
// Utility
// ─────────────────────────────────────────────────────────────────────────────

function _sleep(ms) {
    return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * Safely coerce a value to a non-negative number, defaulting to 0.
 * @param {*} value
 * @returns {number}
 */
function toPositiveNumber(value) {
    const n = Number(value);
    return Number.isFinite(n) && n >= 0 ? n : 0;
}

/**
 * Safely coerce a value to a non-empty string.
 * @param {*} value
 * @param {string} [fallback]
 * @returns {string}
 */
function toStr(value, fallback = "") {
    if (value === null || value === undefined) return fallback;
    return String(value).trim() || fallback;
}

/**
 * Format the base URL — ensures no trailing slash.
 * @param {string} url
 * @returns {string}
 */
function normalizeBaseUrl(url) {
    return toStr(url).replace(/\/+$/, "");
}

// ─────────────────────────────────────────────────────────────────────────────
// Exports
// ─────────────────────────────────────────────────────────────────────────────

module.exports = {
    // Token cache
    getCachedToken,
    setCachedToken,
    invalidateCachedToken,
    // Circuit breaker
    circuitBreakerAllows,
    circuitBreakerSuccess,
    circuitBreakerFailure,
    // Rate limiter
    rateLimitCheck,
    // HTTP
    executeRequest,
    createAxiosInstance,
    AggregatorApiError,
    classifyAxiosError,
    // Validation
    validateOrderFields,
    // Utility
    toPositiveNumber,
    toStr,
    normalizeBaseUrl,
    DEFAULT_TIMEOUT_MS,
};
