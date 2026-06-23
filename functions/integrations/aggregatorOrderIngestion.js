"use strict";

const admin = require("firebase-admin");
const { logger } = require("firebase-functions");

const talabatClient = require("./talabatClient");
const snoonuClient = require("./snoonuClient");
const keetaClient = require("./keetaClient");

const db = admin.firestore();

/**
 * Loads all active aggregator configurations that have order integration enabled
 */
async function loadAggregatorConfigs() {
    const snapshot = await db.collection("aggregators")
        .where("isActive", "==", true)
        .get();
    
    const configs = [];
    snapshot.forEach((doc) => {
        const data = doc.data();
        if (data.orderApiConfig && data.orderApiConfig.enabled === true) {
            configs.push({ id: doc.id, ...data });
        }
    });
    return configs;
}

/**
 * Resolves the plaintext credentials from the private subcollection if masked values are present.
 */
async function resolveCredentials(config) {
    if (!config || !config.orderApiConfig) return config;
    
    const orderApi = config.orderApiConfig;
    const hasMaskedKey = orderApi.apiKey && orderApi.apiKey.includes("•");
    const hasMaskedSecret = orderApi.apiSecret && orderApi.apiSecret.includes("•");
    
    if (hasMaskedKey || hasMaskedSecret) {
        const credSnap = await db.collection("aggregators").doc(config.id).collection("private").doc("credentials").get();
        if (credSnap.exists) {
            const creds = credSnap.data() || {};
            return {
                ...config,
                orderApiConfig: {
                    ...orderApi,
                    apiKey: hasMaskedKey ? (creds.apiKey || "") : orderApi.apiKey,
                    apiSecret: hasMaskedSecret ? (creds.apiSecret || "") : orderApi.apiSecret
                }
            };
        }
    }
    return config;
}

/**
 * Executes a function with exponential backoff retry.
 */
async function executeWithRetry(fn, retries = 3, baseDelay = 1000, maxDelay = 8000) {
    let attempt = 0;
    while (true) {
        try {
            return await fn();
        } catch (error) {
            attempt++;
            if (attempt > retries) {
                throw error;
            }
            const delay = Math.min(baseDelay * Math.pow(2, attempt) + Math.random() * 1000, maxDelay);
            logger.warn(`[Ingestion] Attempt ${attempt} failed, retrying in ${Math.round(delay)}ms. Error: ${error.message || error}`);
            await new Promise((resolve) => setTimeout(resolve, delay));
        }
    }
}

/**
 * Poll a single aggregator's API for new orders
 */
async function pollAggregatorOrders(config) {
    config = await resolveCredentials(config);
    const sourceKey = (config.sourceKey || "").toLowerCase().trim();
    const orderApi = config.orderApiConfig;
    
    if (!orderApi || !orderApi.enabled) {
        logger.info(`[Ingestion] Order integration not enabled for ${config.name || config.id}`);
        return { success: false, reason: "integration_disabled" };
    }

    let client;
    let mapper;
    
    if (sourceKey === "talabat") {
        client = talabatClient;
        mapper = talabatClient.mapTalabatOrder;
    } else if (sourceKey === "snoonu") {
        client = snoonuClient;
        mapper = snoonuClient.mapSnoonuOrder;
    } else if (sourceKey === "keeta") {
        client = keetaClient;
        mapper = keetaClient.mapKeetaOrder;
    } else {
        logger.warn(`[Ingestion] Unsupported aggregator source key: ${sourceKey}`);
        return { success: false, reason: "unsupported_source" };
    }

    try {
        // Update status to polling
        await db.collection("aggregators").doc(config.id).update({
            "orderApiConfig.connectionStatus": "polling"
        });

        // 1. Fetch new orders (with retry)
        const rawOrders = await executeWithRetry(() => 
            client.fetchNewOrders(
                orderApi.apiKey,
                orderApi.apiSecret,
                orderApi.storeId,
                orderApi.environment || "sandbox",
                orderApi.baseUrl || ""
            )
        );

        logger.info(`[Ingestion] Fetched ${rawOrders.length} raw orders from ${config.name}`);

        let ingestedCount = 0;
        let acceptedCount = 0;

        // 2. Process each order in a batch to avoid N+1 queries
        const mappedOrders = [];
        for (const rawOrder of rawOrders) {
            try {
                const mapped = mapper(rawOrder, orderApi.branchStoreIds || {});
                if (mapped.externalOrderId) {
                    mappedOrders.push({ raw: rawOrder, mapped });
                } else {
                    logger.error("[Ingestion] Mapped order missing externalOrderId", rawOrder);
                }
            } catch (err) {
                logger.error("[Ingestion] Mapping failed for raw order:", err);
            }
        }

        const existingIds = new Set();
        if (mappedOrders.length > 0) {
            const extIds = mappedOrders.map(o => o.mapped.externalOrderId);
            const batchSize = 30;
            const queries = [];
            for (let i = 0; i < extIds.length; i += batchSize) {
                const chunk = extIds.slice(i, i + batchSize);
                queries.push(
                    db.collection("Orders")
                        .where("source", "==", sourceKey)
                        .where("externalOrderId", "in", chunk)
                        .get()
                );
            }
            const queryResults = await Promise.all(queries);
            for (const snap of queryResults) {
                for (const doc of snap.docs) {
                    existingIds.add(doc.data().externalOrderId);
                }
            }
        }

        const newOrders = mappedOrders.filter(o => !existingIds.has(o.mapped.externalOrderId));

        if (newOrders.length > 0) {
            const batch = db.batch();
            const orderRefs = [];
            
            for (const order of newOrders) {
                const docRef = db.collection("Orders").doc();
                orderRefs.push({ ref: docRef, order });
                
                const orderDoc = {
                    ...order.mapped,
                    createdAt: admin.firestore.FieldValue.serverTimestamp(),
                    createdAtMs: Date.now(),
                    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
                };
                batch.set(docRef, orderDoc);
                ingestedCount++;
            }
            
            await batch.commit();
            logger.info(`[Ingestion] Committed batch write for ${newOrders.length} orders`);

            // 3. Auto accept if configured
            if (orderApi.autoAcceptOrders === true) {
                const acceptPromises = orderRefs.map(async ({ ref, order }) => {
                    const extId = order.mapped.externalOrderId;
                    try {
                        await client.acceptOrder(
                            orderApi.apiKey,
                            orderApi.apiSecret,
                            orderApi.storeId,
                            extId,
                            orderApi.environment || "sandbox",
                            orderApi.baseUrl || ""
                        );
                        
                        await ref.update({
                            status: "preparing",
                            updatedAt: admin.firestore.FieldValue.serverTimestamp()
                        });
                        acceptedCount++;
                        logger.info(`[Ingestion] Auto-accepted order ${extId}`);
                    } catch (acceptErr) {
                        logger.error(`[Ingestion] Auto-accept failed for order ${extId}:`, acceptErr);
                    }
                });
                await Promise.all(acceptPromises);
            }
        }

        // 4. Update status to connected/success
        await db.collection("aggregators").doc(config.id).update({
            "orderApiConfig.lastPolledAt": admin.firestore.FieldValue.serverTimestamp(),
            "orderApiConfig.connectionStatus": "connected",
            "orderApiConfig.lastError": null
        });

        return {
            success: true,
            fetched: rawOrders.length,
            ingested: ingestedCount,
            accepted: acceptedCount
        };

    } catch (error) {
        logger.error(`[Ingestion] Error polling aggregator ${config.name || config.id}:`, error);

        // Update status to error
        await db.collection("aggregators").doc(config.id).update({
            "orderApiConfig.connectionStatus": "error",
            "orderApiConfig.lastError": error.message || String(error)
        });

        throw error;
    }
}

/**
 * Validate credentials via connection test
 */
async function testCredentials(config) {
    config = await resolveCredentials(config);
    const sourceKey = (config.sourceKey || "").toLowerCase().trim();
    const orderApi = config.orderApiConfig;
    
    if (!orderApi) {
        return { success: false, message: "No integration configuration details provided." };
    }

    let client;
    if (sourceKey === "talabat") {
        client = talabatClient;
    } else if (sourceKey === "snoonu") {
        client = snoonuClient;
    } else if (sourceKey === "keeta") {
        client = keetaClient;
    } else {
        return { success: false, message: `Aggregator source ${sourceKey} does not support order integrations.` };
    }

    try {
        if (!orderApi.apiKey || orderApi.apiKey.trim().length === 0 || orderApi.apiKey.includes("•")) {
            return { success: false, message: "API key cannot be empty or masked." };
        }
        if (!orderApi.storeId || orderApi.storeId.trim().length === 0) {
            return { success: false, message: "Store / Merchant ID cannot be empty." };
        }

        await client.fetchNewOrders(
            orderApi.apiKey,
            orderApi.apiSecret,
            orderApi.storeId,
            orderApi.environment || "sandbox",
            orderApi.baseUrl || ""
        );

        return { success: true, message: `Successfully connected to ${config.name} (${orderApi.environment}) API!` };
    } catch (error) {
        logger.error(`[Ingestion] Connection test failed for ${config.name}:`, error);
        return { success: false, message: `Connection failed: ${error.message || String(error)}` };
    }
}

module.exports = {
    loadAggregatorConfigs,
    pollAggregatorOrders,
    testCredentials,
    resolveCredentials
};
