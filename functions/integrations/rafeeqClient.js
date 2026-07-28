"use strict";

const { defineSecret } = require("firebase-functions/params");
const { getFirestore } = require("firebase-admin/firestore");

const RAFEEQ_CLIENT_ID = defineSecret("RAFEEQ_CLIENT_ID");
const RAFEEQ_CLIENT_SECRET = defineSecret("RAFEEQ_CLIENT_SECRET");

const RAFEEQ_CREDENTIALS_DOC = "_system/rafeeq_credentials";

const RAFEEQ_QA_BASE_URL = "https://qa-api-pickanddrop.rafeeq.xyz";
const RAFEEQ_DEFAULT_QA_LOCATION_ID = "24115";
const DEFAULT_TIMEOUT_MS = 10000;
const RAFEEQ_HEADER_CLIENT_ID = "r_client_id";
const RAFEEQ_HEADER_CLIENT_SECRET = "r_client_secret";

class RafeeqApiError extends Error {
    constructor(message, details = {}) {
        super(message);
        this.name = "RafeeqApiError";
        this.status = details.status || 0;
        this.code = details.code || "rafeeq_api_error";
        this.response = details.response || null;
        this.retryable = details.retryable === true;
        this.path = details.path || "";
    }
}

function cleanString(value) {
    return value === undefined || value === null ? "" : String(value).trim();
}

function trimTrailingSlash(value) {
    return cleanString(value).replace(/\/+$/, "");
}

function normalizeEnvironment(value) {
    const normalized = cleanString(value).toLowerCase();
    return normalized === "production" || normalized === "prod" ? "production" : "qa";
}

function normalizeBaseUrl(baseUrl, environment = "qa") {
    const env = normalizeEnvironment(environment);
    const candidate = trimTrailingSlash(baseUrl) || RAFEEQ_QA_BASE_URL;

    let parsed;
    try {
        parsed = new URL(candidate);
    } catch (_) {
        throw new RafeeqApiError("Invalid Rafeeq base URL", {
            code: "invalid_base_url",
            status: 0,
        });
    }

    if (parsed.protocol !== "https:") {
        throw new RafeeqApiError("Rafeeq base URL must use HTTPS", {
            code: "insecure_base_url",
            status: 0,
        });
    }

    const normalized = trimTrailingSlash(parsed.toString());
    if (env === "qa" && normalized !== RAFEEQ_QA_BASE_URL) {
        throw new RafeeqApiError("QA Rafeeq integration can only use the Rafeeq QA base URL", {
            code: "qa_base_url_mismatch",
            status: 0,
        });
    }
    if (env === "production" && process.env.RAFEEQ_ALLOW_PRODUCTION !== "true") {
        throw new RafeeqApiError("Rafeeq production API is disabled until RAFEEQ_ALLOW_PRODUCTION=true is explicitly set", {
            code: "production_disabled",
            status: 0,
        });
    }

    return normalized;
}

function readSecretValue(secret, envName) {
    try {
        const value = secret.value();
        if (cleanString(value)) return cleanString(value);
    } catch (_) {
        // Local tests and dry runs may not have the Firebase secret runtime.
    }
    return cleanString(process.env[envName]);
}

function loadRafeeqCredentials() {
    const clientId = readSecretValue(RAFEEQ_CLIENT_ID, "RAFEEQ_CLIENT_ID");
    const clientSecret = readSecretValue(RAFEEQ_CLIENT_SECRET, "RAFEEQ_CLIENT_SECRET");

    return {
        clientId,
        clientSecret,
        hasClientId: clientId.length > 0,
        hasClientSecret: clientSecret.length > 0,
        isComplete: clientId.length > 0 && clientSecret.length > 0,
        source: "secret_manager",
    };
}

/**
 * Async version: tries Secret Manager first, then falls back to Firestore-stored
 * credentials (set via the admin UI with setRafeeqApiKeys callable).
 */
async function loadRafeeqCredentialsAsync() {
    const secretCreds = loadRafeeqCredentials();
    if (secretCreds.isComplete) {
        return secretCreds;
    }
    // Fallback: read from Firestore _system/rafeeq_credentials
    try {
        const db = getFirestore();
        const snap = await db.doc(RAFEEQ_CREDENTIALS_DOC).get();
        if (snap.exists) {
            const data = snap.data() || {};
            const clientId = cleanString(data.clientId);
            const clientSecret = cleanString(data.clientSecret);
            if (clientId && clientSecret) {
                return {
                    clientId,
                    clientSecret,
                    hasClientId: true,
                    hasClientSecret: true,
                    isComplete: true,
                    source: "firestore_ui",
                };
            }
            // Partial credentials in Firestore
            const combined = {
                clientId: clientId || secretCreds.clientId,
                clientSecret: clientSecret || secretCreds.clientSecret,
            };
            return {
                ...combined,
                hasClientId: combined.clientId.length > 0,
                hasClientSecret: combined.clientSecret.length > 0,
                isComplete: combined.clientId.length > 0 && combined.clientSecret.length > 0,
                source: "firestore_ui_partial",
            };
        }
    } catch (err) {
        // Firestore unavailable, fall through to incomplete secrets
    }
    return secretCreds;
}

function getIntegrationConfig(rawConfig = {}) {
    const apiIntegration = rawConfig && typeof rawConfig === "object"
        ? rawConfig.apiIntegration || rawConfig.rafeeqIntegration || {}
        : {};
    const environment = normalizeEnvironment(apiIntegration.environment || rawConfig.environment || "qa");
    const baseUrl = normalizeBaseUrl(apiIntegration.baseUrl || rawConfig.baseUrl || RAFEEQ_QA_BASE_URL, environment);
    const defaultLocationId = cleanString(
        apiIntegration.defaultLocationId ||
        rawConfig.defaultLocationId ||
        RAFEEQ_DEFAULT_QA_LOCATION_ID
    );
    const vehicleChoice = Number(apiIntegration.vehicleChoice || 1);

    return {
        enabled: apiIntegration.enabled === true,
        provider: cleanString(apiIntegration.provider || "rafeeq_last_mile"),
        environment,
        baseUrl,
        defaultLocationId,
        branchLocationIds: apiIntegration.branchLocationIds && typeof apiIntegration.branchLocationIds === "object"
            ? { ...apiIntegration.branchLocationIds }
            : {},
        dispatchMode: cleanString(apiIntegration.dispatchMode || "manual") || "manual",
        vehicleChoice: Number.isFinite(vehicleChoice) && vehicleChoice > 0 ? vehicleChoice : 1,
        // Per-branch overrides — each key is a branchId
        branchVehicleChoices: apiIntegration.branchVehicleChoices && typeof apiIntegration.branchVehicleChoices === "object"
            ? { ...apiIntegration.branchVehicleChoices }
            : {},
        branchDispatchModes: apiIntegration.branchDispatchModes && typeof apiIntegration.branchDispatchModes === "object"
            ? { ...apiIntegration.branchDispatchModes }
            : {},
        // Per-branch wallet billing toggle
        branchWalletBillingEnabled: apiIntegration.branchWalletBillingEnabled && typeof apiIntegration.branchWalletBillingEnabled === "object"
            ? { ...apiIntegration.branchWalletBillingEnabled }
            : {},
        walletBillingEnabled: apiIntegration.walletBillingEnabled !== false,
        fallbackEnabled: apiIntegration.fallbackEnabled === true || rawConfig.fallback === true,
        branchFallback: apiIntegration.branchFallback && typeof apiIntegration.branchFallback === "object"
            ? { ...apiIntegration.branchFallback }
            : (rawConfig.branchFallback && typeof rawConfig.branchFallback === "object" ? { ...rawConfig.branchFallback } : {}),
    };
}

function resolveLocationId(config, branchIds = []) {
    const branchLocationIds = config.branchLocationIds || {};
    for (const branchId of branchIds) {
        const locationId = cleanString(branchLocationIds[branchId]);
        if (locationId) return locationId;
    }
    return cleanString(config.defaultLocationId);
}

/** Returns the vehicle choice for the first matching branch, or falls back to global default. */
function resolveVehicleChoice(config, branchIds = []) {
    const branchChoices = config.branchVehicleChoices || {};
    for (const branchId of branchIds) {
        const v = Number(branchChoices[branchId]);
        if (Number.isFinite(v) && v > 0) return v;
    }
    return Number(config.vehicleChoice) || 1;
}

/** Returns the dispatch mode for the first matching branch, or falls back to global default. */
function resolveDispatchMode(config, branchIds = []) {
    const branchModes = config.branchDispatchModes || {};
    for (const branchId of branchIds) {
        const mode = cleanString(branchModes[branchId]);
        if (mode === "manual" || mode === "on_prepared") return mode;
    }
    return cleanString(config.dispatchMode) || "manual";
}

function parseResponseBody(text) {
    if (!text) return null;
    try {
        return JSON.parse(text);
    } catch (_) {
        return { raw: text };
    }
}

function buildUrl(baseUrl, path) {
    const cleanPath = cleanString(path).startsWith("/")
        ? cleanString(path)
        : `/${cleanString(path)}`;
    return `${trimTrailingSlash(baseUrl)}${cleanPath}`;
}

function createRafeeqClient(options = {}) {
    const credentials = options.credentials || loadRafeeqCredentials();
    if (!credentials.clientId || !credentials.clientSecret) {
        throw new RafeeqApiError("Rafeeq credentials are not configured", {
            code: "missing_credentials",
            status: 0,
        });
    }

    const baseUrl = normalizeBaseUrl(options.baseUrl || RAFEEQ_QA_BASE_URL, options.environment || "qa");
    const timeoutMs = Number(options.timeoutMs || DEFAULT_TIMEOUT_MS);
    const fetchImpl = options.fetchImpl || global.fetch;

    if (typeof fetchImpl !== "function") {
        throw new RafeeqApiError("Fetch is not available in this Functions runtime", {
            code: "fetch_unavailable",
            status: 0,
        });
    }

    function requestHeaders() {
        return {
            [RAFEEQ_HEADER_CLIENT_ID]: credentials.clientId,
            [RAFEEQ_HEADER_CLIENT_SECRET]: credentials.clientSecret,
            "Content-Type": "application/json",
            "Accept": "application/json",
        };
    }

    async function request(method, path, body = null) {
        const controller = new AbortController();
        const timeout = setTimeout(() => controller.abort(), timeoutMs);
        const url = buildUrl(baseUrl, path);

        try {
            const response = await fetchImpl(url, {
                method,
                signal: controller.signal,
                headers: requestHeaders(),
                body: body === null || body === undefined ? undefined : JSON.stringify(body),
            });

            const text = await response.text();
            const parsed = parseResponseBody(text);
            if (!response.ok) {
                const message = parsed?.message || parsed?.error || `Rafeeq API returned HTTP ${response.status}`;
                throw new RafeeqApiError(message, {
                    code: response.status === 401 ? "unauthorized" : "http_error",
                    status: response.status,
                    response: parsed,
                    retryable: response.status >= 500 || response.status === 429,
                    path,
                });
            }
            return parsed;
        } catch (error) {
            if (error instanceof RafeeqApiError) throw error;
            const aborted = error && error.name === "AbortError";
            throw new RafeeqApiError(aborted ? "Rafeeq request timed out" : "Rafeeq request failed", {
                code: aborted ? "timeout" : "network_error",
                status: 0,
                response: { message: error && error.message ? error.message : String(error) },
                retryable: true,
                path,
            });
        } finally {
            clearTimeout(timeout);
        }
    }

    return {
        baseUrl,
        placeOrder: (payload) => request("POST", "/api/v1/orders/", payload),
        updateOrder: (orderId, payload) => request("PATCH", `/api/v1/orders/${encodeURIComponent(orderId)}`, payload),
        getOrder: (orderId) => request("GET", `/api/v1/orders/${encodeURIComponent(orderId)}`),
        listOrders: () => request("GET", "/api/v1/orders/"),
        trackOrder: (orderId) => request("GET", `/api/v1/orders/${encodeURIComponent(orderId)}/track`),
        cancelOrder: (orderId, comment) => request("POST", "/api/v1/orders/lms/cancel", {
            order_id: orderId,
            comment: cleanString(comment) || "Cancelled from Zayka",
        }),
    };
}

function publicConfigSnapshot(config, credentials = loadRafeeqCredentials()) {
    return {
        provider: config.provider,
        enabled: config.enabled,
        environment: config.environment,
        baseUrl: config.baseUrl,
        defaultLocationId: config.defaultLocationId,
        branchLocationCount: Object.keys(config.branchLocationIds || {}).length,
        dispatchMode: config.dispatchMode,
        vehicleChoice: config.vehicleChoice,
        secrets: {
            hasClientId: credentials.hasClientId,
            hasClientSecret: credentials.hasClientSecret,
            isComplete: credentials.isComplete,
        },
    };
}

module.exports = {
    RAFEEQ_CLIENT_ID,
    RAFEEQ_CLIENT_SECRET,
    RAFEEQ_QA_BASE_URL,
    RAFEEQ_DEFAULT_QA_LOCATION_ID,
    RAFEEQ_CREDENTIALS_DOC,
    RafeeqApiError,
    createRafeeqClient,
    getIntegrationConfig,
    loadRafeeqCredentials,
    loadRafeeqCredentialsAsync,
    normalizeBaseUrl,
    normalizeEnvironment,
    publicConfigSnapshot,
    resolveLocationId,
    resolveVehicleChoice,
    resolveDispatchMode,
};

