"use strict";

/**
 * aggregatorOrderIngestion.js — Production Ingestion Engine
 * ==========================================================
 * Orchestrates polling, order normalization, deduplication, batch write,
 * and health metric reporting for all aggregator integrations.
 *
 * Features:
 *   - Credential masking resolution (reads from aggregators/{id}/private/credentials)
 *   - Circuit breaker gate check before polling
 *   - Per-aggregator health metrics persisted to Firestore
 *   - Pagination support (cursor/page-based, up to 200 orders per poll)
 *   - Firestore batch writes with chunking (Firestore max: 500 ops/batch)
 *   - Order payload validation before writing
 *   - Structured result reporting for monitoring
 */

const admin = require("firebase-admin");
const { logger } = require("firebase-functions");

const talabatClient = require("./talabatClient");
const snoonuClient = require("./snoonuClient");
const keetaClient = require("./keetaClient");

const {
    circuitBreakerAllows,
    AggregatorApiError,
    resolveAggregatorBaseUrl,
    resolveStoreIdForBranch,
    sanitizeFirestoreId,
    inferTalabatAuthMode,
    inferKeetaApiProfile,
} = require("./baseAggregatorClient");

const db = admin.firestore();

// ─────────────────────────────────────────────────────────────────────────────
// Constants
// ─────────────────────────────────────────────────────────────────────────────

/** Maximum Firestore batch size (hard limit: 500 operations) */
const FIRESTORE_BATCH_SIZE = 400;

/** Maximum orders ingested per poll cycle per aggregator */
const MAX_ORDERS_PER_POLL = 200;

// ─────────────────────────────────────────────────────────────────────────────
// Client Registry
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Registry mapping sourceKey → { client, mapper }
 * Add new aggregators here without touching any other code.
 */
const CLIENT_REGISTRY = {
    talabat: {
        client: talabatClient,
        mapper: talabatClient.mapTalabatOrder,
        label: "Talabat",
    },
    snoonu: {
        client: snoonuClient,
        mapper: snoonuClient.mapSnoonuOrder,
        label: "Snoonu",
    },
    keeta: {
        client: keetaClient,
        mapper: keetaClient.mapKeetaOrder,
        label: "Keeta",
    },
};

// ─────────────────────────────────────────────────────────────────────────────
// loadAggregatorConfigs
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Load all active aggregator configs with order integration enabled.
 * Only returns configs for known aggregators (those in CLIENT_REGISTRY).
 *
 * @returns {Promise<Array<{id: string, [key: string]: any}>>}
 */
async function loadAggregatorConfigs() {
    const snapshot = await db.collection("aggregators")
        .where("isActive", "==", true)
        .get();

    const configs = [];
    snapshot.forEach((doc) => {
        const data = doc.data();
        if (data.orderApiConfig?.enabled !== true) return;

        const sourceKey = (data.sourceKey || doc.id || "").toLowerCase().trim();
        if (!CLIENT_REGISTRY[sourceKey]) {
            logger.warn(`[Ingestion] Unknown aggregator sourceKey "${sourceKey}" — skipping`);
            return;
        }

        configs.push({ id: doc.id, ...data });
    });

    return configs;
}

// ─────────────────────────────────────────────────────────────────────────────
// resolveCredentials
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Resolve plaintext credentials from the private subcollection when the
 * main document has masked values (contains "•").
 *
 * @param {object} config
 * @returns {Promise<object>} config with resolved credentials
 */
async function resolveCredentials(config) {
    if (!config?.orderApiConfig) return config;

    const orderApi = config.orderApiConfig;
    const hasMaskedKey = orderApi.apiKey && String(orderApi.apiKey).includes("•");
    const hasMaskedSecret = orderApi.apiSecret && String(orderApi.apiSecret).includes("•");
    const hasMaskedWebhookSecret = orderApi.webhookSecret && String(orderApi.webhookSecret).includes("•");

    if (!hasMaskedKey && !hasMaskedSecret && !hasMaskedWebhookSecret) return config;

    try {
        const credSnap = await db
            .collection("aggregators")
            .doc(config.id)
            .collection("private")
            .doc("credentials")
            .get();

        if (!credSnap.exists) {
            logger.warn(`[Ingestion] Private credentials doc missing for aggregator ${config.id}`);
            return config;
        }

        const creds = credSnap.data() || {};
        return {
            ...config,
            orderApiConfig: {
                ...orderApi,
                apiKey: hasMaskedKey ? (creds.apiKey || "") : orderApi.apiKey,
                apiSecret: hasMaskedSecret ? (creds.apiSecret || "") : orderApi.apiSecret,
                webhookSecret: hasMaskedWebhookSecret ? (creds.webhookSecret || "") : (orderApi.webhookSecret || ""),
            },
        };
    } catch (err) {
        logger.error(`[Ingestion] Failed to resolve credentials for ${config.id}:`, err.message);
        return config;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// _validateConfig
// ─────────────────────────────────────────────────────────────────────────────

function _collectStoreIds(orderApi = {}) {
    const ids = [];
    if (orderApi.storeId && String(orderApi.storeId).trim() !== "") {
        ids.push(String(orderApi.storeId).trim());
    }
    if (orderApi.branchStoreIds && typeof orderApi.branchStoreIds === "object") {
        for (const val of Object.values(orderApi.branchStoreIds)) {
            if (val && String(val).trim() !== "") {
                ids.push(String(val).trim());
            }
        }
    }
    return [...new Set(ids)];
}

function _validateConfig(config) {
    const orderApi = config.orderApiConfig;
    const sourceKey = (config.sourceKey || config.id || "").toLowerCase().trim();
    if (!orderApi) return { valid: false, reason: "missing_order_api_config" };
    if (!orderApi.enabled) return { valid: false, reason: "integration_disabled" };
    if (!orderApi.apiKey || String(orderApi.apiKey).includes("•")) {
        return { valid: false, reason: "api_key_not_set_or_still_masked" };
    }
    const requiresSecret = sourceKey === "talabat" || sourceKey === "keeta";
    if (requiresSecret && (!orderApi.apiSecret || String(orderApi.apiSecret).includes("•"))) {
        return { valid: false, reason: "api_secret_not_set_or_still_masked" };
    }
    if (_collectStoreIds(orderApi).length === 0) {
        return { valid: false, reason: "store_id_not_set" };
    }
    if (orderApi.baseUrl && String(orderApi.baseUrl).trim() !== "") {
        const cleanUrl = String(orderApi.baseUrl).trim();
        try {
            const parsed = new URL(cleanUrl);
            if (parsed.protocol !== "https:") {
                return { valid: false, reason: "base_url_must_be_https" };
            }
        } catch (_) {
            return { valid: false, reason: "invalid_base_url" };
        }
    }
    return { valid: true };
}

// ─────────────────────────────────────────────────────────────────────────────
// _updateHealthMetrics
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Write health metrics to Firestore after each poll attempt.
 * Non-blocking — errors are swallowed to not affect the main flow.
 *
 * @param {string} aggregatorId
 * @param {'connected'|'error'|'polling'} status
 * @param {object} [extra]   - Additional fields to merge
 */
async function _updateHealthMetrics(aggregatorId, status, extra = {}) {
    try {
        const updatePayload = {
            "orderApiConfig.connectionStatus": status,
            "orderApiConfig.lastPolledAt": admin.firestore.FieldValue.serverTimestamp(),
            ...extra,
        };
        if (status === "connected") {
            updatePayload["orderApiConfig.consecutiveErrors"] = 0;
            updatePayload["orderApiConfig.lastSuccessAt"] = admin.firestore.FieldValue.serverTimestamp();
            updatePayload["orderApiConfig.lastError"] = null;
        }
        await db.collection("aggregators").doc(aggregatorId).update(updatePayload);
    } catch (e) {
        // Best-effort — do not throw
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// _updateHealthMetricsOnError
// ─────────────────────────────────────────────────────────────────────────────

async function _updateHealthMetricsOnError(aggregatorId, error) {
    try {
        await db.collection("aggregators").doc(aggregatorId).update({
            "orderApiConfig.connectionStatus": "error",
            "orderApiConfig.lastError": error instanceof AggregatorApiError
                ? `[${error.type}${error.statusCode ? `:${error.statusCode}` : ""}] ${error.message}`
                : String(error.message || error),
            "orderApiConfig.consecutiveErrors": admin.firestore.FieldValue.increment(1),
            "orderApiConfig.lastPolledAt": admin.firestore.FieldValue.serverTimestamp(),
        });
    } catch (e) {
        // Best-effort
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// _checkForDuplicates
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Batch check Firestore for already-ingested order IDs.
 * Uses chunked `in` queries (Firestore limit: 30 per `in` clause).
 *
 * @param {string} sourceKey
 * @param {string[]} externalIds
 * @returns {Promise<Set<string>>} Set of already-existing external order IDs
 */
async function _checkForDuplicates(sourceKey, externalIds) {
    if (externalIds.length === 0) return new Set();

    const existingIds = new Set();
    const chunkSize = 30;

    const queries = [];
    for (let i = 0; i < externalIds.length; i += chunkSize) {
        const chunk = externalIds.slice(i, i + chunkSize);
        queries.push(
            db.collection("Orders")
                .where("source", "==", sourceKey)
                .where("externalOrderId", "in", chunk)
                .select("externalOrderId")
                .get()
        );
    }

    const results = await Promise.all(queries);
    for (const snap of results) {
        for (const doc of snap.docs) {
            existingIds.add(doc.data().externalOrderId);
        }
    }

    return existingIds;
}

// ─────────────────────────────────────────────────────────────────────────────
// _writeBatch
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Write orders to Firestore in batches of FIRESTORE_BATCH_SIZE.
 *
 * @param {Array<{mapped: object}>} newOrders
 * @returns {Promise<Array<{ref: FirebaseFirestore.DocumentReference, order: object}>>}
 */
function _applyBranchFallback(mapped, orderApi = {}) {
    if (Array.isArray(mapped.branchIds) && mapped.branchIds.length > 0) {
        return mapped;
    }
    const defaultBranchId = orderApi.defaultBranchId ? String(orderApi.defaultBranchId).trim() : "";
    if (defaultBranchId) {
        return {
            ...mapped,
            branchIds: [defaultBranchId],
            branchMappingFallback: true,
        };
    }
    return {
        ...mapped,
        needsBranchMapping: true,
    };
}

function _buildPolledOrderDoc(mapped, label, sourceKey) {
    const orderType = mapped.Order_type || mapped.orderType || "delivery";
    return {
        ...mapped,
        source: sourceKey,
        aggregatorSource: sourceKey,
        aggregatorName: mapped.aggregatorName || label,
        orderType,
        Order_type: orderType,
        status: mapped.status || "pending",
        orderStatus: mapped.orderStatus || "pending",
        isAggregatorOrder: true,
        timestamp: admin.firestore.FieldValue.serverTimestamp(),
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
        createdAtMs: Date.now(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    };
}

async function _writeSyncLogSafe(aggregatorId, action, branchId, results, initiatedBy = "ingestion_worker") {
    if (!aggregatorId) return;
    try {
        await db.collection("aggregators").doc(aggregatorId).collection("syncLogs").add({
            action,
            branchId: branchId || "all",
            results,
            initiatedBy,
            timestamp: admin.firestore.FieldValue.serverTimestamp(),
        });
    } catch (_) {
        // Best-effort
    }
}

async function _writeBatch(newOrders, label = "Aggregator", sourceKey = "") {
    const writtenRefs = [];

    for (let i = 0; i < newOrders.length; i += FIRESTORE_BATCH_SIZE) {
        const chunk = newOrders.slice(i, i + FIRESTORE_BATCH_SIZE);
        const batch = db.batch();
        const chunkEntries = [];

        for (const { mapped } of chunk) {
            const effectiveSource = sourceKey || mapped.source;
            const docId = sanitizeFirestoreId(`${effectiveSource}_${mapped.externalOrderId}`);
            const docRef = db.collection("Orders").doc(docId);
            const orderDoc = _buildPolledOrderDoc(mapped, label, effectiveSource);
            batch.create(docRef, orderDoc);
            const aggBranchIds = Array.isArray(mapped.branchIds)
                ? [...new Set(mapped.branchIds.map((b) => String(b || "").trim()).filter(Boolean))]
                : [];
            if (aggBranchIds.length > 0) {
                batch.set(db.collection("pos_inventory_outbox").doc(docId), {
                    orderId: docId,
                    action: "deduct",
                    status: "pending",
                    branchIds: aggBranchIds,
                    recordedBy: `${effectiveSource}_polling`,
                    source: effectiveSource,
                    attempts: 0,
                    createdAt: admin.firestore.FieldValue.serverTimestamp(),
                    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
                }, { merge: true });
            }
            chunkEntries.push({ ref: docRef, mapped: orderDoc });
        }

        try {
            await batch.commit();
            writtenRefs.push(...chunkEntries);
            logger.info(`[Ingestion] Batch write committed: ${chunkEntries.length} orders`);
        } catch (batchErr) {
            const isAlreadyExists = batchErr?.code === 6 || String(batchErr?.message || "").includes("ALREADY_EXISTS");
            if (!isAlreadyExists) throw batchErr;

            // Race with webhook: fall back to per-order create so existing live orders are never overwritten
            for (const entry of chunkEntries) {
                try {
                    const effectiveSource = sourceKey || entry.mapped.source;
                    const singleBatch = db.batch();
                    singleBatch.create(entry.ref, entry.mapped);
                    const aggBranchIds = Array.isArray(entry.mapped.branchIds)
                        ? [...new Set(entry.mapped.branchIds.map((b) => String(b || "").trim()).filter(Boolean))]
                        : [];
                    if (aggBranchIds.length > 0) {
                        singleBatch.set(db.collection("pos_inventory_outbox").doc(entry.ref.id), {
                            orderId: entry.ref.id,
                            action: "deduct",
                            status: "pending",
                            branchIds: aggBranchIds,
                            recordedBy: `${effectiveSource}_polling`,
                            source: effectiveSource,
                            attempts: 0,
                            createdAt: admin.firestore.FieldValue.serverTimestamp(),
                            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
                        }, { merge: true });
                    }
                    await singleBatch.commit();
                    writtenRefs.push(entry);
                } catch (singleErr) {
                    const dup = singleErr?.code === 6 || String(singleErr?.message || "").includes("ALREADY_EXISTS");
                    if (!dup) throw singleErr;
                    logger.info(`[Ingestion] Skipping concurrent duplicate order ${entry.ref.id}`);
                }
            }
        }
    }

    return writtenRefs;
}

// ─────────────────────────────────────────────────────────────────────────────
// pollAggregatorOrders — Main entry point
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Poll a single aggregator for new orders, map them, deduplicate, write to Firestore.
 *
 * @param {object} config  - Aggregator config document (credentials must already be resolved)
 * @returns {Promise<{success: boolean, fetched: number, ingested: number, accepted: number, skipped: number, reason?: string}>}
 */
async function pollAggregatorOrders(config, options = {}) {
    config = await resolveCredentials(config);

    const sourceKey = (config.sourceKey || config.id || "").toLowerCase().trim();
    const registry = CLIENT_REGISTRY[sourceKey];

    if (!registry) {
        logger.warn(`[Ingestion] Unsupported aggregator: ${sourceKey}`);
        return { success: false, fetched: 0, ingested: 0, accepted: 0, skipped: 0, reason: "unsupported_source" };
    }

    const validation = _validateConfig(config);
    if (!validation.valid) {
        logger.info(`[Ingestion] Skipping ${config.name || config.id}: ${validation.reason}`);
        return { success: false, fetched: 0, ingested: 0, accepted: 0, skipped: 0, reason: validation.reason };
    }

    const orderApi = config.orderApiConfig;
    if (options.respectInterval && orderApi.lastPolledAt) {
        const lastMs = typeof orderApi.lastPolledAt.toDate === "function"
            ? orderApi.lastPolledAt.toDate().getTime()
            : Number(orderApi.lastPolledAt) || 0;
        const intervalMins = Math.min(Math.max(Number(orderApi.pollingIntervalMinutes) || 2, 1), 60);
        // 15s jitter buffer so scheduled ticks aligned to 2m intervals aren't skipped prematurely
        if (lastMs > 0 && Date.now() - lastMs < intervalMins * 60000 - 15000) {
            return { success: true, fetched: 0, ingested: 0, accepted: 0, skipped: 0, reason: "interval_not_elapsed" };
        }
    }

    if (!circuitBreakerAllows(config.id)) {
        logger.warn(`[Ingestion] Circuit breaker OPEN for ${config.id} — skipping poll`);
        return { success: false, fetched: 0, ingested: 0, accepted: 0, skipped: 0, reason: "circuit_breaker_open" };
    }

    const { client, mapper, label } = registry;
    const storeIds = _collectStoreIds(orderApi);
    const clientOpts = {
        authMode: orderApi.authMode || "",
        apiProfile: orderApi.apiProfile || "",
        authHeaderMode: orderApi.authHeaderMode || "",
        chainId: orderApi.chainId || "",
        authPath: orderApi.authPath || "",
        ordersPath: orderApi.ordersPath || "",
        statusPath: orderApi.statusPath || "",
        acceptMethod: orderApi.acceptMethod || "",
        circuitKey: config.id,
    };

    let rawOrders = [];
    const branchPollErrors = [];
    for (const sId of storeIds) {
        try {
            const batch = await client.fetchNewOrders(
                orderApi.apiKey,
                orderApi.apiSecret,
                sId,
                orderApi.environment || "sandbox",
                orderApi.baseUrl || "",
                clientOpts
            );
            rawOrders.push(...batch);
        } catch (branchErr) {
            logger.error(`[Ingestion][${label}] fetchNewOrders failed for store ${sId}:`, branchErr.message || branchErr);
            branchPollErrors.push({ storeId: sId, error: branchErr });
            await _writeSyncLogSafe(config.id, "poll_orders", sId, {
                success: false,
                storeId: sId,
                error: branchErr.message || String(branchErr),
            });
        }
    }

    if (branchPollErrors.length > 0 && branchPollErrors.length === storeIds.length) {
        const lastError = branchPollErrors[branchPollErrors.length - 1].error;
        await _updateHealthMetricsOnError(config.id, lastError);
        throw lastError;
    }

    if (rawOrders.length > MAX_ORDERS_PER_POLL) {
        logger.warn(`[Ingestion][${label}] Capping ${rawOrders.length} orders to ${MAX_ORDERS_PER_POLL}`);
        rawOrders = rawOrders.slice(0, MAX_ORDERS_PER_POLL);
    }

    logger.info(`[Ingestion][${label}] Fetched ${rawOrders.length} raw orders across ${storeIds.length} store(s)`);

    const mappedOrders = [];
    let skippedCount = 0;
    for (const rawOrder of rawOrders) {
        try {
            const mapped = _applyBranchFallback(mapper(rawOrder, orderApi.branchStoreIds || {}), orderApi);
            if (!mapped.externalOrderId) {
                logger.error(`[Ingestion][${label}] Mapper produced no externalOrderId`, rawOrder);
                skippedCount++;
                continue;
            }
            if (mapped.needsBranchMapping) {
                logger.warn(`[Ingestion][${label}] Order ${mapped.externalOrderId} has no mapped branchId — flagged needsBranchMapping`);
            }
            mappedOrders.push({ raw: rawOrder, mapped });
        } catch (err) {
            logger.error(`[Ingestion][${label}] Mapping failed for order:`, err.message, rawOrder);
            skippedCount++;
        }
    }

    if (mappedOrders.length === 0) {
        await _updateHealthMetrics(config.id, "connected");
        return { success: true, fetched: rawOrders.length, ingested: 0, accepted: 0, skipped: skippedCount, reason: "no_mappable_orders" };
    }

    const externalIds = mappedOrders.map((o) => o.mapped.externalOrderId);
    const existingIds = await _checkForDuplicates(sourceKey, externalIds);

    const newOrders = mappedOrders.filter((o) => !existingIds.has(o.mapped.externalOrderId));
    const duplicateCount = mappedOrders.length - newOrders.length;
    if (duplicateCount > 0) {
        logger.info(`[Ingestion][${label}] Skipped ${duplicateCount} duplicate orders`);
    }

    let ingestedCount = 0;
    let acceptedCount = 0;
    let writtenRefs = [];

    if (newOrders.length > 0) {
        try {
            writtenRefs = await _writeBatch(newOrders, label, sourceKey);
            ingestedCount = writtenRefs.length;
        } catch (err) {
            logger.error(`[Ingestion][${label}] Batch write failed:`, err.message);
            await _updateHealthMetricsOnError(config.id, err);
            throw err;
        }

        if (orderApi.autoAcceptOrders === true) {
            const acceptResults = await Promise.allSettled(
                writtenRefs.map(async ({ ref, mapped }) => {
                    const extId = mapped.externalOrderId;
                    const statusTarget = sourceKey === "talabat"
                        ? (mapped.externalOrderToken || extId)
                        : extId;
                    const resolvedStoreId = resolveStoreIdForBranch(orderApi, mapped.branchIds, storeIds);
                    try {
                        await client.acceptOrder(
                            orderApi.apiKey,
                            orderApi.apiSecret,
                            resolvedStoreId,
                            statusTarget,
                            orderApi.environment || "sandbox",
                            orderApi.baseUrl || "",
                            clientOpts
                        );
                        await ref.update({
                            status: "preparing",
                            orderStatus: "preparing",
                            "externalStatusSync.lastSyncedStatus": "preparing",
                            "externalStatusSync.lastSyncedAt": admin.firestore.FieldValue.serverTimestamp(),
                            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
                        });
                        acceptedCount++;
                        logger.info(`[Ingestion][${label}] Auto-accepted order ${extId} (store ${resolvedStoreId})`);
                    } catch (acceptErr) {
                        logger.error(`[Ingestion][${label}] Auto-accept failed for ${extId}:`, acceptErr.message);
                        await _writeSyncLogSafe(config.id, "auto_accept_order", mapped.branchIds?.[0] || "all", {
                            success: false,
                            orderId: ref.id,
                            externalOrderId: extId,
                            storeId: resolvedStoreId,
                            error: acceptErr.message || String(acceptErr),
                        });
                    }
                })
            );

            const acceptFailures = acceptResults.filter((r) => r.status === "rejected").length;
            if (acceptFailures > 0) {
                logger.warn(`[Ingestion][${label}] ${acceptFailures} auto-accept call(s) failed`);
            }
        }
    }

    await _updateHealthMetrics(config.id, "connected", {
        "orderApiConfig.lastIngestedCount": ingestedCount,
        ...(ingestedCount > 0
            ? { "orderApiConfig.totalOrdersIngested": admin.firestore.FieldValue.increment(ingestedCount) }
            : {}),
    });

    const result = {
        success: true,
        fetched: rawOrders.length,
        ingested: ingestedCount,
        accepted: acceptedCount,
        skipped: skippedCount + duplicateCount,
    };

    logger.info(`[Ingestion][${label}] Poll complete:`, result);
    return result;
}

async function testCredentials(config) {
    config = await resolveCredentials(config);

    const sourceKey = (config.sourceKey || config.id || "").toLowerCase().trim();
    const registry = CLIENT_REGISTRY[sourceKey];

    if (!registry) {
        return { success: false, message: `Aggregator "${sourceKey}" does not support order integration.` };
    }

    const orderApi = config.orderApiConfig;
    if (!orderApi) {
        return { success: false, message: "No integration configuration details provided." };
    }

    const validation = _validateConfig(config);
    if (!validation.valid) {
        const msgs = {
            "api_key_not_set_or_still_masked": "API key is empty or still masked. Please enter a valid API key.",
            "api_secret_not_set_or_still_masked": "API secret is required for OAuth authentication. Please enter a valid API secret.",
            "store_id_not_set": "Store / Merchant ID cannot be empty (set Default Store ID or at least one Branch Store ID).",
            "base_url_must_be_https": "Base URL override must start with https://",
            "invalid_base_url": "Base URL override is not a valid URL.",
            "integration_disabled": "Integration is disabled.",
        };
        return { success: false, message: msgs[validation.reason] || `Validation failed: ${validation.reason}` };
    }

    const storeIds = _collectStoreIds(orderApi);
    const environment = orderApi.environment || "sandbox";
    const resolvedBaseUrl = resolveAggregatorBaseUrl(sourceKey, environment, orderApi.baseUrl || "");
    const authProfile = sourceKey === "talabat"
        ? inferTalabatAuthMode(resolvedBaseUrl, orderApi.authMode || "")
        : sourceKey === "keeta"
            ? inferKeetaApiProfile(resolvedBaseUrl, orderApi.apiProfile || "")
            : "api_key_bearer";
    const clientOpts = {
        authMode: orderApi.authMode || "",
        apiProfile: orderApi.apiProfile || "",
        authHeaderMode: orderApi.authHeaderMode || "",
        chainId: orderApi.chainId || "",
        authPath: orderApi.authPath || "",
        ordersPath: orderApi.ordersPath || "",
        statusPath: orderApi.statusPath || "",
        acceptMethod: orderApi.acceptMethod || "",
        circuitKey: config.id,
    };

    try {
        const orders = await registry.client.fetchNewOrders(
            orderApi.apiKey,
            orderApi.apiSecret,
            storeIds[0],
            environment,
            orderApi.baseUrl || "",
            clientOpts
        );
        return {
            success: true,
            message: `Successfully connected to ${config.name || registry.label} (${environment}) API. ${orders.length} pending order(s) available.`,
            ordersAvailable: orders.length,
            resolvedBaseUrl,
            authProfile,
            storeIdTested: storeIds[0],
            webhookConfigured: Boolean(orderApi.webhookSecret && !String(orderApi.webhookSecret).includes("•")),
        };
    } catch (error) {
        logger.error(`[TestCredentials] Failed for ${config.name || config.id}:`, error.message);
        const friendlyMsg = _friendlyAuthError(error, config.name || registry.label);
        return {
            success: false,
            message: friendlyMsg,
            resolvedBaseUrl,
            authProfile,
            storeIdTested: storeIds[0],
        };
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Internal helpers
// ─────────────────────────────────────────────────────────────────────────────

function _friendlyAuthError(error, name) {
    if (error instanceof AggregatorApiError) {
        if (error.type === "auth") {
            return `Authentication failed for ${name}. Please verify your API key and secret are correct.`;
        }
        if (error.type === "not_found") {
            return `Store/Merchant ID not found on ${name}. Please verify your Store ID.`;
        }
        if (error.type === "rate_limited") {
            return `Rate limit hit on ${name} API. Please wait a moment and try again.`;
        }
        if (error.type === "timeout") {
            return `${name} API timed out. The API may be temporarily unavailable.`;
        }
        if (error.type === "network") {
            return `Cannot reach ${name} API. Check network connectivity and the Base URL setting.`;
        }
    }
    return `Connection failed: ${error.message || String(error)}`;
}

// ─────────────────────────────────────────────────────────────────────────────
// Exports
// ─────────────────────────────────────────────────────────────────────────────

module.exports = {
    loadAggregatorConfigs,
    pollAggregatorOrders,
    testCredentials,
    resolveCredentials,
    applyBranchFallback: _applyBranchFallback,
    buildPolledOrderDoc: _buildPolledOrderDoc,
    CLIENT_REGISTRY,
    __private: {
        _collectStoreIds,
        _validateConfig,
        _applyBranchFallback,
        _buildPolledOrderDoc,
    },
};
