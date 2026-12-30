"use strict";

const { getFirestore } = require("firebase-admin/firestore");

// Safe secret definition that doesn't force GCP Secret Manager API calls during deployment
const RAFEEQ_CLIENT_ID = { name: "RAFEEQ_CLIENT_ID", value: () => process.env.RAFEEQ_CLIENT_ID || "" };
const RAFEEQ_CLIENT_SECRET = { name: "RAFEEQ_CLIENT_SECRET", value: () => process.env.RAFEEQ_CLIENT_SECRET || "" };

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

function normalizeBaseUrl(baseUrl, environment = "qa", options = {}) {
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
    const allowProd = process.env.RAFEEQ_ALLOW_PRODUCTION === "true" || options.allowProduction === true;
    if (env === "production" && !allowProd) {
        throw new RafeeqApiError("Rafeeq production API is disabled until enabled in Rafeeq Settings or RAFEEQ_ALLOW_PRODUCTION=true", {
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
    const webhookSecret = cleanString(process.env.RAFEEQ_WEBHOOK_SECRET);

    return {
        clientId,
        clientSecret,
        webhookSecret,
        hasClientId: clientId.length > 0,
        hasClientSecret: clientSecret.length > 0,
        hasWebhookSecret: webhookSecret.length > 0,
        isComplete: clientId.length > 0 && clientSecret.length > 0,
        source: "secret_manager",
    };
}

const CREDENTIALS_CACHE_TTL_MS = 60000;
let _credsCache = { loadedAt: 0, creds: null };

function invalidateRafeeqCredentialsCache() {
    _credsCache = { loadedAt: 0, creds: null };
}

/**
 * Async version: tries Secret Manager/env first, then falls back to Firestore-stored
 * credentials (set via the admin UI with setRafeeqApiKeys callable) with 60s TTL cache.
 */
async function loadRafeeqCredentialsAsync(options = {}) {
    const secretCreds = loadRafeeqCredentials();
    if (secretCreds.isComplete && secretCreds.hasWebhookSecret) {
        return secretCreds;
    }

    const now = Date.now();
    if (!options.forceRefresh && _credsCache.creds && now - _credsCache.loadedAt < CREDENTIALS_CACHE_TTL_MS) {
        return _credsCache.creds;
    }

    try {
        const db = getFirestore();
        const snap = await db.doc(RAFEEQ_CREDENTIALS_DOC).get();
        if (snap.exists) {
            const data = snap.data() || {};
            const fsClientId = cleanString(data.clientId);
            const fsClientSecret = cleanString(data.clientSecret);
            const fsWebhookSecret = cleanString(data.webhookSecret);
            const clientId = secretCreds.clientId || fsClientId;
            const clientSecret = secretCreds.clientSecret || fsClientSecret;
            const webhookSecret = secretCreds.webhookSecret || fsWebhookSecret;
            const allowProduction = data.allowProduction === true;
            const result = (clientId && clientSecret)
                ? {
                    clientId,
                    clientSecret,
                    webhookSecret,
                    allowProduction,
                    hasClientId: true,
                    hasClientSecret: true,
                    hasWebhookSecret: webhookSecret.length > 0,
                    isComplete: true,
                    source: secretCreds.isComplete ? secretCreds.source : "firestore_ui",
                }
                : {
                    clientId,
                    clientSecret,
                    webhookSecret,
                    allowProduction,
                    hasClientId: clientId.length > 0,
                    hasClientSecret: clientSecret.length > 0,
                    hasWebhookSecret: webhookSecret.length > 0,
                    isComplete: false,
                    source: "firestore_ui_partial",
                };
            _credsCache = { loadedAt: now, creds: result };
            return result;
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
    const allowProduction = apiIntegration.allowProduction === true || apiIntegration.enabled === true;
    const baseUrl = normalizeBaseUrl(
        apiIntegration.baseUrl || rawConfig.baseUrl || RAFEEQ_QA_BASE_URL,
        environment,
        { allowProduction }
    );
    const defaultLocationId = cleanString(
        apiIntegration.defaultLocationId ||
        rawConfig.defaultLocationId ||
        RAFEEQ_DEFAULT_QA_LOCATION_ID
    );
    const vehicleChoice = Number(apiIntegration.vehicleChoice || 1);
    const deliveryFeeAmount = Number(
        apiIntegration.deliveryFeeAmount ??
        rawConfig.riderRatePerDelivery ??
        0
    );

    return {
        enabled: apiIntegration.enabled === true,
        provider: cleanString(apiIntegration.provider || "rafeeq_last_mile"),
        environment,
        allowProduction,
        baseUrl,
        defaultLocationId,
        branchLocationIds: apiIntegration.branchLocationIds && typeof apiIntegration.branchLocationIds === "object"
            ? { ...apiIntegration.branchLocationIds }
            : {},
        dispatchMode: cleanString(apiIntegration.dispatchMode || "manual") || "manual",
        vehicleChoice: Number.isFinite(vehicleChoice) && vehicleChoice > 0 ? vehicleChoice : 1,
        branchVehicleChoices: apiIntegration.branchVehicleChoices && typeof apiIntegration.branchVehicleChoices === "object"
            ? { ...apiIntegration.branchVehicleChoices }
            : {},
        branchDispatchModes: apiIntegration.branchDispatchModes && typeof apiIntegration.branchDispatchModes === "object"
            ? { ...apiIntegration.branchDispatchModes }
            : {},
        branchWalletBillingEnabled: apiIntegration.branchWalletBillingEnabled && typeof apiIntegration.branchWalletBillingEnabled === "object"
            ? { ...apiIntegration.branchWalletBillingEnabled }
            : {},
        walletBillingEnabled: apiIntegration.walletBillingEnabled !== false,
        fallbackEnabled: apiIntegration.fallbackEnabled === true,
        branchFallback: apiIntegration.branchFallback && typeof apiIntegration.branchFallback === "object"
            ? { ...apiIntegration.branchFallback }
            : {},
        deliveryFeeAmount: Number.isFinite(deliveryFeeAmount) && deliveryFeeAmount > 0
            ? Math.round(deliveryFeeAmount * 100) / 100
            : 0,
        branchDeliveryFees: apiIntegration.branchDeliveryFees && typeof apiIntegration.branchDeliveryFees === "object"
            ? { ...apiIntegration.branchDeliveryFees }
            : {},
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

    const baseUrl = normalizeBaseUrl(
        options.baseUrl || RAFEEQ_QA_BASE_URL,
        options.environment || "qa",
        { allowProduction: options.allowProduction !== false && Boolean(credentials.allowProduction || options.environment === "production") }
    );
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
        cancelOrder: (orderId, comment) => {
            const parsedId = Number(orderId);
            const numericOrderId = Number.isInteger(parsedId) && String(parsedId) === cleanString(orderId)
                ? parsedId
                : orderId;
            return request("POST", "/api/v1/orders/lms/cancel", {
                order_id: numericOrderId,
                comment: cleanString(comment) || "Cancelled from Qore OS",
            });
        },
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
    invalidateRafeeqCredentialsCache,
    normalizeBaseUrl,
    normalizeEnvironment,
    publicConfigSnapshot,
    resolveLocationId,
    resolveVehicleChoice,
    resolveDispatchMode,
};

