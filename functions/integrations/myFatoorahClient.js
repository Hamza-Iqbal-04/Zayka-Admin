"use strict";

const { HttpsError } = require("firebase-functions/v2/https");
const axios = require("axios");
const crypto = require("crypto");
const { logger } = require("firebase-functions/v2");
const { getFirestore } = require("firebase-admin/firestore");

const MYFATOORAH_API_KEY_SECRET = { name: "MYFATOORAH_API_KEY", value: () => process.env.MYFATOORAH_API_KEY || "" };
const MYFATOORAH_BASE_URL_SECRET = { name: "MYFATOORAH_BASE_URL", value: () => process.env.MYFATOORAH_BASE_URL || "" };
const MYFATOORAH_WEBHOOK_SECRET_SECRET = { name: "MYFATOORAH_WEBHOOK_SECRET", value: () => process.env.MYFATOORAH_WEBHOOK_SECRET || "" };

// TODO: Migrate MYFATOORAH_API_KEY, MYFATOORAH_BASE_URL, and MYFATOORAH_WEBHOOK_SECRET
// to firebase-functions/params defineSecret(...) entries in MYFATOORAH_SECRET_OPTIONS
// once all three secrets are provisioned in Google Secret Manager for every project.
// Leaving MYFATOORAH_SECRET_OPTIONS empty avoids deploy crashes when secrets do not exist yet.
const MYFATOORAH_SECRET_OPTIONS = [];
const MYFATOORAH_CONFIG_DOC = "_system/myfatoorah_config";
const DEFAULT_TIMEOUT_MS = 12000;
const CONFIG_CACHE_TTL_MS = 30000;
const ALLOWED_MYFATOORAH_HOSTS = new Set([
    "apitest.myfatoorah.com",
    "api.myfatoorah.com",
    "api-qa.myfatoorah.com",
    "api-sa.myfatoorah.com",
    "api-ae.myfatoorah.com",
]);

let _configCache = { loadedAt: 0, data: null };

function cleanStr(value) {
    return value === undefined || value === null ? "" : String(value).trim();
}

function validateMyFatoorahBaseUrl(rawUrl, environment = "production") {
    const cleaned = cleanStr(rawUrl).replace(/\/+$/, "");
    if (!cleaned) {
        throw new HttpsError("failed-precondition", "MyFatoorah base URL is required.");
    }
    let parsed;
    try {
        parsed = new URL(cleaned);
    } catch (_) {
        throw new HttpsError("invalid-argument", "Invalid MyFatoorah base URL.");
    }
    if (parsed.protocol !== "https:") {
        throw new HttpsError("invalid-argument", "MyFatoorah base URL must use HTTPS.");
    }
    const hostname = parsed.hostname.toLowerCase();
    if (!ALLOWED_MYFATOORAH_HOSTS.has(hostname)) {
        throw new HttpsError("invalid-argument", `MyFatoorah host is not allowlisted: ${hostname}`);
    }
    const isSandboxHost = hostname === "apitest.myfatoorah.com";
    const isSandboxEnv = cleanStr(environment).toLowerCase() === "sandbox";
    if (isSandboxEnv !== isSandboxHost) {
        throw new HttpsError(
            "invalid-argument",
            `MyFatoorah environment (${isSandboxEnv ? "sandbox" : "production"}) does not match host (${hostname}).`
        );
    }
    return parsed.origin;
}

function invalidateMyFatoorahConfigCache() {
    _configCache = { loadedAt: 0, data: null };
}

async function loadMyFatoorahConfig() {
    const envApiKey = cleanStr(process.env.MYFATOORAH_API_KEY || MYFATOORAH_API_KEY_SECRET.value());
    const envBaseUrl = cleanStr(process.env.MYFATOORAH_BASE_URL || MYFATOORAH_BASE_URL_SECRET.value());
    const envWebhookSecret = cleanStr(process.env.MYFATOORAH_WEBHOOK_SECRET || MYFATOORAH_WEBHOOK_SECRET_SECRET.value());
    const envCurrency = cleanStr(process.env.MYFATOORAH_DEFAULT_CURRENCY || "QAR").toUpperCase() || "QAR";

    const now = Date.now();
    let docData = {};
    if (_configCache.data && now - _configCache.loadedAt < CONFIG_CACHE_TTL_MS) {
        docData = _configCache.data;
    } else {
        try {
            const db = getFirestore();
            const snap = await db.doc(MYFATOORAH_CONFIG_DOC).get();
            docData = snap.exists ? (snap.data() || {}) : {};
            _configCache = { loadedAt: now, data: docData };
        } catch (_) {
            // Firestore may not be initialized in isolated unit tests.
            docData = _configCache.data || {};
        }
    }

    const apiKey = envApiKey || cleanStr(docData.apiKey);
    const environment = cleanStr(docData.environment || process.env.MYFATOORAH_ENV || (envBaseUrl.includes("apitest") ? "sandbox" : "production")).toLowerCase() === "sandbox"
        ? "sandbox"
        : "production";
    const defaultUrl = environment === "sandbox" ? "https://apitest.myfatoorah.com" : "https://api-qa.myfatoorah.com";
    const rawBaseUrl = (envBaseUrl || cleanStr(docData.baseUrl) || defaultUrl).replace(/\/+$/, "");
    const baseUrl = validateMyFatoorahBaseUrl(rawBaseUrl, environment);
    const webhookSecret = envWebhookSecret || cleanStr(docData.webhookSecret);
    const currency = (cleanStr(docData.currency) || envCurrency || "QAR").toUpperCase();

    return {
        apiKey,
        baseUrl,
        webhookSecret,
        environment,
        currency,
        source: envApiKey ? "env" : (cleanStr(docData.apiKey) ? "firestore_ui" : "unconfigured"),
    };
}

async function myFatoorahRequest(path, payload) {
    const config = await loadMyFatoorahConfig();
    if (!config.apiKey || !config.baseUrl) {
        throw new HttpsError("failed-precondition", "MyFatoorah is not configured.");
    }
    const safeBaseUrl = validateMyFatoorahBaseUrl(config.baseUrl, config.environment);

    try {
        const response = await axios.post(`${safeBaseUrl}${path}`, payload, {
            timeout: DEFAULT_TIMEOUT_MS,
            headers: {
                Authorization: `Bearer ${config.apiKey}`,
                "Content-Type": "application/json",
            },
        });

        const body = response.data || {};
        if (body.IsSuccess === false) {
            throw new HttpsError("failed-precondition", body.Message || "MyFatoorah request failed.");
        }
        return body.Data || body;
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        const msg = error.response?.data?.Message || error.message || "MyFatoorah request failed.";
        throw new HttpsError("failed-precondition", msg);
    }
}

/**
 * Normalizes null/undefined values to empty string per MyFatoorah Webhook V2 docs.
 */
function signatureValue(val) {
    if (val === undefined || val === null) return "";
    return String(val);
}

/**
 * Builds the canonical signature payload for MyFatoorah Webhook V2
 * PAYMENT_STATUS_CHANGED (Event Code 1 / Data.Invoice + Data.Transaction).
 */
function buildV2StatusChangedString(payload = {}) {
    const data = payload.Data && typeof payload.Data === "object" ? payload.Data : {};
    const invoice = data.Invoice && typeof data.Invoice === "object" ? data.Invoice : {};
    const tx = data.Transaction && typeof data.Transaction === "object" ? data.Transaction : {};
    const parts = [
        `Invoice.Id=${signatureValue(invoice.Id ?? invoice.InvoiceId)}`,
        `Invoice.Status=${signatureValue(invoice.Status ?? invoice.InvoiceStatus)}`,
        `Transaction.Status=${signatureValue(tx.Status ?? tx.TransactionStatus)}`,
        `Transaction.PaymentId=${signatureValue(tx.PaymentId)}`,
    ];
    return parts.join(",");
}

/**
 * Flattens Data object leaves into sorted `key=value` comma-separated string
 * for MyFatoorah V1 / custom field-ordered webhook events.
 */
function buildSortedFlatSignatureString(dataObj = {}, prefix = "") {
    if (!dataObj || typeof dataObj !== "object") return "";
    const entries = [];
    const walk = (obj, currentPrefix) => {
        for (const key of Object.keys(obj)) {
            const fullKey = currentPrefix ? `${currentPrefix}.${key}` : key;
            const val = obj[key];
            if (val !== null && typeof val === "object" && !Array.isArray(val)) {
                walk(val, fullKey);
            } else if (!Array.isArray(val)) {
                entries.push([fullKey, signatureValue(val)]);
            }
        }
    };
    walk(dataObj, prefix);
    entries.sort((a, b) => a[0].localeCompare(b[0], "en"));
    return entries.map(([k, v]) => `${k}=${v}`).join(",");
}

function computeHmacBase64(message, secret) {
    return crypto.createHmac("sha256", Buffer.from(secret, "utf8"))
        .update(Buffer.from(message, "utf8"))
        .digest("base64");
}

function timingSafeBase64Equal(expectedB64, providedSignature) {
    const provided = cleanStr(providedSignature);
    if (!expectedB64 || !provided) return false;
    const expectedBuf = Buffer.from(expectedB64, "utf8");
    const providedBuf = Buffer.from(provided, "utf8");
    if (expectedBuf.length !== providedBuf.length) return false;
    return crypto.timingSafeEqual(expectedBuf, providedBuf);
}

/**
 * Validates the MyFatoorah `MyFatoorah-Signature` header using HMAC-SHA256 Base64.
 * Supports Webhook V2 (`PAYMENT_STATUS_CHANGED`) and flat/sorted `Data` payloads.
 */
async function verifyWebhookSignature(req, options = {}) {
    const config = options.secretOverride !== undefined ? { webhookSecret: cleanStr(options.secretOverride) } : await loadMyFatoorahConfig();
    const secret = cleanStr(options.secretOverride !== undefined ? options.secretOverride : config.webhookSecret);
    const isDevEmulator = process.env.FUNCTIONS_EMULATOR === "true";
    const requireSecret = options.requireSecret ?? !isDevEmulator;

    const signature = cleanStr(
        req?.headers?.["myfatoorah-signature"] ||
        req?.headers?.["MyFatoorah-Signature"]
    );

    if (!secret) {
        if (requireSecret) {
            logger.error("[myFatoorahWebhook] MYFATOORAH_WEBHOOK_SECRET is required in production but not configured; rejecting webhook.");
            return false;
        }
        logger.warn("[myFatoorahWebhook] Webhook secret not configured (dev/emulator mode); relying on strict /v2/GetPaymentStatus verification.");
        return true;
    }

    if (!signature) {
        logger.warn("[myFatoorahWebhook] Missing MyFatoorah-Signature header.");
        return false;
    }

    const payload = req?.body && typeof req.body === "object" ? req.body : {};
    const candidates = [];

    // 1. Official Webhook V2 format (`Invoice.Id=...,Invoice.Status=...,Transaction.Status=...,Transaction.PaymentId=...`)
    if (payload.Data?.Invoice || payload.Data?.Transaction) {
        candidates.push(buildV2StatusChangedString(payload));
    }

    // 2. Alphabetical key=value format on Data (Webhook V1 & alternate event schemas)
    if (payload.Data && typeof payload.Data === "object") {
        const sortedDataStr = buildSortedFlatSignatureString(payload.Data);
        if (sortedDataStr) candidates.push(sortedDataStr);
    }

    // 3. Root fallback if payload passed directly without Data envelope
    if (!payload.Data && Object.keys(payload).length > 0) {
        const sortedRootStr = buildSortedFlatSignatureString(payload);
        if (sortedRootStr) candidates.push(sortedRootStr);
    }

    for (const candidate of candidates) {
        const expectedB64 = computeHmacBase64(candidate, secret);
        if (timingSafeBase64Equal(expectedB64, signature)) {
            return true;
        }
    }

    logger.warn("[myFatoorahWebhook] MyFatoorah-Signature mismatch.");
    return false;
}

module.exports = {
    MYFATOORAH_SECRET_OPTIONS,
    MYFATOORAH_CONFIG_DOC,
    ALLOWED_MYFATOORAH_HOSTS,
    validateMyFatoorahBaseUrl,
    loadMyFatoorahConfig,
    invalidateMyFatoorahConfigCache,
    myFatoorahRequest,
    verifyWebhookSignature,
    __private: {
        buildV2StatusChangedString,
        buildSortedFlatSignatureString,
        computeHmacBase64,
        timingSafeBase64Equal,
        validateMyFatoorahBaseUrl,
    },
};
