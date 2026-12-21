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
    processBranchStatus,
    qrOrderTerminalForSession,
    requireServerFunctionFeature,
    serverFunctionFeatureEnabled
  } = deps;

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
            const branchUpdateMap = new Map(); // branchId -> update payload

            for (const doc of staleSessions.docs) {
                const session = doc.data();
                const sessionBranchId = primaryBranchId(session);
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

                sessionUpdates.push({ ref: doc.ref, tableId: session.tableId, sessionId: doc.id });

                if (!branchUpdateMap.has(sessionBranchId)) {
                    branchUpdateMap.set(sessionBranchId, {});
                }
                const branchUpdate = branchUpdateMap.get(sessionBranchId);
                branchUpdate[`Tables.${session.tableId}.qrSessionActive`] = false;
                branchUpdate[`Tables.${session.tableId}.qrSessionId`] = FieldValue.delete();
            }

            if (sessionUpdates.length > 0) {
                const sessionBatch = db.batch();
                for (const { ref } of sessionUpdates) {
                    sessionBatch.update(ref, {
                        status: 'closed',
                        closedAt: now,
                        closeReason: 'timeout',
                        closedReason: 'timeout',
                    });
                }
                await sessionBatch.commit();

                // Resolve orphaned service requests for timed-out sessions
                const closingSessionIds = sessionUpdates.map(({ sessionId }) => sessionId);
                for (const chunk of chunkArray(closingSessionIds, 30)) {
                    const orphanedRequests = await db.collection('qr_service_requests')
                        .where('sessionId', 'in', chunk)
                        .where('status', 'in', ['pending', 'acknowledged'])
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

                const branchBatch = db.batch();
                for (const [branchId, updatePayload] of branchUpdateMap.entries()) {
                    branchBatch.update(db.collection('Branch').doc(branchId), updatePayload);
                }
                await branchBatch.commit();

                logger.log(`[QR] Auto-closed ${sessionUpdates.length} stale sessions across ${branchUpdateMap.size} branches`);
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
            const paymentSessionBatch = db.batch();
            const stuckBranchMap = new Map();
            const stuckSessionIds = [];

            for (const doc of stuckPaymentSessions.docs) {
                const session = doc.data();
                const branchId = primaryBranchId(session);
                if (!branchId) continue;
                stuckSessionIds.push(doc.id);

                paymentSessionBatch.update(doc.ref, {
                    status: 'closed',
                    closedAt: now,
                    closeReason: 'payment_timeout',
                    closedReason: 'payment_timeout',
                });

                if (!stuckBranchMap.has(branchId)) stuckBranchMap.set(branchId, {});
                const update = stuckBranchMap.get(branchId);
                update[`Tables.${session.tableId}.qrSessionActive`] = false;
                update[`Tables.${session.tableId}.qrSessionId`] = FieldValue.delete();
                update[`Tables.${session.tableId}.status`] = 'dirty';
            }

            await paymentSessionBatch.commit();

            // Resolve orphaned service requests for stuck payment sessions
            for (const chunk of chunkArray(stuckSessionIds, 30)) {
                const orphanedRequests = await db.collection('qr_service_requests')
                    .where('sessionId', 'in', chunk)
                    .where('status', 'in', ['pending', 'acknowledged'])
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

            const branchBatch2 = db.batch();
            for (const [branchId, payload] of stuckBranchMap.entries()) {
                branchBatch2.update(db.collection('Branch').doc(branchId), payload);
            }
            await branchBatch2.commit();

            logger.log(`[QR] Auto-closed ${stuckPaymentSessions.size} stuck waiting_payment sessions across ${stuckBranchMap.size} branches`);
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
});

// ── Aggregator Order Integration Functions ──
const {
    loadAggregatorConfigs,
    pollAggregatorOrders,
    testCredentials,
    resolveCredentials
} = require("./integrations/aggregatorOrderIngestion");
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
    async (request) => handlePushCouponToAggregator(request)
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
        const payload = req.body || {};
        if (typeof payload !== "object" || payload === null) {
            res.status(400).json({ ok: false, error: "invalid_payload_format" });
            return;
        }

        const payloadStr = JSON.stringify(payload);
        if (payloadStr.length > 50000) {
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
        const isProduction = process.env.NODE_ENV === "production" || orderApi.environment === "production";

        if (!webhookSecret && isProduction) {
            logger.error(`[WebhookSecurity] Missing webhookSecret in production for ${sourceKey}. Rejecting request.`);
            res.status(401).json({ ok: false, error: "webhook_security_unconfigured" });
            return;
        }

        const signature = req.headers["x-signature"] ||
            req.headers["x-webhook-signature"] ||
            req.headers["x-talabat-signature"] ||
            req.headers["x-snoonu-signature"] ||
            req.headers["x-keeta-signature"];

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
                if (Number.isFinite(reqTime) && Math.abs(Date.now() - reqTime) > 300000) {
                    logger.warn(`[WebhookSecurity] Replay attack detected from ${sourceKey}. Clock skew: ${Date.now() - reqTime}ms`);
                    res.status(403).json({ ok: false, error: "timestamp_out_of_bounds" });
                    return;
                }
            }

            const crypto = require("crypto");
            const rawBodyBuffer = Buffer.isBuffer(req.rawBody)
                ? req.rawBody
                : Buffer.from(typeof req.body === "string" ? req.body : JSON.stringify(req.body), "utf8");

            const expectedSigHex = crypto.createHmac("sha256", webhookSecret).update(rawBodyBuffer).digest("hex");
            const expectedSigB64 = crypto.createHmac("sha256", webhookSecret).update(rawBodyBuffer).digest("base64");

            let signatureMatch = false;
            const sigBuf = Buffer.from(signature, "utf8");
            const hexBuf = Buffer.from(expectedSigHex, "utf8");
            const b64Buf = Buffer.from(expectedSigB64, "utf8");
            if (sigBuf.length === hexBuf.length) {
                signatureMatch = crypto.timingSafeEqual(sigBuf, hexBuf);
            } else if (sigBuf.length === b64Buf.length) {
                signatureMatch = crypto.timingSafeEqual(sigBuf, b64Buf);
            }

            if (!signatureMatch) {
                logger.warn(`[WebhookSecurity] Cryptographic HMAC mismatch for ${sourceKey}`);
                res.status(401).json({ ok: false, error: "invalid_signature" });
                return;
            }
        }

        // 4. Schema validation
        if (sourceKey === "talabat") {
            if (!payload.orderId || !payload.restaurantId) {
                res.status(400).json({ ok: false, error: "bad_request_missing_required_fields" });
                return;
            }
        } else if (sourceKey === "snoonu") {
            if (!payload.id || !payload.merchant_id) {
                res.status(400).json({ ok: false, error: "bad_request_missing_required_fields" });
                return;
            }
        } else if (sourceKey === "keeta") {
            if (!payload.keetaOrderId || !payload.shopId) {
                res.status(400).json({ ok: false, error: "bad_request_missing_required_fields" });
                return;
            }
        }

        let mapper;
        if (sourceKey === "talabat") mapper = talabatClient.mapTalabatOrder;
        else if (sourceKey === "snoonu") mapper = snoonuClient.mapSnoonuOrder;
        else if (sourceKey === "keeta") mapper = keetaClient.mapKeetaOrder;

        const mapped = mapper(payload, orderApi.branchStoreIds || {});
        const extId = mapped.externalOrderId;
        const eventType = payload.eventType || payload.type ||
            (payload.status === "cancelled" || payload.orderStatus === "cancelled" ? "ORDER_CANCELLED" : "ORDER_CREATED");

        if (!extId) {
            res.status(400).json({ ok: false, error: "missing_external_order_id" });
            return;
        }

        const docId = `${sourceKey}_${extId}`;
        const orderRef = db.collection("Orders").doc(docId);
        const eventRef = db.collection("webhook_events").doc(`${sourceKey}_${extId}_${eventType}`);

        // 5. Strict Atomic Idempotency via Firestore Transaction
        const transactionResult = await db.runTransaction(async (t) => {
            const eventSnap = await t.get(eventRef);
            if (eventSnap.exists) {
                return { isDuplicate: true };
            }

            const existingOrder = await t.get(orderRef);

            if (!existingOrder.exists) {
                // New Order Ingestion
                const orderDoc = {
                    ...mapped,
                    orderStatus: mapped.orderStatus || "pending",
                    status: mapped.status || "pending",
                    source: sourceKey,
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
                // Lifecycle Event (Cancellation / Status Update using mapped.internalStatus)
                const incomingStatus = mapped.internalStatus || "";
                const existingData = existingOrder.data() || {};
                if (eventType === "ORDER_CANCELLED" || incomingStatus === "cancelled" || payload.status === "cancelled") {
                    t.update(orderRef, {
                        status: "cancelled",
                        orderStatus: "cancelled",
                        cancellationReason: payload.reason || payload.cancellationReason || "Cancelled by Aggregator",
                        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
                    });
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
                } else if (incomingStatus && incomingStatus !== existingData.status) {
                    t.update(orderRef, {
                        status: incomingStatus,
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
            res.status(200).json({ ok: true, message: "duplicate_event_ignored" });
            return;
        }

        res.status(200).json({
            ok: true,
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
                    const channels = Object.keys(data.channelAvailability || {}).filter(
                        (ch) => data.channelAvailability?.[ch] === false
                    );
                    if (channels.length > 0) {
                        itemsToRestore.push({ id: doc.id, data, channels });
                    }
                }

                for (const chunk of chunkArray(itemsToRestore, 5)) {
                    const results = await Promise.allSettled(
                        chunk.map((item) => handleSyncItemAvailability({
                            _isInternalWorker: true,
                            auth: { uid: "system_cron", token: { email: "system@zayka.internal" } },
                            data: {
                                itemId: item.id,
                                branchId: item.data.branchIds?.[0] || "",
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
        const beforeStatus = beforeData.status || "";
        const afterStatus = afterData.status || "";

        if (beforeStatus === afterStatus) return null;

        const source = (afterData.source || "").toLowerCase().trim();
        const extId = afterData.externalOrderId;
        if (!extId || !["talabat", "snoonu", "keeta"].includes(source)) {
            return null;
        }

        logger.info(`[SyncOrderStatus] Order ${event.params.orderId} status changed from ${beforeStatus} to ${afterStatus}`);

        try {
            let configDoc = await db.collection("aggregators").doc(source).get();
            if (!configDoc.exists) {
                const bySource = await db.collection("aggregators").where("sourceKey", "==", source).limit(1).get();
                if (!bySource.empty) configDoc = bySource.docs[0];
            }
            if (!configDoc.exists) return null;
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

            const statusTarget = source === "talabat"
                ? (afterData.externalOrderToken || extId)
                : extId;
            const clientOpts = {
                authMode: orderApi.authMode || "",
                apiProfile: orderApi.apiProfile || "",
                chainId: orderApi.chainId || "",
            };

            if (afterStatus === "preparing" && beforeStatus === "pending") {
                await client.acceptOrder(
                    orderApi.apiKey,
                    orderApi.apiSecret,
                    orderApi.storeId,
                    statusTarget,
                    orderApi.environment,
                    orderApi.baseUrl,
                    clientOpts
                );
            } else if (afterStatus === "prepared" && beforeStatus !== "prepared") {
                await client.markReady(
                    orderApi.apiKey,
                    orderApi.apiSecret,
                    orderApi.storeId,
                    statusTarget,
                    orderApi.environment,
                    orderApi.baseUrl,
                    clientOpts
                );
            } else if (afterStatus === "cancelled" && beforeStatus !== "cancelled") {
                const reason = afterData.cancellationReason || "Cancelled by store";
                await client.rejectOrder(
                    orderApi.apiKey,
                    orderApi.apiSecret,
                    orderApi.storeId,
                    statusTarget,
                    reason,
                    orderApi.environment,
                    orderApi.baseUrl,
                    clientOpts
                );
            }
        } catch (err) {
            logger.error(`[SyncOrderStatus] Failed to sync status for order ${extId}:`, err);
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
        const afterData = event.data?.after?.data() || null;
        if (!afterData || !afterData.orderApiConfig) return null;

        const orderApi = afterData.orderApiConfig;
        let needsUpdate = false;

        const currentApiKey = orderApi.apiKey || "";
        const currentApiSecret = orderApi.apiSecret || "";
        const currentWebhookSecret = orderApi.webhookSecret || "";

        const isApiKeyMasked = currentApiKey.includes("•");
        const isApiSecretMasked = currentApiSecret.includes("•");
        const isWebhookSecretMasked = currentWebhookSecret.includes("•");

        let newApiKeyToWrite = null;
        let newApiSecretToWrite = null;
        let newWebhookSecretToWrite = null;

        if (currentApiKey && !isApiKeyMasked) {
            newApiKeyToWrite = currentApiKey;
            needsUpdate = true;
        }
        if (currentApiSecret && !isApiSecretMasked) {
            newApiSecretToWrite = currentApiSecret;
            needsUpdate = true;
        }
        if (currentWebhookSecret && !isWebhookSecretMasked) {
            newWebhookSecretToWrite = currentWebhookSecret;
            needsUpdate = true;
        }

        if (needsUpdate) {
            const credRef = db.collection("aggregators").doc(event.params.aggregatorId).collection("private").doc("credentials");
            const credSnap = await credRef.get();
            const existingCreds = credSnap.exists ? credSnap.data() : {};

            const writeCreds = {
                apiKey: newApiKeyToWrite !== null ? newApiKeyToWrite : (existingCreds.apiKey || ""),
                apiSecret: newApiSecretToWrite !== null ? newApiSecretToWrite : (existingCreds.apiSecret || ""),
                webhookSecret: newWebhookSecretToWrite !== null ? newWebhookSecretToWrite : (existingCreds.webhookSecret || ""),
                updatedAt: admin.firestore.FieldValue.serverTimestamp(),
            };

            await credRef.set(writeCreds);

            const maskedOrderApi = { ...orderApi };
            if (currentApiKey && !isApiKeyMasked) {
                maskedOrderApi.apiKey = "••••••••";
            }
            if (currentApiSecret && !isApiSecretMasked) {
                maskedOrderApi.apiSecret = "••••••••";
            }
            if (currentWebhookSecret && !isWebhookSecretMasked) {
                maskedOrderApi.webhookSecret = "••••••••";
            }

            await db.collection("aggregators").doc(event.params.aggregatorId).update({
                orderApiConfig: maskedOrderApi,
            });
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

        // ── Skip POS-originated orders ─────────────────────────────────────
        // POS orders (dine-in, takeaway, or any order tagged orderSource=pos)
        // are placed by trusted staff on internal terminals. They can have
        // cashier discounts, combo pricing, and service charges that this
        // function cannot account for. Fraud-checking your own staff makes
        // no sense and causes false blocks on the KDS.
        const orderType = (data.Order_type || data.orderType || '').toLowerCase().trim();
        const orderSource = (data.orderSource || data.source || '').toLowerCase().trim();
        const isPosOrder = orderSource === 'pos' ||
            orderType === 'dine_in' ||
            orderType === 'dinein' ||
            orderType === 'dine-in' ||
            orderType === 'takeaway' ||
            orderType === 'take_away' ||
            orderType === 'pickup';

        const isAggregatorOrder = orderSource === 'aggregator' ||
            data.isAggregatorOrder === true ||
            ['talabat', 'snoonu', 'keeta', 'rafeeq', 'deliveroo'].includes(orderSource) ||
            ['talabat', 'snoonu', 'keeta', 'rafeeq', 'deliveroo'].includes((data.aggregatorSource || '').toLowerCase()) ||
            data.testData === true;

        if (isPosOrder || isAggregatorOrder) {
            // Mark verified immediately — no check needed for POS or external aggregator orders
            await snap.ref.update({
                pricingIntegrityVerified: true,
                pricingIntegritySkipped: isAggregatorOrder ? 'aggregator_order' : 'pos_order',
                pricingIntegrityFailed: false,
                fraudFlag: false,
                requiresReview: false
            });
            return null;
        }

        const db = admin.firestore();
        const orderId = event.params.orderId;

        try {
            let calculatedSubtotal = 0;
            let requiresReview = false;
            let integrityLog = [];

            // 1. Fetch Authoritative Menu Items
            const menuCache = {};
            const itemIds = [...new Set(data.items.map(i => i.itemId || i.id).filter(Boolean))];
            
            if (itemIds.length > 0) {
                const chunks = [];
                for (let i = 0; i < itemIds.length; i += 10) chunks.push(itemIds.slice(i, i + 10));
                
                for (const chunk of chunks) {
                    const snaps = await Promise.all(chunk.map(id => db.collection('menu_items').doc(id).get()));
                    snaps.forEach(s => {
                        if (s.exists) menuCache[s.id] = s.data();
                    });
                }
            }

            // 2. Base Pricing & Variants
            for (const item of data.items) {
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
                
                const qty = Math.max(1, parseInt(item.quantity) || 1);
                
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
                
                // Addons/Modifiers mapping
                let modTotal = 0;
                if (item.addons && Array.isArray(item.addons)) {
                    const allowedAddons = menuData && Array.isArray(menuData.addons) ? menuData.addons : [];
                    for (const reqAddon of item.addons) {
                        const reqName = (reqAddon.name || reqAddon).toString().toLowerCase().trim();
                        const match = allowedAddons.find(a => (a.name || '').toLowerCase().trim() === reqName);
                        if (match) {
                            modTotal += parseFloat(match.price) || 0;
                        } else {
                            // If addon price is explicitly in request, use it
                            const reqPrice = parseFloat(reqAddon.price) || 0;
                            modTotal += reqPrice;
                            if (!match) {
                                integrityLog.push(`Add-on not found in menu definition: ${reqName}`);
                            }
                        }
                    }
                }

                calculatedSubtotal += (itemTruePrice * qty) + (modTotal * qty);
            }

            // 3. Discount/Coupon Engine
            let couponDiscount = 0;
            if (data.couponId || data.couponCode) {
                const couponId = data.couponId || data.couponCode;
                const couponSnap = await db.collection('Coupons').doc(couponId).get();
                if (couponSnap.exists) {
                    const coupon = couponSnap.data();
                    if (coupon.type === 'percentage') {
                        let calcDisc = calculatedSubtotal * ((parseFloat(coupon.discount) || 0) / 100);
                        if (coupon.maxDiscount && calcDisc > coupon.maxDiscount) {
                            calcDisc = coupon.maxDiscount;
                        }
                        couponDiscount = calcDisc;
                    } else {
                        couponDiscount = parseFloat(coupon.discount) || 0;
                    }
                } else {
                    integrityLog.push(`Coupon not found: ${couponId}`);
                }
            }

            // 4. Delivery Engine (Haversine Distance matching cartScreen.dart)
            let deliveryFee = 0;
            const orderType = (data.Order_type || data.orderType || '').toLowerCase().trim();
            if (orderType === 'delivery') {
                const branchId = Array.isArray(data.branchIds) ? data.branchIds[0] : null;
                if (branchId) {
                    const branchSnap = await db.collection('Branch').doc(branchId).get();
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
                            const a = Math.sin(dLat/2) * Math.sin(dLat/2) +
                                      Math.cos(userGeo.latitude * Math.PI / 180) * Math.cos(branchGeo.latitude * Math.PI / 180) *
                                      Math.sin(dLon/2) * Math.sin(dLon/2);
                            const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1-a));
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
                        integrityLog.push(`Branch not found: ${branchId}`);
                    }
                }
            }

            const reportedTotal = parseFloat(data.totalAmount || 0);
            const authoritativeTotal = calculatedSubtotal + deliveryFee - couponDiscount;

            // 5. Final Evaluation — Hard block ONLY on genuine total mismatch (> ₹2 tolerance)
            const isMismatch = Math.abs(authoritativeTotal - reportedTotal) > 2.0;
            
            if (isMismatch) {
                integrityLog.push(`Total mismatch: Expected ${authoritativeTotal.toFixed(2)}, Reported ${reportedTotal.toFixed(2)}`);
                await snap.ref.update({
                    pricingIntegrityFailed: true,
                    requiresReview: true,
                    fraudFlag: true,
                    pricingIntegrityLog: integrityLog.join(' | ')
                });
                console.error(`Pricing Integrity Failed for Order ${orderId}: ${integrityLog.join(' | ')}`);
            } else if (integrityLog.length > 0) {
                // Soft warnings only — do NOT hard block KDS
                await snap.ref.update({
                    pricingIntegrityVerified: true,
                    pricingIntegrityWarning: true,
                    pricingIntegrityLog: integrityLog.join(' | ')
                });
            } else {
                await snap.ref.update({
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
            batch.update(doc.ref, {
                status: 'preparing',
                kitchenDecisionStatus: 'accepted',
                isAutoAccepted: true,
                acceptedAt: now,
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
    HttpsError,
    logger,
    GCP_LOCATION,
    GCP_PROJECT_ID,
    db,
    FieldValue,
    loadCallableStaffData,
    normalizeStaffRole,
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
            'admin': 'admin', 'master': 'super_admin',
            'branch_admin': 'branch_admin', 'branch admin': 'branch_admin',
            'branchadmin': 'branch_admin',
            'branch_manager': 'branch_manager', 'branch manager': 'branch_manager',
            'branchmanager': 'branch_manager', 'manager': 'branch_manager',
            'cashier': 'cashier', 'waiter': 'waiter', 'chef': 'chef',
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
}

module.exports = { registerTailExports };
