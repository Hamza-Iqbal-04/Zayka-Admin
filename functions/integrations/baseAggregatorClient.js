"use strict";

/**
 * baseAggregatorClient.js
 * ========================
 * Shared HTTP, token cache, signing, circuit-breaker, and error infrastructure
 * for Talabat (Delivery Hero Middleware v2), Keeta Open Platform, and Snoonu.
 */

const axios = require("axios");
const crypto = require("crypto");
const { logger } = require("firebase-functions");
const admin = require("firebase-admin");

// ─────────────────────────────────────────────────────────────────────────────
// Constants
// ─────────────────────────────────────────────────────────────────────────────

const DEFAULT_TIMEOUT_MS = 12000;
const DEFAULT_MAX_RETRIES = 3;
const DEFAULT_RETRY_BASE_DELAY_MS = 800;
const DEFAULT_RETRY_MAX_DELAY_MS = 10000;

const CB_FAILURE_THRESHOLD = 5;
const CB_HALF_OPEN_AFTER_MS = 60000;

const RATE_LIMIT_WINDOW_MS = 60000;
const RATE_LIMIT_MAX_REQUESTS = 30;

const AGGREGATOR_DEFAULTS = Object.freeze({
    talabat: {
        production: "https://integration-middleware.restaurant-partners.com",
        sandbox: "https://integration-middleware.stg.restaurant-partners.com",
    },
    keeta: {
        production: "https://open.mykeeta.com",
        sandbox: "https://sandbox-open.mykeeta.com",
    },
    snoonu: {
        production: "https://api.snoonu.com",
        sandbox: "https://sandbox-api.snoonu.com",
    },
});

function resolveAggregatorBaseUrl(aggregatorId, environment = "sandbox", baseUrlOverride = "") {
    const cleanOverride = normalizeBaseUrl(baseUrlOverride);
    if (cleanOverride) return cleanOverride;
    const defs = AGGREGATOR_DEFAULTS[aggregatorId] || {};
    return String(environment).toLowerCase() === "production"
        ? (defs.production || "")
        : (defs.sandbox || "");
}

// ─────────────────────────────────────────────────────────────────────────────
// Token Cache
// ─────────────────────────────────────────────────────────────────────────────

/** @type {Map<string, {token: string, expiresAt: number}>} */
const _tokenCache = new Map();

function buildTokenCacheKey(aggregatorId, baseUrl, apiKey, variant = "") {
    return `${aggregatorId}:${normalizeBaseUrl(baseUrl)}:${variant || "default"}:${toStr(apiKey)}`;
}

function getCachedToken(cacheKey) {
    const cached = _tokenCache.get(cacheKey);
    if (!cached) return null;
    if (Date.now() >= cached.expiresAt - 180000) {
        _tokenCache.delete(cacheKey);
        return null;
    }
    return cached;
}

function setCachedToken(cacheKey, token, expiresInSeconds) {
    const expiresAt = Date.now() + (expiresInSeconds * 1000);
    _tokenCache.set(cacheKey, { token, expiresAt });
}

function invalidateCachedToken(cacheKey) {
    _tokenCache.delete(cacheKey);
}

// ─────────────────────────────────────────────────────────────────────────────
// Circuit Breaker
// ─────────────────────────────────────────────────────────────────────────────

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
    return true;
}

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

async function _persistCircuitBreakerState(aggregatorId, cb) {
    try {
        const db = admin.firestore();
        await db.collection("aggregators").doc(aggregatorId).update({
            "orderApiConfig.circuitBreakerState": cb.state,
            "orderApiConfig.circuitBreakerFailures": cb.failures,
            "orderApiConfig.circuitBreakerOpenedAt": cb.openedAt || null,
            "orderApiConfig.circuitBreakerUpdatedAt": admin.firestore.FieldValue.serverTimestamp(),
        });
    } catch (_) {
        // Best-effort
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Rate Limiter
// ─────────────────────────────────────────────────────────────────────────────

const _rateLimitWindows = new Map();

function rateLimitCheck(aggregatorId) {
    const now = Date.now();
    if (!_rateLimitWindows.has(aggregatorId)) {
        _rateLimitWindows.set(aggregatorId, []);
    }
    const window = _rateLimitWindows.get(aggregatorId);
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
// HTTP Error Classification & Core Retry Executor
// ─────────────────────────────────────────────────────────────────────────────

class AggregatorApiError extends Error {
    constructor(message, type, statusCode, retryable) {
        super(message);
        this.name = "AggregatorApiError";
        this.type = type;
        this.statusCode = statusCode;
        this.retryable = retryable;
    }
}

function classifyAxiosError(error) {
    if (error.code === "ECONNABORTED" || error.code === "ETIMEDOUT") {
        return new AggregatorApiError(`Request timed out: ${error.message}`, "timeout", null, true);
    }
    if (!error.response) {
        return new AggregatorApiError(`Network error: ${error.message}`, "network", null, true);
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

async function executeRequest(aggregatorId, label, requestFn, opts = {}) {
    const maxRetries = opts.maxRetries ?? DEFAULT_MAX_RETRIES;
    const baseDelay = opts.baseDelayMs ?? DEFAULT_RETRY_BASE_DELAY_MS;
    const maxDelay = opts.maxDelayMs ?? DEFAULT_RETRY_MAX_DELAY_MS;
    const tokenCacheKey = opts.tokenCacheKey || aggregatorId;
    const circuitKey = toStr(opts.circuitKey) || aggregatorId;

    if (!circuitBreakerAllows(circuitKey)) {
        throw new AggregatorApiError(
            `Circuit breaker is OPEN for ${circuitKey} — skipping request to protect system`,
            "server_error", null, false
        );
    }

    const rl = rateLimitCheck(circuitKey);
    if (!rl.allowed) {
        logger.warn(`[${aggregatorId}][${label}] Rate limit reached. Retry after ${rl.retryAfterMs}ms`);
        await _sleep(rl.retryAfterMs);
    }

    let attempt = 0;
    let authRefreshed = false;
    while (true) {
        try {
            const response = await requestFn();
            circuitBreakerSuccess(circuitKey);
            return response;
        } catch (rawError) {
            const error = rawError instanceof AggregatorApiError
                ? rawError
                : classifyAxiosError(rawError);

            attempt += 1;

            if (error.type === "auth") {
                invalidateCachedToken(tokenCacheKey);
                if (error.statusCode === 401 && !authRefreshed && typeof opts.onAuthRefresh === "function") {
                    authRefreshed = true;
                    logger.info(`[${aggregatorId}][${label}] Refreshing expired token after 401`);
                    await opts.onAuthRefresh();
                    continue;
                }
            }

            if (!error.retryable || attempt > maxRetries) {
                circuitBreakerFailure(circuitKey);
                logger.error(
                    `[${aggregatorId}][${label}] Non-retryable error or max retries exceeded after ${attempt} attempt(s):`,
                    { type: error.type, status: error.statusCode, message: error.message }
                );
                throw error;
            }

            let delay = Math.min(baseDelay * Math.pow(2, attempt - 1) + Math.random() * 500, maxDelay);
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
// Cached Axios Instance Factory
// ─────────────────────────────────────────────────────────────────────────────

/** @type {Map<string, import('axios').AxiosInstance>} */
const _axiosInstanceCache = new Map();

function _redactSensitiveJson(raw) {
    try {
        return JSON.stringify(raw || {})
            .replace(/("(?:access_?token|refresh_?token|token|password|api_?secret|client_?secret|app_?secret|secret)"\s*:\s*")([^"]*)(")/gi, "$1[REDACTED]$3")
            .slice(0, 300);
    } catch (_) {
        return "[unserializable]";
    }
}

function createAxiosInstance(baseURL, timeoutMs = DEFAULT_TIMEOUT_MS) {
    const cleanUrl = normalizeBaseUrl(baseURL);
    if (!cleanUrl) {
        throw new AggregatorApiError("Aggregator API base URL is empty or not configured", "config", null, false);
    }
    try {
        const parsed = new URL(cleanUrl);
        if (parsed.protocol !== "https:" && parsed.protocol !== "http:") {
            throw new Error("invalid protocol");
        }
    } catch (_) {
        throw new AggregatorApiError(`Invalid aggregator API base URL: ${cleanUrl}`, "config", null, false);
    }
    const cacheKey = `${cleanUrl}::${timeoutMs}`;
    if (_axiosInstanceCache.has(cacheKey)) {
        return _axiosInstanceCache.get(cacheKey);
    }

    const instance = axios.create({
        baseURL: cleanUrl,
        timeout: timeoutMs,
        headers: {
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "Qore-POS/2.0 (aggregator-integration)",
        },
    });

    instance.interceptors.response.use(
        (response) => response,
        (error) => {
            const status = error.response?.status;
            const url = error.config?.url;
            if (status && status < 500) {
                logger.warn(`[axios] ${status} on ${url}: ${_redactSensitiveJson(error.response?.data)}`);
            }
            return Promise.reject(error);
        }
    );

    _axiosInstanceCache.set(cacheKey, instance);
    return instance;
}

// ─────────────────────────────────────────────────────────────────────────────
// Shared Provider Auth Helpers (Single Source of Truth)
// ─────────────────────────────────────────────────────────────────────────────

function inferTalabatAuthMode(baseUrl, explicitMode = "") {
    const norm = toStr(explicitMode).toLowerCase();
    if (norm === "dh_v2_login" || norm === "oauth_token") return norm;
    // Delivery Hero Integration Middleware uses POST /v2/login (username + password)
    if (normalizeBaseUrl(baseUrl).includes("restaurant-partners.com")) {
        return "dh_v2_login";
    }
    return "oauth_token";
}

async function getTalabatAccessToken({
    apiKey,
    apiSecret,
    baseUrl,
    authMode = "",
    authPath = "",
    forceRefresh = false,
}) {
    const mode = inferTalabatAuthMode(baseUrl, authMode);
    const cacheKey = buildTokenCacheKey("talabat", baseUrl, apiKey, mode);
    if (!forceRefresh) {
        const cached = getCachedToken(cacheKey);
        if (cached) return { token: cached.token, cacheKey, mode };
    }

    const endpoint = toStr(authPath) || (mode === "dh_v2_login" ? "/v2/login" : "/v2/oauth/token");
    const params = mode === "dh_v2_login"
        ? new URLSearchParams({
            grant_type: "client_credentials",
            username: toStr(apiKey),
            password: toStr(apiSecret),
        })
        : new URLSearchParams({
            grant_type: "client_credentials",
            client_id: toStr(apiKey),
            client_secret: toStr(apiSecret),
        });

    const axiosInstance = createAxiosInstance(baseUrl);
    const response = await executeRequest(
        "talabat",
        "getAccessToken",
        () => axiosInstance.post(endpoint, params.toString(), {
            headers: { "Content-Type": "application/x-www-form-urlencoded" },
        }),
        { maxRetries: 2, tokenCacheKey: cacheKey }
    );

    const tokenData = response.data?.data || response.data || {};
    const access_token = tokenData.access_token || tokenData.token;
    const expires_in = tokenData.expires_in;
    if (!access_token) {
        throw new AggregatorApiError("Talabat OAuth token response missing access_token", "auth", null, false);
    }

    const ttl = typeof expires_in === "number" ? expires_in : (mode === "dh_v2_login" ? 1800 : 7200);
    setCachedToken(cacheKey, access_token, ttl);
    return { token: access_token, cacheKey, mode };
}

function inferKeetaApiProfile(baseUrl, explicitProfile = "") {
    const norm = toStr(explicitProfile).toLowerCase();
    if (norm === "open_platform" || norm === "middleware_proxy") return norm;
    const host = normalizeBaseUrl(baseUrl).toLowerCase();
    if (
        host.includes("open.mykeeta.com") ||
        host.includes("sandbox-open.mykeeta.com") ||
        host.includes("sandbox-open.keeta.com")
    ) {
        return "open_platform";
    }
    return "middleware_proxy";
}

/**
 * Computes Keeta Open Platform request signature (`sig`).
 * Formula per Keeta API docs: SHA-256([Request URL] + [ASCII-sorted key=val&...] + [AppSecret]).
 */
function buildKeetaSignature(fullUrl, params = {}, appSecret = "") {
    const sorted = Object.keys(params)
        .filter((key) => key !== "sig" && params[key] !== undefined)
        .sort()
        .map((key) => {
            const val = params[key];
            const serialized = val === null ? "" : (typeof val === "object" ? JSON.stringify(val) : String(val));
            return `${key}=${serialized}`;
        })
        .join("&");

    const baseString = `${fullUrl}${sorted}${toStr(appSecret)}`;
    return crypto.createHash("sha256").update(baseString, "utf8").digest("hex");
}

async function getKeetaAccessToken({
    apiKey,
    apiSecret,
    baseUrl,
    apiProfile = "",
    authPath = "",
    forceRefresh = false,
}) {
    const profile = inferKeetaApiProfile(baseUrl, apiProfile);
    const cacheKey = buildTokenCacheKey("keeta", baseUrl, apiKey, profile);
    if (!forceRefresh) {
        const cached = getCachedToken(cacheKey);
        if (cached) return { token: cached.token, cacheKey, profile };
    }

    const endpoint = toStr(authPath) || (profile === "open_platform" ? "/api/open/base/oauth/token" : "/open/api/v1/oauth/token");
    const axiosInstance = createAxiosInstance(baseUrl);

    const cleanAppId = toStr(apiKey);
    const appIdVal = toMaybeInt(cleanAppId);
    const body = profile === "open_platform"
        ? { grantType: "client_credentials", appId: appIdVal, appSecret: toStr(apiSecret) }
        : { grant_type: "client_credentials", app_id: cleanAppId, app_secret: toStr(apiSecret) };

    const response = await executeRequest(
        "keeta",
        "getAccessToken",
        () => axiosInstance.post(endpoint, body),
        { maxRetries: 2, tokenCacheKey: cacheKey }
    );

    const data = response.data?.data || response.data;
    const token = data?.access_token || data?.token || data?.accessToken;
    if (!token) {
        throw new AggregatorApiError("Keeta OAuth token response missing access_token", "auth", null, false);
    }

    const ttl = typeof data?.expires_in === "number" ? data.expires_in : 7200;
    setCachedToken(cacheKey, token, ttl);
    return { token, cacheKey, profile };
}

// ─────────────────────────────────────────────────────────────────────────────
// Schema & Utility Helpers
// ─────────────────────────────────────────────────────────────────────────────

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

function _sleep(ms) {
    return new Promise((resolve) => setTimeout(resolve, ms));
}

function toPositiveNumber(value) {
    if (value === null || value === undefined || value === "") return 0;
    if (typeof value === "number") return Number.isFinite(value) && value >= 0 ? value : 0;
    const cleaned = String(value).replace(/,/g, "").replace(/[^0-9.-]/g, "");
    if (!cleaned) return 0;
    const n = Number(cleaned);
    return Number.isFinite(n) && n >= 0 ? n : 0;
}

function safeCoord(value, min = -90, max = 90) {
    if (value === null || value === undefined || value === "") return null;
    const n = Number(value);
    if (!Number.isFinite(n) || n === 0 || n < min || n > max) return null;
    return n;
}

function sanitizeFirestoreId(value, fallback = "unknown") {
    const cleaned = toStr(value)
        .replace(/[/\\#\s]+/g, "_")
        .replace(/[^A-Za-z0-9_.-]/g, "_")
        .replace(/_+/g, "_")
        .replace(/^_+|_+$/g, "");
    return (cleaned || fallback).slice(0, 140);
}

function toMaybeInt(value) {
    const clean = toStr(value);
    if (/^\d+$/.test(clean)) {
        const n = Number(clean);
        if (Number.isSafeInteger(n)) return n;
    }
    return clean;
}

function toStr(value, fallback = "") {
    if (value === null || value === undefined) return fallback;
    return String(value).trim() || fallback;
}

function normalizeBaseUrl(url) {
    return toStr(url).replace(/\/+$/, "");
}

function resolveStoreIdForBranch(orderApi = {}, branchIds = [], fallbackStoreIds = []) {
    const branchMap = orderApi?.branchStoreIds && typeof orderApi.branchStoreIds === "object"
        ? orderApi.branchStoreIds
        : {};
    const list = Array.isArray(branchIds) ? branchIds : (branchIds ? [branchIds] : []);
    for (const rawBranchId of list) {
        const bId = toStr(rawBranchId);
        if (!bId) continue;
        const mappedStoreId = toStr(branchMap[bId]);
        if (mappedStoreId) return mappedStoreId;
    }
    const defaultStoreId = toStr(orderApi?.storeId);
    if (defaultStoreId) return defaultStoreId;
    for (const fallback of (Array.isArray(fallbackStoreIds) ? fallbackStoreIds : [])) {
        const clean = toStr(fallback);
        if (clean) return clean;
    }
    for (const mapped of Object.values(branchMap)) {
        const clean = toStr(mapped);
        if (clean) return clean;
    }
    return "";
}

function normalizeWebhookSignature(rawSignature) {
    const cleaned = toStr(rawSignature);
    if (!cleaned) return "";
    return cleaned.replace(/^sha256=/i, "").trim();
}

function safeTimingEqual(a, b) {
    const strA = toStr(a);
    const strB = toStr(b);
    if (!strA || !strB) return false;
    const bufA = Buffer.from(strA, "utf8");
    const bufB = Buffer.from(strB, "utf8");
    if (bufA.length !== bufB.length) return false;
    return crypto.timingSafeEqual(bufA, bufB);
}

function unwrapAggregatorPayload(payload) {
    if (!payload || typeof payload !== "object") return {};
    let outer = payload;
    let current = payload;
    for (let depth = 0; depth < 2; depth++) {
        if (current.data && typeof current.data === "object" && !Array.isArray(current.data)) {
            outer = { ...current, ...outer };
            current = current.data;
            continue;
        }
        if (current.order && typeof current.order === "object" && !Array.isArray(current.order)) {
            outer = { ...current, ...outer };
            current = current.order;
            continue;
        }
        break;
    }
    if (current === payload) return payload;
    const merged = { ...current };
    // Preserve outer event envelope metadata if nested object doesn't carry a more specific value
    for (const key of ["event", "eventType", "type", "source"]) {
        if (outer[key] !== undefined && outer[key] !== null && outer[key] !== "") {
            merged[key] = outer[key];
        }
    }
    // Preserve outer cancellation status if outer envelope explicitly declares cancellation
    const outerStatus = toStr(outer.status || outer.orderStatus).toLowerCase();
    if (["cancelled", "canceled", "rejected"].includes(outerStatus)) {
        merged.status = outer.status || outer.orderStatus;
    }
    if (outer.reason && !merged.reason) merged.reason = outer.reason;
    if (outer.cancellationReason && !merged.cancellationReason) merged.cancellationReason = outer.cancellationReason;
    if (outer.timestamp && !merged.timestamp) merged.timestamp = outer.timestamp;
    return merged;
}

module.exports = {
    AGGREGATOR_DEFAULTS,
    resolveAggregatorBaseUrl,
    resolveStoreIdForBranch,
    normalizeWebhookSignature,
    safeTimingEqual,
    unwrapAggregatorPayload,
    safeCoord,
    sanitizeFirestoreId,
    toMaybeInt,
    buildTokenCacheKey,
    getCachedToken,
    setCachedToken,
    invalidateCachedToken,
    circuitBreakerAllows,
    circuitBreakerSuccess,
    circuitBreakerFailure,
    rateLimitCheck,
    executeRequest,
    createAxiosInstance,
    AggregatorApiError,
    classifyAxiosError,
    inferTalabatAuthMode,
    getTalabatAccessToken,
    inferKeetaApiProfile,
    buildKeetaSignature,
    getKeetaAccessToken,
    validateOrderFields,
    toPositiveNumber,
    toStr,
    normalizeBaseUrl,
    DEFAULT_TIMEOUT_MS,
};
