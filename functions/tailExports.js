"use strict";

function registerTailExports(exports, deps) {
  const {
    FIRESTORE_TRIGGER_REGION,
    FieldValue,
    GCP_LOCATION,
    GCP_PROJECT_ID,
    HttpsError,
    admin,
    assertCanManageAggregatorIntegration,
    chunkArray,
    crypto,
    db,
    hasTruthyPermission,
    isAggregatorOrder,
    loadCallableStaffData,
    loadRawAppFeaturesDoc,
    logStatusChange,
    logger,
    normalizeIdList,
    normalizeStaffRole,
    onCall,
    onDocumentCreated,
    onDocumentUpdated,
    onDocumentWritten,
    onRequest,
    onSchedule,
    primaryBranchId,
    processBranchStatus,
    qrOrderTerminalForSession,
    requireServerFunctionFeature,
    serverFunctionFeatureEnabled
  } = deps;

const QR_ACTIVE_REQUEST_STATUSES = ['pending', 'acknowledged', 'open', 'in_progress'];
// Firestore caps combined IN disjunctions at 30: 7 * 4 = 28 <= 30.
const QR_SESSION_REQUEST_CHUNK_SIZE = Math.max(1, Math.floor(30 / QR_ACTIVE_REQUEST_STATUSES.length));
const QR_TABLE_ROOTS = ['Tables', 'tables', 'DineInTables'];

function resolveQrSessionBranchId(session = {}) {
    if (typeof primaryBranchId === 'function') {
        const resolved = primaryBranchId(session);
        if (resolved) return resolved;
    }
    return normalizeIdList(session.branchIds)[0] || '';
}

function resolveBranchTableRoot(branchData = {}, tableId = '') {
    const cleanId = String(tableId || '').trim();
    for (const root of QR_TABLE_ROOTS) {
        const map = branchData?.[root];
        if (map && typeof map === 'object' && !Array.isArray(map) && Object.prototype.hasOwnProperty.call(map, cleanId)) {
            return { root, table: map[cleanId] || {}, exists: true };
        }
    }
    return { root: 'Tables', table: null, exists: false };
}

async function applyBranchTableUpdatesSafely(branchSessionEntries, markDirty = false) {
    const grouped = new Map();
    for (const entry of branchSessionEntries) {
        if (!entry.branchId || !entry.tableId) continue;
        if (!grouped.has(entry.branchId)) grouped.set(entry.branchId, []);
        grouped.get(entry.branchId).push(entry);
    }

    let updatedBranchCount = 0;
    for (const [branchId, entries] of grouped.entries()) {
        try {
            const branchRef = db.collection('Branch').doc(branchId);
            const branchSnap = await branchRef.get();
            if (!branchSnap.exists) {
                logger.warn(`[QR] Timeout cleanup skipped missing Branch/${branchId}`);
                continue;
            }
            const branchData = branchSnap.data() || {};
            const update = {};
            for (const { tableId, sessionId } of entries) {
                const { root, table, exists } = resolveBranchTableRoot(branchData, tableId);
                if (!exists) continue;
                // Only clear QR session flags if this session still owns the table
                if (table.qrSessionId && table.qrSessionId !== sessionId) continue;
                update[`${root}.${tableId}.qrSessionActive`] = false;
                update[`${root}.${tableId}.qrSessionId`] = FieldValue.delete();
                if (markDirty) {
                    update[`${root}.${tableId}.status`] = 'dirty';
                    update[`${root}.${tableId}.dirtyAt`] = FieldValue.serverTimestamp();
                }
            }
            if (Object.keys(update).length > 0) {
                await branchRef.update(update);
                updatedBranchCount++;
            }
        } catch (err) {
            logger.warn(`[QR] Timeout cleanup branch update failed for ${branchId}:`, err?.message || err);
        }
    }
    return updatedBranchCount;
}

exports.qrSessionTimeoutCheck = onSchedule(
    { schedule: "every 5 minutes", region: GCP_LOCATION },
    async () => {
        if (!(await serverFunctionFeatureEnabled('qrSessionTimeoutCheck'))) return null;
        const now = FieldValue.serverTimestamp();
        const thirtyMinutesAgo = new Date(Date.now() - 30 * 60 * 1000);

        // 1. Stale open/ordering sessions (empty orders, inactive > 30m)
        const staleSessions = await db.collection('qr_sessions')
            .where('status', 'in', ['open', 'ordering'])
            .where('lastActivityAt', '<', thirtyMinutesAgo)
            .limit(50)
            .get();

        if (!staleSessions.empty) {
            const sessionUpdates = [];

            for (const doc of staleSessions.docs) {
                const session = doc.data() || {};
                const sessionBranchId = resolveQrSessionBranchId(session);
                if (!sessionBranchId) continue;

                const orderIds = normalizeIdList(session.orderIds).slice(0, 20);
                if (orderIds.length > 0) {
                    // Check if all orders are in a terminal state (paid, cancelled, completed)
                    const orderSnaps = await Promise.all(
                        orderIds.map((id) => db.collection('Orders').doc(id).get())
                    );
                    const allTerminal = orderSnaps.every((snap) =>
                        !snap.exists || qrOrderTerminalForSession(snap.data() || {})
                    );
                    if (!allTerminal) continue; // Skip — has genuinely active orders
                }

                sessionUpdates.push({
                    ref: doc.ref,
                    branchId: sessionBranchId,
                    tableId: session.tableId,
                    sessionId: doc.id,
                });
            }

            if (sessionUpdates.length > 0) {
                const sessionBatch = db.batch();
                for (const { ref } of sessionUpdates) {
                    sessionBatch.update(ref, {
                        status: 'closed',
                        closedAt: now,
                        closeReason: 'timeout',
                        closedReason: 'timeout',
                        lastActivityAt: now,
                        qrSessionRevision: FieldValue.increment(1),
                    });
                }
                await sessionBatch.commit();

                // Resolve orphaned service requests for timed-out sessions (disjunction-safe chunk size)
                const closingSessionIds = sessionUpdates.map(({ sessionId }) => sessionId);
                for (const chunk of chunkArray(closingSessionIds, QR_SESSION_REQUEST_CHUNK_SIZE)) {
                    const orphanedRequests = await db.collection('qr_service_requests')
                        .where('sessionId', 'in', chunk)
                        .where('status', 'in', QR_ACTIVE_REQUEST_STATUSES)
                        .limit(100)
                        .get();
                    if (!orphanedRequests.empty) {
                        const reqBatch = db.batch();
                        orphanedRequests.docs.forEach((doc) => {
                            reqBatch.update(doc.ref, {
                                status: 'resolved',
                                resolvedAt: now,
                                resolvedBy: 'system_timeout',
                                resolution: 'session_timed_out',
                            });
                        });
                        await reqBatch.commit();
                        logger.log(`[QR] Resolved ${orphanedRequests.size} orphaned service requests for timed-out sessions`);
                    }
                }

                const updatedBranches = await applyBranchTableUpdatesSafely(sessionUpdates, false);
                logger.log(`[QR] Auto-closed ${sessionUpdates.length} stale sessions across ${updatedBranches} branches`);
            }
        }

        // 2. Cleanup sessions stuck in waiting_payment for > 4 hours (abandoned / payment terminal failure)
        const fourHoursAgo = new Date(Date.now() - 4 * 60 * 60 * 1000);
        const stuckPaymentSessions = await db.collection('qr_sessions')
            .where('status', '==', 'waiting_payment')
            .where('lastActivityAt', '<', fourHoursAgo)
            .limit(20)
            .get();

        if (!stuckPaymentSessions.empty) {
            const stuckUpdates = [];

            for (const doc of stuckPaymentSessions.docs) {
                const session = doc.data() || {};
                const branchId = resolveQrSessionBranchId(session);
                if (!branchId) continue;

                // Guard against closing waiting_payment sessions that still have unpaid/active orders
                const orderIds = normalizeIdList(session.orderIds).slice(0, 20);
                if (orderIds.length > 0) {
                    const orderSnaps = await Promise.all(
                        orderIds.map((id) => db.collection('Orders').doc(id).get())
                    );
                    const allTerminal = orderSnaps.every((snap) =>
                        !snap.exists || qrOrderTerminalForSession(snap.data() || {})
                    );
                    if (!allTerminal) {
                        logger.warn(`[QR] Keeping stuck waiting_payment session ${doc.id} open due to active unpaid orders`);
                        continue;
                    }
                }

                stuckUpdates.push({
                    ref: doc.ref,
                    branchId,
                    tableId: session.tableId,
                    sessionId: doc.id,
                });
            }

            if (stuckUpdates.length > 0) {
                const paymentSessionBatch = db.batch();
                for (const { ref } of stuckUpdates) {
                    paymentSessionBatch.update(ref, {
                        status: 'closed',
                        closedAt: now,
                        closeReason: 'payment_timeout',
                        closedReason: 'payment_timeout',
                        lastActivityAt: now,
                        qrSessionRevision: FieldValue.increment(1),
                    });
                }
                await paymentSessionBatch.commit();

                // Resolve orphaned service requests for stuck payment sessions (disjunction-safe chunk size)
                const stuckSessionIds = stuckUpdates.map(({ sessionId }) => sessionId);
                for (const chunk of chunkArray(stuckSessionIds, QR_SESSION_REQUEST_CHUNK_SIZE)) {
                    const orphanedRequests = await db.collection('qr_service_requests')
                        .where('sessionId', 'in', chunk)
                        .where('status', 'in', QR_ACTIVE_REQUEST_STATUSES)
                        .limit(100)
                        .get();
                    if (!orphanedRequests.empty) {
                        const reqBatch = db.batch();
                        orphanedRequests.docs.forEach((doc) => {
                            reqBatch.update(doc.ref, {
                                status: 'resolved',
                                resolvedAt: now,
                                resolvedBy: 'system_timeout',
                                resolution: 'session_payment_timeout',
                            });
                        });
                        await reqBatch.commit();
                    }
                }

                const updatedBranches = await applyBranchTableUpdatesSafely(stuckUpdates, true);
                logger.log(`[QR] Auto-closed ${stuckUpdates.length} stuck waiting_payment sessions across ${updatedBranches} branches`);
            }
        }
    }
);

/**
 * onMenuItemWrite — Trigger to invalidate menu snapshot cache when menu items change.
 */
exports.onMenuItemWrite = onDocumentWritten(
    { document: "menu_items/{itemId}", region: FIRESTORE_TRIGGER_REGION },
    async (event) => {
        const afterData = event.data?.after?.data() || {};
        const beforeData = event.data?.before?.data() || {};
        const branchIds = Array.from(new Set([
            ...(Array.isArray(afterData.branchIds) ? afterData.branchIds : []),
            ...(Array.isArray(beforeData.branchIds) ? beforeData.branchIds : [])
        ]));

        for (const branchId of branchIds) {
            if (!branchId) continue;
            await db.collection('menu_snapshots').doc(String(branchId)).set({
                isDirty: true,
                dirtyAt: FieldValue.serverTimestamp(),
            }, { merge: true }).catch(err => logger.warn(`[QR] Failed to dirty menu snapshot for branch ${branchId}:`, err));
        }
    }
);

require("./recoveredFunctions").registerRecoveredFunctions(exports, {
    admin,
    db,
    FieldValue,
    HttpsError,
    onCall,
    onRequest,
    onSchedule,
    onDocumentCreated,
    onDocumentUpdated,
    onDocumentWritten,
    logger,
    GCP_LOCATION,
    FIRESTORE_TRIGGER_REGION,
    GCP_PROJECT_ID,
    requireServerFunctionFeature,
    serverFunctionFeatureEnabled,
    loadCallableStaffData,
    normalizeStaffRole,
    normalizeIdList,
    processBranchStatus,
    logStatusChange,
});

require("./centralKitchenV2").registerCentralKitchenV2(exports, {
    admin,
    db,
    FieldValue,
    HttpsError,
    onCall,
    logger,
    GCP_LOCATION,
    requireServerFunctionFeature,
    loadCallableStaffData,
    normalizeStaffRole,
    normalizeIdList,
});

require("./walletFunctions").registerWalletFunctions(exports, {
    db,
    FieldValue,
    HttpsError,
    onCall,
    onSchedule,
    onDocumentWritten,
    logger,
    GCP_LOCATION,
    FIRESTORE_TRIGGER_REGION,
    requireServerFunctionFeature,
    loadCallableStaffData,
    normalizeStaffRole,
    normalizeIdList,
});

require("./attendanceFunctions").registerAttendanceFunctions(exports, {
    db,
    FieldValue,
    HttpsError,
    onCall,
    logger,
    GCP_LOCATION,
    loadCallableStaffData,
    normalizeStaffRole,
    hasTruthyPermission,
    requireServerFunctionFeature,
});

require("./payrollFunctions").registerPayrollFunctions(exports, {
    db,
    FieldValue,
    HttpsError,
    onCall,
    logger,
    GCP_LOCATION,
    loadCallableStaffData,
    normalizeStaffRole,
    hasTruthyPermission,
    requireServerFunctionFeature,
});

// ── Aggregator Order Integration Functions ──
const {
    loadAggregatorConfigs,
    pollAggregatorOrders,
    testCredentials,
    resolveCredentials,
    applyBranchFallback,
} = require("./integrations/aggregatorOrderIngestion");
const {
    resolveStoreIdForBranch,
    normalizeWebhookSignature,
    safeTimingEqual,
    sanitizeFirestoreId,
} = require("./integrations/baseAggregatorClient");
const talabatClient = require("./integrations/talabatClient");
const snoonuClient = require("./integrations/snoonuClient");
const keetaClient = require("./integrations/keetaClient");

exports.aggregatorPollOrders = onSchedule(
    {
        region: GCP_LOCATION,
        schedule: "every 2 minutes",
        timeZone: "Asia/Qatar",
    },
    async () => {
        logger.info("[ScheduledPoll] Starting aggregator order sync polling");
        try {
            const configs = await loadAggregatorConfigs();
            logger.info(`[ScheduledPoll] Found ${configs.length} active integrations to poll`);
            const results = await Promise.allSettled(
                configs.map((config) => pollAggregatorOrders(config, { respectInterval: true }))
            );
            const errors = results.filter((r) => r.status === "rejected");
            if (errors.length > 0) {
                logger.warn(`[ScheduledPoll] Polling completed with ${errors.length} error(s)`);
            }
        } catch (err) {
            logger.error("[ScheduledPoll] Global polling failed:", err);
        }
        return null;
    }
);

exports.aggregatorTestConnection = onCall(
    { region: GCP_LOCATION },
    async (request) => {
        await assertCanManageAggregatorIntegration(request);
        const aggregatorId = request.data?.aggregatorId;
        const configOverride = request.data?.configOverride;
        if (!aggregatorId && !configOverride) {
            throw new HttpsError("invalid-argument", "aggregatorId or configOverride is required");
        }
        try {
            const doc = aggregatorId ? await db.collection("aggregators").doc(aggregatorId).get() : null;
            if ((!doc || !doc.exists) && !configOverride) {
                throw new HttpsError("not-found", "Aggregator configuration not found");
            }
            const baseConfig = doc && doc.exists ? { id: doc.id, ...doc.data() } : { id: aggregatorId || "preview" };
            const overrideApi = configOverride?.orderApiConfig && typeof configOverride.orderApiConfig === "object"
                ? configOverride.orderApiConfig
                : null;
            const mergedConfig = configOverride
                ? {
                    ...baseConfig,
                    ...configOverride,
                    id: baseConfig.id,
                    orderApiConfig: {
                        ...(baseConfig.orderApiConfig || {}),
                        ...(overrideApi || {}),
                    },
                }
                : baseConfig;
            const result = await testCredentials(mergedConfig);
            return result;
        } catch (error) {
            if (error instanceof HttpsError) throw error;
            logger.error(`[TestConnection] Failed for ${aggregatorId}:`, error);
            throw new HttpsError("internal", error.message || String(error));
        }
    }
);

exports.aggregatorForceSync = onCall(
    { region: GCP_LOCATION },
    async (request) => {
        await assertCanManageAggregatorIntegration(request);
        const aggregatorId = request.data?.aggregatorId;
        if (!aggregatorId) {
            throw new HttpsError("invalid-argument", "aggregatorId is required");
        }
        try {
            const doc = await db.collection("aggregators").doc(aggregatorId).get();
            if (!doc.exists) {
                throw new HttpsError("not-found", "Aggregator configuration not found");
            }
            const config = { id: doc.id, ...doc.data() };
            const result = await pollAggregatorOrders(config);
            return result;
        } catch (error) {
            logger.error(`[ForceSync] Failed for ${aggregatorId}:`, error);
            throw new HttpsError("internal", error.message || String(error));
        }
    }
);

// ── Omnichannel Aggregator Controls ──
const {
    handleUpdateAggregatorStoreStatus,
    handleSyncItemAvailability,
    handlePushMenuCatalogToAggregators,
    handlePushCouponToAggregator,
    handleSyncMenuItemToAggregators,
    handleEvaluateKitchenThrottling,
} = require("./aggregatorControls");

exports.updateAggregatorStoreStatus = onCall(
    { region: GCP_LOCATION },
    async (request) => handleUpdateAggregatorStoreStatus(request)
);

exports.syncItemAvailability = onCall(
    { region: GCP_LOCATION },
    async (request) => handleSyncItemAvailability(request)
);

exports.pushMenuCatalogToAggregators = onCall(
    { region: GCP_LOCATION },
    async (request) => handlePushMenuCatalogToAggregators(request)
);

exports.pushCouponToAggregator = onCall(
    { region: GCP_LOCATION },
    async (request) => {
        await requireServerFunctionFeature('pushCouponToAggregator');
        return handlePushCouponToAggregator(request);
    }
);

exports.syncMenuItemToAggregators = onCall(
    { region: GCP_LOCATION },
    async (request) => handleSyncMenuItemToAggregators(request)
);

exports.evaluateKitchenThrottling = onCall(
    { region: GCP_LOCATION },
    async (request) => handleEvaluateKitchenThrottling(request)
);

exports.aggregatorWebhookReceiver = onRequest({ region: GCP_LOCATION }, async (req, res) => {
    res.set("Allow", "POST, GET, HEAD, OPTIONS");

    if (req.method === "OPTIONS") {
        res.status(204).send("");
        return;
    }

    if (req.method === "GET" || req.method === "HEAD") {
        res.status(200).json({
            ok: true,
            service: "aggregator_webhook",
            status: "ready"
        });
        return;
    }

    if (req.method !== "POST") {
        res.status(405).json({ ok: false, error: "method_not_allowed" });
        return;
    }

    try {
        const rawBody = req.body;
        if (
            rawBody === undefined ||
            rawBody === null ||
            (typeof rawBody === "string" && rawBody.trim() === "") ||
            (Buffer.isBuffer(rawBody) && rawBody.toString("utf8").trim() === "")
        ) {
            res.status(200).json({
                ok: true,
                code: 0,
                message: "Success",
                heartbeat: true,
            });
            return;
        }
        const payload = rawBody;
        if (typeof payload !== "object" || Array.isArray(payload)) {
            res.status(400).json({ ok: false, error: "invalid_payload_format" });
            return;
        }

        // Keeta Open Platform sends empty POST {} heartbeats to verify webhook availability
        if (Object.keys(payload).length === 0) {
            res.status(200).json({
                ok: true,
                code: 0,
                message: "Success",
                heartbeat: true,
            });
            return;
        }

        const payloadStr = JSON.stringify(payload);
        if (payloadStr.length > 262144) {
            res.status(400).json({ ok: false, error: "payload_too_large" });
            return;
        }

        const source = (req.query.source || payload.source || "").toLowerCase().trim();

        if (!source || !["talabat", "snoonu", "keeta"].includes(source)) {
            res.status(400).json({ ok: false, error: "invalid_or_missing_source" });
            return;
        }

        const sourceKey = source;
        let configDoc = await db.collection("aggregators").doc(sourceKey).get();
        if (!configDoc.exists) {
            const bySource = await db.collection("aggregators").where("sourceKey", "==", sourceKey).limit(1).get();
            if (!bySource.empty) configDoc = bySource.docs[0];
        }
        if (!configDoc.exists) {
            res.status(404).json({ ok: false, error: "aggregator_config_not_found" });
            return;
        }

        // 1. Resolve private credentials for signature verification and mapping
        let config = { id: configDoc.id, ...configDoc.data() };
        config = await resolveCredentials(config);
        const orderApi = config.orderApiConfig || {};

        // 2. Strict HMAC SHA256 Signature Verification (dedicated webhookSecret only)
        const webhookSecret = orderApi.webhookSecret ? String(orderApi.webhookSecret).trim() : "";
        const isAggregatorProd = String(orderApi.environment || "sandbox").toLowerCase() === "production";

        if (!webhookSecret && isAggregatorProd) {
            logger.error(`[WebhookSecurity] Missing webhookSecret in production for ${sourceKey}. Rejecting request.`);
            res.status(401).json({ ok: false, error: "webhook_security_unconfigured" });
            return;
        }
        if (!webhookSecret && !isAggregatorProd) {
            logger.warn(`[WebhookSecurity] Accepting unsigned sandbox webhook for ${sourceKey} (configure webhookSecret before switching to production).`);
        }

        const rawSignature = req.headers["x-app-signature"] ||
            req.headers["x-deliveryhero-signature"] ||
            req.headers["x-signature"] ||
            req.headers["x-webhook-signature"] ||
            req.headers["x-talabat-signature"] ||
            req.headers["x-snoonu-signature"] ||
            req.headers["x-keeta-signature"];
        const signature = normalizeWebhookSignature(rawSignature);

        if (webhookSecret) {
            if (!signature) {
                res.status(401).json({ ok: false, error: "missing_signature_header" });
                return;
            }

            // 3. Anti-Replay Timestamp Validation (Max 300 seconds skew; handle Unix seconds or ms)
            const rawTimestamp = req.headers["x-timestamp"] ||
                req.headers["x-talabat-timestamp"] ||
                req.headers["x-keeta-timestamp"] ||
                payload.timestamp;

            if (rawTimestamp) {
                const numericTs = Number(rawTimestamp);
                const reqTime = Number.isFinite(numericTs) && numericTs > 0
                    ? (numericTs < 1e12 ? numericTs * 1000 : numericTs)
                    : Date.parse(String(rawTimestamp));
                // 30-minute tolerance avoids dropping legitimate aggregator retries after transient outages
                if (Number.isFinite(reqTime) && Math.abs(Date.now() - reqTime) > 1800000) {
                    logger.warn(`[WebhookSecurity] Replay attack detected from ${sourceKey}. Clock skew: ${Date.now() - reqTime}ms`);
                    res.status(403).json({ ok: false, error: "timestamp_out_of_bounds" });
                    return;
                }
            }

            const rawBodyBuffer = Buffer.isBuffer(req.rawBody)
                ? req.rawBody
                : Buffer.from(typeof req.body === "string" ? req.body : JSON.stringify(req.body), "utf8");

            const expectedSigHex = crypto.createHmac("sha256", webhookSecret).update(rawBodyBuffer).digest("hex");
            const expectedSigB64 = crypto.createHmac("sha256", webhookSecret).update(rawBodyBuffer).digest("base64");

            const signatureMatch =
                safeTimingEqual(signature, expectedSigHex) ||
                safeTimingEqual(signature, expectedSigB64);

            if (!signatureMatch) {
                logger.warn(`[WebhookSecurity] Cryptographic HMAC mismatch for ${sourceKey}`);
                res.status(401).json({ ok: false, error: "invalid_signature" });
                return;
            }
        }

        // 4. Normalize wrapped payloads & validate required fields
        let normalizedPayload = payload;
        let mapper;
        let label = sourceKey.charAt(0).toUpperCase() + sourceKey.slice(1);
        if (sourceKey === "talabat") {
            normalizedPayload = talabatClient.normalizeTalabatOrderPayload(payload);
            mapper = talabatClient.mapTalabatOrder;
            label = "Talabat";
            if (!normalizedPayload.orderId || !normalizedPayload.restaurantId) {
                res.status(400).json({ ok: false, error: "bad_request_missing_required_fields" });
                return;
            }
        } else if (sourceKey === "snoonu") {
            normalizedPayload = snoonuClient.normalizeSnoonuOrderPayload(payload);
            mapper = snoonuClient.mapSnoonuOrder;
            label = "Snoonu";
            if (!normalizedPayload.id || !normalizedPayload.merchant_id) {
                res.status(400).json({ ok: false, error: "bad_request_missing_required_fields" });
                return;
            }
        } else if (sourceKey === "keeta") {
            normalizedPayload = keetaClient.normalizeKeetaOrderPayload(payload);
            mapper = keetaClient.mapKeetaOrder;
            label = "Keeta";
            if (!normalizedPayload.keetaOrderId || !normalizedPayload.shopId) {
                res.status(400).json({ ok: false, error: "bad_request_missing_required_fields" });
                return;
            }
        }

        const mapped = applyBranchFallback(mapper(normalizedPayload, orderApi.branchStoreIds || {}), orderApi);
        const extId = mapped.externalOrderId;
        const eventType = String(
            payload.eventType || payload.event || payload.type ||
            (mapped.internalStatus === "cancelled" ? "ORDER_CANCELLED" : "ORDER_CREATED")
        ).trim();

        if (!extId) {
            res.status(400).json({ ok: false, error: "missing_external_order_id" });
            return;
        }
        if (mapped.needsBranchMapping) {
            logger.warn(`[WebhookIngestion][${label}] Order ${extId} has unmapped store ID — flagged needsBranchMapping`);
            db.collection("aggregators").doc(config.id).collection("syncLogs").add({
                action: "webhook_unmapped_store",
                branchId: "unmapped",
                results: {
                    success: false,
                    externalOrderId: extId,
                    message: "Store ID in webhook did not match any branchStoreIds mapping",
                },
                initiatedBy: `${sourceKey}_webhook`,
                timestamp: admin.firestore.FieldValue.serverTimestamp(),
            }).catch(() => {});
        }

        const docId = sanitizeFirestoreId(`${sourceKey}_${extId}`);
        const eventId = sanitizeFirestoreId(`${sourceKey}_${extId}_${eventType}`);
        const orderRef = db.collection("Orders").doc(docId);
        const eventRef = db.collection("webhook_events").doc(eventId);

        const normEventType = eventType.toLowerCase();
        const rawNormStatus = String(normalizedPayload.status || normalizedPayload.orderStatus || "").toLowerCase().trim();
        const isCancelEvent =
            normEventType.includes("cancel") ||
            normEventType.includes("reject") ||
            ["cancelled", "canceled", "rejected"].includes(rawNormStatus);
        const STATUS_RANK = {
            pending: 0,
            preparing: 1,
            prepared: 2,
            out_for_delivery: 3,
            delivered: 4,
            completed: 4,
            cancelled: 5,
        };

        // 5. Strict Atomic Idempotency via Firestore Transaction
        const transactionResult = await db.runTransaction(async (t) => {
            const eventSnap = await t.get(eventRef);
            if (eventSnap.exists) {
                return { isDuplicate: true };
            }

            const existingOrder = await t.get(orderRef);

            if (!existingOrder.exists) {
                // New Order Ingestion
                const orderType = mapped.Order_type || mapped.orderType || "delivery";
                const orderDoc = {
                    ...mapped,
                    orderType,
                    Order_type: orderType,
                    aggregatorName: mapped.aggregatorName || label,
                    orderStatus: mapped.orderStatus || "pending",
                    status: mapped.status || "pending",
                    source: sourceKey,
                    aggregatorSource: sourceKey,
                    isAggregatorOrder: true,
                    timestamp: admin.firestore.FieldValue.serverTimestamp(),
                    createdAt: admin.firestore.FieldValue.serverTimestamp(),
                    createdAtMs: Date.now(),
                    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
                };
                t.create(orderRef, orderDoc);
                const aggBranchIds = normalizeIdList(mapped.branchIds || (mapped.branchId ? [mapped.branchId] : []));
                if (aggBranchIds.length > 0) {
                    t.set(db.collection("pos_inventory_outbox").doc(docId), {
                        orderId: docId,
                        action: "deduct",
                        status: "pending",
                        branchIds: aggBranchIds,
                        recordedBy: `${sourceKey}_webhook`,
                        source: sourceKey,
                        attempts: 0,
                        createdAt: admin.firestore.FieldValue.serverTimestamp(),
                        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
                    }, { merge: true });
                }
            } else {
                // Lifecycle Event (Forward-only status updates; never reopen terminal/advanced orders)
                const incomingStatus = mapped.internalStatus || "";
                const existingData = existingOrder.data() || {};
                const currentStatus = String(existingData.status || existingData.orderStatus || "pending").toLowerCase().trim();
                const currentRank = STATUS_RANK[currentStatus] ?? 0;
                const incomingRank = STATUS_RANK[incomingStatus] ?? -1;

                if (isCancelEvent || incomingStatus === "cancelled") {
                    if (currentStatus !== "cancelled") {
                        t.update(orderRef, {
                            status: "cancelled",
                            orderStatus: "cancelled",
                            cancellationReason: normalizedPayload.reason || normalizedPayload.cancellationReason || "Cancelled by Aggregator",
                            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
                        });
                    }
                    if (existingData.inventoryDeducted === true && existingData.inventoryRestored !== true) {
                        const aggBranchIds = normalizeIdList(existingData.branchIds || (existingData.branchId ? [existingData.branchId] : []));
                        if (aggBranchIds.length > 0) {
                            t.set(db.collection("pos_inventory_outbox").doc(docId), {
                                orderId: docId,
                                action: "restore",
                                status: "pending",
                                branchIds: aggBranchIds,
                                recordedBy: `${sourceKey}_webhook_cancel`,
                                source: sourceKey,
                                attempts: 0,
                                updatedAt: admin.firestore.FieldValue.serverTimestamp(),
                            }, { merge: true });
                        }
                    }
                } else if (incomingStatus && incomingRank > currentRank) {
                    t.update(orderRef, {
                        status: incomingStatus,
                        orderStatus: incomingStatus,
                        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
                    });
                }
            }

            // Mark event as processed to prevent replay
            t.create(eventRef, {
                source: sourceKey,
                externalOrderId: extId,
                eventType,
                processedAt: admin.firestore.FieldValue.serverTimestamp(),
            });

            return { isDuplicate: false, isNew: !existingOrder.exists };
        });

        if (transactionResult.isDuplicate) {
            res.status(200).json({ ok: true, code: 0, message: "duplicate_event_ignored" });
            return;
        }

        res.status(200).json({
            ok: true,
            code: 0,
            message: "Success",
            orderId: orderRef.id,
            action: transactionResult.isNew ? "order_created" : "order_updated",
        });
    } catch (error) {
        logger.error("[WebhookIngestion] Failed to ingest order via webhook:", error);
        res.status(500).json({ ok: false, error: "internal_server_error" });
    }
});

// ── Automated Daily Item 86 Restoration Reset ──
exports.scheduledAggregatorAutoUn86Reset = onSchedule(
    {
        region: GCP_LOCATION,
        schedule: "0 5 * * *", // Daily at 05:00 AM Qatar time
        timeZone: "Asia/Qatar",
    },
    async () => {
        logger.info("[AutoUn86Reset] Running daily 05:00 AM item 86 auto-restoration");
        try {
            let restoredCount = 0;
            let lastDoc = null;

            while (true) {
                let query = db.collection("menu_items")
                    .where("autoRestoreDaily", "==", true)
                    .limit(200);
                if (lastDoc) query = query.startAfter(lastDoc);
                const snapshot = await query.get();
                if (snapshot.empty) break;

                const itemsToRestore = [];
                for (const doc of snapshot.docs) {
                    const data = doc.data() || {};
                    // Prefer explicit autoRestoreChannels so permanently-disabled channels stay off.
                    const allowedChannels = Array.isArray(data.autoRestoreChannels) && data.autoRestoreChannels.length > 0
                        ? data.autoRestoreChannels.map((c) => String(c).trim().toLowerCase())
                        : Object.keys(data.channelAvailability || {});
                    const channels = allowedChannels.filter(
                        (ch) => data.channelAvailability?.[ch] === false
                    );
                    if (channels.length > 0) {
                        const branches = Array.isArray(data.branchIds) && data.branchIds.length > 0
                            ? data.branchIds.filter((b) => typeof b === "string" && b.trim())
                            : [""];
                        for (const bid of branches) {
                            itemsToRestore.push({ id: doc.id, data, channels, branchId: bid });
                        }
                    }
                }

                for (const chunk of chunkArray(itemsToRestore, 5)) {
                    const results = await Promise.allSettled(
                        chunk.map((item) => handleSyncItemAvailability({
                            _isInternalWorker: true,
                            auth: { uid: "system_cron", token: { email: "system@zayka.internal" } },
                            data: {
                                itemId: item.id,
                                branchId: item.branchId,
                                isAvailable: true,
                                channels: item.channels,
                            },
                        }))
                    );
                    restoredCount += results.filter((r) => r.status === "fulfilled").length;
                }

                if (snapshot.size < 200) break;
                lastDoc = snapshot.docs[snapshot.docs.length - 1];
            }

            logger.info(`[AutoUn86Reset] Successfully restored ${restoredCount} menu items across aggregators`);
        } catch (err) {
            logger.error("[AutoUn86Reset] Failed to execute daily item 86 reset:", err);
        }
    }
);

// ── Persistent Aggregator Retry Queue Processor ──
exports.processAggregatorRetryQueue = onSchedule(
    {
        region: GCP_LOCATION,
        schedule: "every 5 minutes",
        timeZone: "Asia/Qatar",
    },
    async () => {
        const now = new Date();
        const pendingSnap = await db.collection("aggregator_retry_queue")
            .where("status", "==", "pending")
            .where("nextRetryAt", "<=", now)
            .limit(20)
            .get();

        if (pendingSnap.empty) return;
        logger.info(`[RetryQueueProcessor] Processing ${pendingSnap.size} queued aggregator retries`);

        for (const doc of pendingSnap.docs) {
            const task = doc.data();
            const attempts = Number(task.attempts || 1);

            try {
                if (task.action === "sync_item_86") {
                    await handleSyncItemAvailability({
                        _isInternalWorker: true,
                        auth: { uid: "retry_worker", token: { email: "retry@zayka.internal" } },
                        data: {
                            _fromRetryQueue: true,
                            itemId: task.itemId,
                            branchId: task.branchId,
                            isAvailable: task.payload?.isAvailable ?? true,
                            channels: [task.aggregatorId],
                        },
                    });
                } else if (task.action === "sync_menu_item") {
                    await handleSyncMenuItemToAggregators({
                        _isInternalWorker: true,
                        auth: { uid: "retry_worker", token: { email: "retry@zayka.internal" } },
                        data: {
                            _fromRetryQueue: true,
                            itemId: task.itemId,
                            branchId: task.branchId,
                            channelPrices: task.payload?.channelPrices,
                            channelAvailability: task.payload?.channelAvailability,
                            aggregatorIds: [task.aggregatorId],
                        },
                    });
                }

                await doc.ref.update({
                    status: "completed",
                    completedAt: admin.firestore.FieldValue.serverTimestamp(),
                });
                logger.info(`[RetryQueueProcessor] Successfully completed retry for task ${doc.id}`);
            } catch (err) {
                logger.warn(`[RetryQueueProcessor] Retry attempt ${attempts} failed for task ${doc.id}: ${err.message}`);
                if (attempts >= (task.maxAttempts || 5)) {
                    await doc.ref.update({
                        status: "dead_letter",
                        failedAt: admin.firestore.FieldValue.serverTimestamp(),
                        lastError: err.message || String(err),
                    });
                } else {
                    // Exponential backoff: 5m, 15m, 45m, 2h
                    const delayMinutes = Math.pow(3, attempts) * 5;
                    await doc.ref.update({
                        attempts: attempts + 1,
                        nextRetryAt: new Date(Date.now() + delayMinutes * 60000),
                        lastError: err.message || String(err),
                    });
                }
            }
        }
    }
);

exports.aggregatorSyncOrderStatus = onDocumentUpdated(
    {
        document: "Orders/{orderId}",
        region: FIRESTORE_TRIGGER_REGION,
    },
    async (event) => {
        const afterData = event.data?.after?.data() || {};
        if (afterData.isAggregatorOrder !== true) {
            return null;
        }

        const beforeData = event.data?.before?.data() || {};
        const beforeStatus = String(beforeData.status || beforeData.orderStatus || "").toLowerCase().trim();
        const afterStatus = String(afterData.status || afterData.orderStatus || "").toLowerCase().trim();

        if (!afterStatus || beforeStatus === afterStatus) return null;
        if (afterData.externalStatusSync?.lastSyncedStatus === afterStatus) return null;

        const source = String(afterData.source || afterData.aggregatorSource || "").toLowerCase().trim();
        const extId = afterData.externalOrderId;
        if (!extId || !["talabat", "snoonu", "keeta"].includes(source)) {
            return null;
        }

        logger.info(`[SyncOrderStatus] Order ${event.params.orderId} status changed from ${beforeStatus} to ${afterStatus}`);

        let configId = source;
        let resolvedBranchId = "all";
        try {
            let configDoc = await db.collection("aggregators").doc(source).get();
            if (!configDoc.exists) {
                const bySource = await db.collection("aggregators").where("sourceKey", "==", source).limit(1).get();
                if (!bySource.empty) configDoc = bySource.docs[0];
            }
            if (!configDoc.exists) return null;
            configId = configDoc.id;
            let config = { id: configDoc.id, ...configDoc.data() };
            config = await resolveCredentials(config);
            const orderApi = config.orderApiConfig;
            if (!orderApi || !orderApi.enabled) return null;

            let client;
            if (source === "talabat") {
                client = talabatClient;
            } else if (source === "snoonu") {
                client = snoonuClient;
            } else if (source === "keeta") {
                client = keetaClient;
            }

            if (!client) return null;

            const orderBranchIds = normalizeIdList(afterData.branchIds || (afterData.branchId ? [afterData.branchId] : []));
            resolvedBranchId = orderBranchIds[0] || "all";
            const resolvedStoreId = resolveStoreIdForBranch(orderApi, orderBranchIds, [orderApi.storeId]);
            const statusTarget = source === "talabat"
                ? (afterData.externalOrderToken || extId)
                : extId;
            const clientOpts = {
                authMode: orderApi.authMode || "",
                apiProfile: orderApi.apiProfile || "",
                authHeaderMode: orderApi.authHeaderMode || "",
                chainId: orderApi.chainId || "",
                authPath: orderApi.authPath || "",
                ordersPath: orderApi.ordersPath || "",
                statusPath: orderApi.statusPath || "",
                acceptMethod: orderApi.acceptMethod || "",
                circuitKey: configId,
            };

            let actionName = "";
            if (afterStatus === "preparing" && (beforeStatus === "pending" || beforeStatus === "new" || !beforeStatus)) {
                actionName = "accept_order";
                await client.acceptOrder(
                    orderApi.apiKey,
                    orderApi.apiSecret,
                    resolvedStoreId,
                    statusTarget,
                    orderApi.environment,
                    orderApi.baseUrl,
                    clientOpts
                );
            } else if (afterStatus === "prepared" && beforeStatus !== "prepared") {
                actionName = "mark_ready";
                await client.markReady(
                    orderApi.apiKey,
                    orderApi.apiSecret,
                    resolvedStoreId,
                    statusTarget,
                    orderApi.environment,
                    orderApi.baseUrl,
                    clientOpts
                );
            } else if (afterStatus === "cancelled" && beforeStatus !== "cancelled") {
                actionName = "reject_order";
                const reason = afterData.cancellationReason || "Cancelled by store";
                await client.rejectOrder(
                    orderApi.apiKey,
                    orderApi.apiSecret,
                    resolvedStoreId,
                    statusTarget,
                    reason,
                    orderApi.environment,
                    orderApi.baseUrl,
                    clientOpts
                );
            } else {
                return null;
            }

            await event.data.after.ref.update({
                externalStatusSync: {
                    lastSyncedStatus: afterStatus,
                    lastSyncedAt: admin.firestore.FieldValue.serverTimestamp(),
                    lastSyncError: null,
                    storeId: resolvedStoreId,
                },
            }).catch(() => {});

            await db.collection("aggregators").doc(configId).collection("syncLogs").add({
                action: actionName,
                branchId: resolvedBranchId,
                results: {
                    success: true,
                    orderId: event.params.orderId,
                    externalOrderId: extId,
                    storeId: resolvedStoreId,
                    status: afterStatus,
                },
                initiatedBy: "order_status_trigger",
                timestamp: admin.firestore.FieldValue.serverTimestamp(),
            }).catch(() => {});
        } catch (err) {
            logger.error(`[SyncOrderStatus] Failed to sync status for order ${extId}:`, err);
            await event.data.after.ref.update({
                externalStatusSync: {
                    lastAttemptedStatus: afterStatus,
                    lastSyncError: err.message || String(err),
                    lastFailedAt: admin.firestore.FieldValue.serverTimestamp(),
                },
            }).catch(() => {});
            await db.collection("aggregators").doc(configId).collection("syncLogs").add({
                action: "order_status_sync_error",
                branchId: resolvedBranchId,
                results: {
                    success: false,
                    orderId: event.params.orderId,
                    externalOrderId: extId,
                    status: afterStatus,
                    error: err.message || String(err),
                },
                initiatedBy: "order_status_trigger",
                timestamp: admin.firestore.FieldValue.serverTimestamp(),
            }).catch(() => {});
        }
        return null;
    }
);

exports.aggregatorMaskCredentials = onDocumentWritten(
    {
        document: "aggregators/{aggregatorId}",
        region: FIRESTORE_TRIGGER_REGION,
    },
    async (event) => {
        const beforeData = event.data?.before?.data() || null;
        const afterData = event.data?.after?.data() || null;
        if (!afterData || !afterData.orderApiConfig) return null;

        const beforeApi = beforeData?.orderApiConfig || {};
        const orderApi = afterData.orderApiConfig;
        let needsCredUpdate = false;

        const prevApiKey = String(beforeApi.apiKey || "");
        const prevApiSecret = String(beforeApi.apiSecret || "");
        const prevWebhookSecret = String(beforeApi.webhookSecret || "");

        const currentApiKey = String(orderApi.apiKey || "");
        const currentApiSecret = String(orderApi.apiSecret || "");
        const currentWebhookSecret = String(orderApi.webhookSecret || "");

        const isApiKeyMasked = currentApiKey.includes("•");
        const isApiSecretMasked = currentApiSecret.includes("•");
        const isWebhookSecretMasked = currentWebhookSecret.includes("•");

        const clearedApiKey = Boolean(prevApiKey) && currentApiKey === "";
        const clearedApiSecret = Boolean(prevApiSecret) && currentApiSecret === "";
        const clearedWebhookSecret = Boolean(prevWebhookSecret) && currentWebhookSecret === "";

        const setPlainKey = Boolean(currentApiKey && !isApiKeyMasked);
        const setPlainSecret = Boolean(currentApiSecret && !isApiSecretMasked);
        const setPlainWebhook = Boolean(currentWebhookSecret && !isWebhookSecretMasked);

        needsCredUpdate = setPlainKey || setPlainSecret || setPlainWebhook || clearedApiKey || clearedApiSecret || clearedWebhookSecret;

        if (needsCredUpdate) {
            const credRef = db.collection("aggregators").doc(event.params.aggregatorId).collection("private").doc("credentials");
            const credSnap = await credRef.get();
            const existingCreds = credSnap.exists ? credSnap.data() : {};

            const writeCreds = {
                apiKey: clearedApiKey ? "" : (setPlainKey ? currentApiKey : (existingCreds.apiKey || "")),
                apiSecret: clearedApiSecret ? "" : (setPlainSecret ? currentApiSecret : (existingCreds.apiSecret || "")),
                webhookSecret: clearedWebhookSecret ? "" : (setPlainWebhook ? currentWebhookSecret : (existingCreds.webhookSecret || "")),
                updatedAt: admin.firestore.FieldValue.serverTimestamp(),
            };

            await credRef.set(writeCreds);

            // Use dotted field updates so concurrent health/circuit-breaker fields are never clobbered
            const docUpdates = {
                "orderApiConfig.hasApiKey": Boolean(writeCreds.apiKey),
                "orderApiConfig.hasApiSecret": Boolean(writeCreds.apiSecret),
                "orderApiConfig.hasWebhookSecret": Boolean(writeCreds.webhookSecret),
                "orderApiConfig.credentialsSecuredAt": admin.firestore.FieldValue.serverTimestamp(),
            };
            if (setPlainKey) docUpdates["orderApiConfig.apiKey"] = "••••••••";
            if (setPlainSecret) docUpdates["orderApiConfig.apiSecret"] = "••••••••";
            if (setPlainWebhook) docUpdates["orderApiConfig.webhookSecret"] = "••••••••";

            await db.collection("aggregators").doc(event.params.aggregatorId).update(docUpdates);
            logger.info(`[MaskCredentials] Secured and masked credentials for aggregator ${event.params.aggregatorId}`);
        }
        return null;
    }
);

// ── Central Onboarding & Tenant Management (lazy-required to minimize cold starts) ──
// timeoutSeconds: 300  — seeding 12 collections + rules deploy + auth user can take 60-120s
// memory: 512MiB       — in-memory Firebase app instances for tenant connections
// maxInstances: 1      — prevents concurrent provisioning race conditions for same project ID
exports.onboardClient = onCall(
    { region: 'us-central1', maxInstances: 1, timeoutSeconds: 300, memory: '512MiB', invoker: 'public' },
    (request) => require("./onboarding").onboardClient(request)
);
exports.updateClientSubscription = onCall(
    { region: 'us-central1', maxInstances: 5, timeoutSeconds: 120, memory: '256MiB', invoker: 'public' },
    (request) => require("./onboarding").updateClientSubscription(request)
);

exports.uploadServiceAccountKey = onCall(
    { region: 'us-central1', maxInstances: 2, timeoutSeconds: 60, invoker: 'public' },
    (request) => require("./secrets").uploadServiceAccountKey(request)
);

exports.runMigrations = onCall(
    { region: 'us-central1', maxInstances: 1, timeoutSeconds: 540, invoker: 'public' },
    (request) => require("./migrations").runMigrations(request)
);

/**
 * Scheduled job to enforce subscription expiry.
 * Runs daily at midnight. Finds active clients whose expiry has passed and suspends them.
 */
exports.enforceSubscriptionExpiry = onSchedule('every 24 hours', async (event) => {
    const registryDb = admin.firestore();
    const now = admin.firestore.Timestamp.now();

    try {
        const expiredQuery = await registryDb.collection('clients')
            .where('status', '==', 'active')
            .where('subscriptionExpires', '<', now)
            .get();

        if (expiredQuery.empty) {
            logger.info('[SubscriptionExpiry] No expired active clients found.');
            return null;
        }

        logger.info(`[SubscriptionExpiry] Found ${expiredQuery.size} expired clients. Suspending...`);
        const batch = registryDb.batch();

        expiredQuery.forEach(doc => {
            batch.update(doc.ref, {
                status: 'suspended',
                lastUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
                lastUpdatedBy: 'system-scheduler',
            });
        });

        await batch.commit();
        logger.info('[SubscriptionExpiry] Successfully suspended expired clients.');
    } catch (error) {
        logger.error('[SubscriptionExpiry] Failed to enforce expiries:', error);
    }
});

// ============================================================================
// Pricing Integrity Validator (Cross-Platform)
// ============================================================================
exports.validateOrderPricing = onDocumentCreated(
    { document: 'Orders/{orderId}', region: FIRESTORE_TRIGGER_REGION },
    async (event) => {
        const snap = event.data;
        if (!snap) return null;
        const data = snap.data();
        if (!data || !data.items || !Array.isArray(data.items)) return null;

        // Prevent redundant runs
        if (data.pricingIntegrityVerified || data.pricingIntegrityFailed) return null;
        if (data.requiresReview && data.fraudFlag) return null;

        // ── Skip verified staff POS and external aggregator orders ──────────
        // Never skip based solely on orderType (dine_in / takeaway / pickup),
        // because kiosk/web clients can spoof orderType to bypass pricing checks.
        const orderType = (data.Order_type || data.orderType || '').toLowerCase().trim();
        const orderSource = (data.orderSource || data.source || '').toLowerCase().trim();
        const isKioskOrder = orderSource === 'kiosk' ||
            data.kioskUnpaid === true ||
            String(data.paymentTiming || '').toLowerCase().trim() === 'pay_at_cashier';
        const hasStaffAttribution = Boolean(
            data.staffId ||
            data.cashierId ||
            data.createdByStaffId ||
            data.registerSessionId ||
            data.posSessionId ||
            data.orderPlacedByStaff === true
        );
        const isVerifiedPosOrder = orderSource === 'pos' && !isKioskOrder && hasStaffAttribution;

        const isExternalAggregator = orderSource === 'aggregator' ||
            data.isAggregatorOrder === true ||
            ['talabat', 'snoonu', 'keeta', 'rafeeq', 'deliveroo'].includes(orderSource) ||
            ['talabat', 'snoonu', 'keeta', 'rafeeq', 'deliveroo'].includes((data.aggregatorSource || '').toLowerCase()) ||
            data.testData === true;

        if (isVerifiedPosOrder || isExternalAggregator) {
            await snap.ref.update({
                pricingIntegrityVerified: true,
                pricingIntegritySkipped: isExternalAggregator ? 'aggregator_order' : 'pos_order',
                pricingIntegrityFailed: false,
                fraudFlag: false,
                requiresReview: false
            });
            return null;
        }

        const {
            normalizeChannel,
            normalizeCouponDoc,
            evaluateCouponEligibility,
            calculateCouponDiscount,
            evaluateComboAvailability,
            evaluatePromoSaleEligibility,
            computePromoSaleDiscount,
            lookupCouponRef,
            countUserCouponRedemptions,
        } = require('./promotionsBackend');

        const orderId = event.params.orderId;
        const primaryBranch = Array.isArray(data.branchIds) && data.branchIds.length > 0
            ? String(data.branchIds[0])
            : String(data.branchId || '').trim();
        const orderChannel = normalizeChannel(
            isKioskOrder ? 'kiosk' : (orderSource || 'direct_web')
        );
        const now = new Date();

        try {
            let calculatedSubtotal = 0;
            let integrityLog = [];
            let couponValid = true;
            let couponRejectionReason = null;

            // 1. Fetch Authoritative Menu Items & Combos
            const menuCache = {};
            const comboCache = {};
            const itemIds = [...new Set(
                data.items
                    .filter(i => i && i.isCombo !== true && !i.comboId)
                    .map(i => i.itemId || i.id)
                    .filter(Boolean)
            )];
            const comboIds = [...new Set(
                data.items
                    .filter(i => i && (i.isCombo === true || Boolean(i.comboId)))
                    .map(i => i.comboId || i.itemId || i.id)
                    .filter(Boolean)
            )];

            if (itemIds.length > 0) {
                const chunks = [];
                for (let i = 0; i < itemIds.length; i += 10) chunks.push(itemIds.slice(i, i + 10));
                for (const chunk of chunks) {
                    const snaps = await Promise.all(chunk.map(id => db.collection('menu_items').doc(String(id)).get()));
                    snaps.forEach(s => {
                        if (s.exists) menuCache[s.id] = s.data();
                    });
                }
            }

            if (comboIds.length > 0) {
                const chunks = [];
                for (let i = 0; i < comboIds.length; i += 10) chunks.push(comboIds.slice(i, i + 10));
                for (const chunk of chunks) {
                    const snaps = await Promise.all(chunk.map(id => db.collection('combos').doc(String(id)).get()));
                    snaps.forEach(s => {
                        if (s.exists) comboCache[s.id] = s.data();
                    });
                }
            }

            // 2. Base Pricing, Combos, Variants & Add-ons
            for (const item of data.items) {
                if (!item || typeof item !== 'object') continue;
                const qty = Math.max(1, parseInt(item.quantity ?? item.qty, 10) || 1);
                const isCombo = item.isCombo === true || Boolean(item.comboId);

                if (isCombo) {
                    const comboId = String(item.comboId || item.itemId || item.id || '').trim();
                    const comboData = comboCache[comboId];
                    if (!comboData) {
                        const fallbackPrice = parseFloat(item.price) || 0;
                        calculatedSubtotal += fallbackPrice * qty;
                        integrityLog.push(`Combo not found in authoritative source: ${comboId} (used order price: ${fallbackPrice})`);
                        continue;
                    }
                    const availability = evaluateComboAvailability(comboData, {
                        now,
                        branchId: primaryBranch,
                        quantity: qty,
                    });
                    if (!availability.available) {
                        integrityLog.push(`Combo unavailable (${comboId}): ${availability.reason}`);
                    }
                    const authComboPrice = parseFloat(comboData.comboPrice) || 0;
                    calculatedSubtotal += authComboPrice * qty;
                    continue;
                }

                const itemId = item.itemId || item.id;
                const menuData = menuCache[itemId];

                let itemTruePrice = 0;
                if (!menuData) {
                    // Soft issue: item not found in DB cache. Use reported price so calculation doesn't break.
                    itemTruePrice = parseFloat(item.price) || 0;
                    integrityLog.push(`Menu item not found in authoritative source: ${itemId} (used order price: ${itemTruePrice})`);
                } else {
                    itemTruePrice = parseFloat(menuData.discountedPrice !== undefined && menuData.discountedPrice !== null ? menuData.discountedPrice : menuData.price) || 0;
                }

                // Variants mapping
                if (item.variants && typeof item.variants === 'object' && menuData) {
                    const authoritativeVariants = menuData.variants || {};
                    for (const [vGroup, vSelected] of Object.entries(item.variants)) {
                        let variantFound = false;
                        const vGroupClean = (vGroup || '').toLowerCase().trim();
                        const vSelectedClean = (vSelected || '').toLowerCase().trim();

                        for (const [authKey, authVal] of Object.entries(authoritativeVariants)) {
                            if (authKey.toLowerCase().trim() === vGroupClean || (authVal && typeof authVal === 'object' && (authVal.group || '').toLowerCase().trim() === vGroupClean)) {
                                if (authVal && typeof authVal === 'object' && (authVal.name || '').toLowerCase().trim() === vSelectedClean) {
                                    itemTruePrice += parseFloat(authVal.variantprice) || 0;
                                    variantFound = true;
                                    break;
                                }
                            }
                            if (!variantFound && authVal && typeof authVal === 'object' && (authVal.name || '').toLowerCase().trim() === vSelectedClean) {
                                itemTruePrice += parseFloat(authVal.variantprice) || 0;
                                variantFound = true;
                                break;
                            }
                        }
                        if (!variantFound) {
                            integrityLog.push(`Variant not found or mismatched: ${vGroup} -> ${vSelected}`);
                        }
                    }
                }

                // Addons/Modifiers mapping (respect count/quantity)
                let modTotal = 0;
                if (item.addons && Array.isArray(item.addons)) {
                    const allowedAddons = menuData && Array.isArray(menuData.addons) ? menuData.addons : [];
                    for (const reqAddon of item.addons) {
                        const isObj = reqAddon && typeof reqAddon === 'object';
                        const reqName = (isObj ? (reqAddon.name || '') : reqAddon).toString().toLowerCase().trim();
                        const addonCount = isObj
                            ? Math.max(1, parseInt(reqAddon.count ?? reqAddon.quantity, 10) || 1)
                            : 1;
                        const match = allowedAddons.find(a => (a.name || '').toLowerCase().trim() === reqName);
                        if (match) {
                            modTotal += (parseFloat(match.price) || 0) * addonCount;
                        } else {
                            const reqPrice = isObj ? (parseFloat(reqAddon.price) || 0) : 0;
                            modTotal += reqPrice * addonCount;
                            integrityLog.push(`Add-on not found in menu definition: ${reqName}`);
                        }
                    }
                }

                calculatedSubtotal += (itemTruePrice * qty) + (modTotal * qty);
            }

            // 3. Discount/Coupon Engine (canonical 'coupons' collection + eligibility checks)
            let couponDiscount = 0;
            const couponLookupKey = String(data.couponId || data.couponCode || '').trim();
            if (couponLookupKey) {
                const couponSnap = await lookupCouponRef(db, couponLookupKey);
                if (couponSnap) {
                    const normalizedCoupon = normalizeCouponDoc(couponSnap.data() || {}, couponSnap.id);
                    let userUsageCount = 0;
                    const userId = String(data.userId || data.customerId || '').trim();
                    if (userId && normalizedCoupon.maxUsesPerUser > 0) {
                        userUsageCount = await countUserCouponRedemptions(db, couponSnap.id, userId);
                    }
                    const eligibility = evaluateCouponEligibility(normalizedCoupon, {
                        now,
                        branchId: primaryBranch,
                        channel: orderChannel,
                        subtotal: calculatedSubtotal,
                        userUsageCount,
                    });
                    if (eligibility.eligible) {
                        couponDiscount = calculateCouponDiscount(normalizedCoupon, calculatedSubtotal);
                    } else {
                        couponValid = false;
                        couponRejectionReason = eligibility.reason;
                        integrityLog.push(`Coupon rejected (${eligibility.reason}): ${eligibility.message}`);
                    }
                } else {
                    couponValid = false;
                    couponRejectionReason = 'not_found';
                    integrityLog.push(`Coupon not found: ${couponLookupKey}`);
                }
            }

            // 3b. Promotional Sale Validation (bounded server-side check)
            let promoDiscount = 0;
            const claimedPromoDiscount = Math.max(0, parseFloat(data.promoDiscount) || 0);
            const promoId = String(data.promoId || '').trim();
            if (promoId) {
                const promoSnap = await db.collection('promoSales').doc(promoId).get();
                if (promoSnap.exists) {
                    const promoData = promoSnap.data() || {};
                    const promoCheck = evaluatePromoSaleEligibility(promoData, {
                        now,
                        branchId: primaryBranch,
                        channel: orderChannel,
                        subtotal: calculatedSubtotal,
                    });
                    if (promoCheck.eligible) {
                        const maxAllowedPromo = computePromoSaleDiscount(promoData, calculatedSubtotal);
                        if (claimedPromoDiscount > 0) {
                            promoDiscount = Math.min(claimedPromoDiscount, maxAllowedPromo);
                            if (claimedPromoDiscount > maxAllowedPromo + 0.01) {
                                integrityLog.push(`Promo discount capped: claimed ${claimedPromoDiscount.toFixed(2)}, max allowed ${maxAllowedPromo.toFixed(2)}`);
                            }
                        } else {
                            promoDiscount = maxAllowedPromo;
                        }
                    } else {
                        integrityLog.push(`Promo sale rejected (${promoCheck.reason}): ${promoCheck.message}`);
                    }
                } else {
                    integrityLog.push(`Promo sale not found: ${promoId}`);
                }
            } else if (claimedPromoDiscount > 0) {
                integrityLog.push(`Unverified promoDiscount (${claimedPromoDiscount.toFixed(2)}) claimed without promoId`);
            }

            // 4. Delivery Engine (Haversine Distance matching cartScreen.dart)
            let deliveryFee = 0;
            if (orderType === 'delivery') {
                if (primaryBranch) {
                    const branchSnap = await db.collection('Branch').doc(primaryBranch).get();
                    if (branchSnap.exists) {
                        const branchData = branchSnap.data();

                        const freeDeliveryRange = parseFloat(branchData.freeDeliveryRange) || 0;
                        const noDeliveryRange = parseFloat(branchData.noDeliveryRange) || 0;
                        const branchDeliveryFee = parseFloat(branchData.deliveryFee) || 0;

                        const userGeo = data.deliveryAddress && data.deliveryAddress.geolocation;
                        const branchGeo = branchData.address && branchData.address.geolocation;

                        if (userGeo && branchGeo && userGeo.latitude && userGeo.longitude && branchGeo.latitude && branchGeo.longitude) {
                            const R = 6371;
                            const dLat = (branchGeo.latitude - userGeo.latitude) * Math.PI / 180;
                            const dLon = (branchGeo.longitude - userGeo.longitude) * Math.PI / 180;
                            const a = Math.sin(dLat / 2) * Math.sin(dLat / 2) +
                                      Math.cos(userGeo.latitude * Math.PI / 180) * Math.cos(branchGeo.latitude * Math.PI / 180) *
                                      Math.sin(dLon / 2) * Math.sin(dLon / 2);
                            const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
                            const distance = R * c;

                            if (distance <= freeDeliveryRange) {
                                deliveryFee = 0;
                            } else {
                                deliveryFee = branchDeliveryFee;
                            }

                            if (noDeliveryRange > 0 && distance > noDeliveryRange) {
                                integrityLog.push(`Order placed outside maximum delivery range (${distance.toFixed(1)}km > ${noDeliveryRange}km)`);
                            }
                        } else {
                            deliveryFee = branchDeliveryFee;
                        }
                    } else {
                        integrityLog.push(`Branch not found: ${primaryBranch}`);
                    }
                }
            }

            // Include exclusive tax in authoritative total (avoid double-counting tax-inclusive prices)
            const isTaxInclusive = data.isTaxInclusive !== false;
            const exclusiveTax = isTaxInclusive
                ? Math.max(0, parseFloat(data.exclusiveTaxAmount) || 0)
                : Math.max(0, parseFloat(data.exclusiveTaxAmount ?? data.taxAmount) || 0);

            const reportedTotal = parseFloat(data.totalAmount || 0);
            const authoritativeTotal = Math.max(
                0,
                calculatedSubtotal + exclusiveTax + deliveryFee - couponDiscount - promoDiscount
            );

            // 5. Final Evaluation — Hard block ONLY on genuine total mismatch (> QAR 2.00 tolerance)
            const isMismatch = Math.abs(authoritativeTotal - reportedTotal) > 2.0;

            const resultFields = {
                pricingIntegrityCouponValid: couponValid,
                pricingIntegrityAuthoritativeTotal: Math.round(authoritativeTotal * 100) / 100,
                ...(couponRejectionReason ? { pricingIntegrityCouponRejection: couponRejectionReason } : {}),
                ...(promoDiscount > 0 ? { pricingIntegrityPromoDiscount: Math.round(promoDiscount * 100) / 100 } : {}),
            };

            if (isMismatch) {
                integrityLog.push(`Total mismatch: Expected ${authoritativeTotal.toFixed(2)}, Reported ${reportedTotal.toFixed(2)}`);
                await snap.ref.update({
                    ...resultFields,
                    pricingIntegrityFailed: true,
                    requiresReview: true,
                    fraudFlag: true,
                    pricingIntegrityLog: integrityLog.join(' | ')
                });
                console.error(`Pricing Integrity Failed for Order ${orderId}: ${integrityLog.join(' | ')}`);
            } else if (integrityLog.length > 0) {
                // Soft warnings only — do NOT hard block KDS
                await snap.ref.update({
                    ...resultFields,
                    pricingIntegrityVerified: true,
                    pricingIntegrityWarning: true,
                    pricingIntegrityLog: integrityLog.join(' | ')
                });
            } else {
                await snap.ref.update({
                    ...resultFields,
                    pricingIntegrityVerified: true
                });
            }
            
            return null;
        } catch (error) {
            console.error(`Pricing Integrity Error for Order ${orderId}:`, error);
            // System error during execution: soft flag, do NOT block KDS with fraud/failed flags
            await snap.ref.update({
                pricingIntegrityVerified: true,
                pricingIntegritySystemError: true,
                pricingIntegrityLog: `System error during validation: ${error.message}`
            });
            return null;
        }
    }
);


// ==========================================
// POS / KDS Backend Functions (H-2 & H-3)
// ==========================================

exports.autoAcceptPendingPosOrders = onSchedule('every 2 minutes', async (event) => {
    const now = admin.firestore.Timestamp.now();
    try {
        const pendingOrders = await db.collection('Orders')
            .where('status', '==', 'pending')
            .where('kitchenDecisionStatus', '==', 'pending')
            .where('autoAcceptDeadline', '<=', now)
            .limit(50)
            .get();

        if (pendingOrders.empty) return null;

        const batch = db.batch();
        let count = 0;
        pendingOrders.forEach(doc => {
            const data = doc.data();
            if (data.kitchenDecisionStatus === 'rejected') return;
            const source = String(data.source || '').trim().toLowerCase();
            const orderSource = String(data.orderSource || '').trim().toLowerCase();
            const paymentTiming = String(data.paymentTiming || '').trim().toLowerCase();
            const isAggregator = data.isAggregatorOrder === true ||
                data.isAggregator === true ||
                Boolean(data.aggregatorName);
            // Kiosk orders MUST stay in `pending` until the cashier takes payment
            // and explicitly releases them to `preparing`. Aggregator orders are
            // excluded unless explicitly opted in.
            if (
                source === 'kiosk' ||
                orderSource === 'kiosk' ||
                data.kioskUnpaid === true ||
                data.autoAcceptEnabled === false ||
                paymentTiming === 'pay_at_cashier' ||
                (isAggregator && data.autoAcceptEnabled !== true)
            ) {
                return;
            }
            batch.update(doc.ref, {
                status: 'preparing',
                orderStatus: 'preparing',
                kitchenDecisionStatus: 'accepted',
                isAutoAccepted: true,
                acceptedAt: now,
                acceptedBy: 'pos_auto_accept',
                'timestamps.preparing': now,
                updatedAt: now
            });
            count++;
            logger.log(`[${doc.id}] ⏱️ Auto-accepting pending order via scheduled fallback job.`);
        });

        if (count > 0) {
            await batch.commit();
            logger.log(`✅ Auto-accepted ${count} stale pending POS orders.`);
        }
    } catch (error) {
        logger.error('Error in autoAcceptPendingPosOrders:', error);
    }
    return null;
});

// Legacy FNV-32 verifyForceClearPin moved to ./posForceClearPin (scrypt + private Branch subdoc).

// --- DASHBOARD STATS INCREMENTAL AGGREGATION & BACKFILL ---
const {
    onOrderWritten,
    backfillDashboardStats,
    getDashboardStats,
} = require("./analytics/dashboardLedger");
const { registerStaffClaimsFunctions, staffBranchIds } = require("./staffClaims");

exports.onOrderWritten = onOrderWritten;
exports.snapshotOrderCosts = require("./orders/costSnapshot").snapshotOrderCosts;
exports.onIngredientUpdated = require("./inventory/ingredientTriggers").onIngredientUpdated;
exports.onMenuItemNameUpdated = require("./inventory/menuItemTriggers").onMenuItemNameUpdated;
exports.backfillDashboardStats = backfillDashboardStats;
exports.getDashboardStats = getDashboardStats;

// --- MYFATOORAH PAYMENT FUNCTIONS ---
require("./paymentFunctions").registerPaymentFunctions(exports, {
    onCall,
    onRequest,
    HttpsError,
    logger,
    GCP_LOCATION,
    db,
    FieldValue,
    loadCallableStaffData,
    normalizeStaffRole,
});

// --- COMPANY DELIVERY WALLET FUNCTIONS ---
require("./companyWalletFunctions").registerCompanyWalletFunctions(exports, {
    onCall,
    onSchedule,
    HttpsError,
    logger,
    GCP_LOCATION,
    GCP_PROJECT_ID,
    db,
    FieldValue,
    loadCallableStaffData,
    normalizeStaffRole,
    requireServerFunctionFeature,
});

// --- STAFF ROLE NORMALIZATION TRIGGER ---
exports.normalizeStaffRoleOnWrite = onDocumentWritten(
    {
        document: 'staff/{staffId}',
        region: FIRESTORE_TRIGGER_REGION,
    },
    async (event) => {
        const before = event.data?.before?.exists ? event.data.before.data() : null;
        const after = event.data?.after?.data();
        if (!after) return; // Deleted doc

        const rawRole = (after.role || after.roleNormalized || after.staffType || '').toString().trim();
        if (!rawRole) return;

        const ROLE_MAP = {
            'super_admin': 'super_admin', 'super admin': 'super_admin',
            'superadmin': 'super_admin', 'developer': 'super_admin',
            'dev_admin': 'super_admin', 'devadmin': 'super_admin',
            'owner': 'super_admin',
            'admin': 'admin', 'master': 'super_admin',
            'branch_admin': 'branch_admin', 'branch admin': 'branch_admin',
            'branchadmin': 'branch_admin',
            'branch_manager': 'branch_manager', 'branch manager': 'branch_manager',
            'branchmanager': 'branch_manager', 'manager': 'branch_manager',
            'cashier': 'cashier', 'pos_user': 'cashier', 'pos_operator': 'cashier',
            'pos_cashier': 'cashier', 'pos_staff': 'cashier', 'cashier_staff': 'cashier',
            'counter': 'cashier', 'counter_staff': 'cashier', 'pos': 'cashier',
            'waiter': 'waiter',
            'chef': 'chef', 'kitchen': 'chef', 'kitchen_staff': 'chef',
            'kitchenstaff': 'chef', 'cook': 'chef', 'kds': 'chef', 'kds_staff': 'chef',
            'kds_user': 'chef', 'head_chef': 'chef', 'sous_chef': 'chef', 'line_cook': 'chef',
            'driver': 'driver', 'staff': 'staff',
        };

        const normalized = ROLE_MAP[rawRole.toLowerCase().replace(/[\s-]+/g, '_')] ||
                           ROLE_MAP[rawRole.toLowerCase()] ||
                           normalizeStaffRole(rawRole) || 'staff';

        const branchIds = staffBranchIds(after);
        const uid = after.uid || after.authUid || after.userId;

        // Early exit when uid, role, and branchIds did not change (ignores rider GPS coordinates, heartbeats, fcmToken, etc.)
        if (before) {
            const beforeRawRole = (before.role || before.roleNormalized || before.staffType || '').toString().trim();
            const beforeUid = before.uid || before.authUid;
        const beforeBranchIds = staffBranchIds(before);
            const branchesUnchanged =
                JSON.stringify([...beforeBranchIds].map(String).sort()) ===
                JSON.stringify([...branchIds].map(String).sort());
            if (
                beforeRawRole === rawRole &&
                beforeUid === uid &&
                branchesUnchanged &&
                after.roleNormalized === normalized
            ) {
                return;
            }
        }

        if (after.roleNormalized !== normalized) {
            await event.data.after.ref.update({ roleNormalized: normalized });
        }

        if (uid) {
            try {
                const userRecord = await admin.auth().getUser(uid);
                const currentClaims = userRecord.customClaims || {};
                const claimsBranchIds = Array.isArray(currentClaims.branchIds) ? currentClaims.branchIds : [];
                const branchesClaimChanged =
                    JSON.stringify([...claimsBranchIds].map(String).sort()) !==
                    JSON.stringify([...branchIds].map(String).sort());
                const staffDocIdChanged = currentClaims.staffDocId !== event.params.staffId;
                const staffCollectionChanged = currentClaims.staffCollection !== 'staff';
                if (currentClaims.role !== normalized || currentClaims.roleNormalized !== normalized || branchesClaimChanged || staffDocIdChanged || staffCollectionChanged) {
                    await admin.auth().setCustomUserClaims(uid, {
                        ...currentClaims,
                        role: normalized,
                        roleNormalized: normalized,
                        branchIds: branchIds,
                        staffDocId: event.params.staffId,
                        staffCollection: 'staff',
                    });
                    logger.log(`Set custom claims for uid ${uid}: role=${normalized}`);
                }
            } catch (err) {
                logger.warn(`Could not set custom claims for uid ${uid}:`, err.message);
            }
        }
    }
);

// --- POS STAFF PIN AUTHENTICATION FUNCTIONS ---
require("./posPinAuth").registerPosPinAuthFunctions(exports, {
    onCall,
    HttpsError,
    logger,
    GCP_LOCATION,
    db,
    admin,
    FieldValue,
});


// --- POS FORCE-CLEAR PIN FUNCTIONS (POS-01) ---
require("./posForceClearPin").registerForceClearPinFunctions(exports, {
    onCall,
    HttpsError,
    logger,
    GCP_LOCATION,
    db,
    FieldValue,
    loadCallableStaffData,
    requireServerFunctionFeature,
});

// --- STAFF CLAIMS SYNC FUNCTION ---
registerStaffClaimsFunctions(exports, {
    onCall,
    HttpsError,
    GCP_LOCATION,
    admin,
    loadCallableStaffData,
});

// --- KIOSK MANAGER PIN AUTH FUNCTIONS ---
require("./kioskManagerAuth").registerKioskManagerAuthFunctions(exports, {
    onCall,
    HttpsError,
    GCP_LOCATION,
    db,
    FieldValue,
    loadCallableStaffData,
});

// --- POS INVENTORY OUTBOX FUNCTIONS (POS-02 / INV-02 / INV-03 / INV-04) ---
require("./posInventoryOutbox").registerPosInventoryOutboxFunctions(exports, {
    onDocumentWritten,
    onSchedule,
    onCall,
    HttpsError,
    logger,
    GCP_LOCATION,
    FIRESTORE_TRIGGER_REGION,
    db,
    FieldValue,
    loadRawAppFeaturesDoc,
    loadCallableStaffData,
    normalizeStaffRole,
    normalizeIdList,
});

// --- SERVER-SIDE DASHBOARD SUMMARY ROLLUPS (CQRS READ MODELS) ---
require("./analytics/dashboardSummary").registerDashboardSummaryFunctions(exports, {
    onDocumentWritten,
    onSchedule,
    onCall,
    HttpsError,
    logger,
    GCP_LOCATION,
    FIRESTORE_TRIGGER_REGION,
    db,
    FieldValue,
    loadCallableStaffData,
    normalizeStaffRole,
    normalizeIdList,
});
// --- PROMOTIONS BACKEND FUNCTIONS (COUPONS / COMBOS / PROMO SALES / AUDIT / EXPIRY) ---
require("./promotionsBackend").registerPromotionsBackendFunctions(exports, {
    onCall,
    onDocumentCreated,
    onDocumentUpdated,
    onDocumentWritten,
    onSchedule,
    HttpsError,
    logger,
    GCP_LOCATION,
    FIRESTORE_TRIGGER_REGION,
    db,
    FieldValue,
    loadCallableStaffData,
});
}

module.exports = { registerTailExports };
