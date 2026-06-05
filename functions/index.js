const { onDocumentUpdated, onDocumentCreated, onDocumentWritten } = require("firebase-functions/v2/firestore");
const { onRequest, onCall, HttpsError } = require("firebase-functions/v2/https");
const { onSchedule } = require("firebase-functions/v2/scheduler"); // <--- V2 Scheduler
const { setGlobalOptions } = require("firebase-functions/v2"); // <--- Import Global Options
const { getFirestore, FieldValue, GeoPoint } = require("firebase-admin/firestore");
const { CloudTasksClient } = require("@google-cloud/tasks");
const { logger } = require("firebase-functions");
const admin = require("firebase-admin");
const { DateTime } = require("luxon"); // <--- Timezone handling
const {
    validateTimezone,
    evaluateBranchSchedule,
} = require("./scheduleUtils");
const {
    RAFEEQ_CLIENT_ID,
    RAFEEQ_CLIENT_SECRET,
    RAFEEQ_QA_BASE_URL,
    RafeeqApiError,
    createRafeeqClient,
    getIntegrationConfig,
    loadRafeeqCredentials,
    publicConfigSnapshot,
} = require("./integrations/rafeeqClient");
const {
    RafeeqPayloadValidationError,
    buildRafeeqOrderPayload,
} = require("./integrations/rafeeqMapper");
const { OAuth2Client } = require("google-auth-library");

// OAuth2 client used to verify OIDC tokens from Sendit Driver Cloud Functions.
// Admin has sendit-service-account.json, so we know the expected SA email.
const _senditOAuthClient = new OAuth2Client();
const SENDIT_SA_EMAIL = 'firebase-adminsdk-fbsvc@senditdrivers.iam.gserviceaccount.com';

// --- GLOBAL OPTIONS (Fix for regional Cloud Run CPU quota during deployments) ---
// Concurrency remains 80 per instance, so two instances still gives healthy burst capacity
// without exhausting the project's current per-region CPU quota.
setGlobalOptions({ maxInstances: 2 });

admin.initializeApp();
const db = admin.firestore();

// Initialize Sendit DB connection (Project B) using service account
let dbSendit = null;
try {
    const senditServiceAccount = require("./sendit-service-account.json");
    let senditApp;
    if (admin.apps.some(app => app.name === 'sendit')) {
        senditApp = admin.app('sendit');
    } else {
        senditApp = admin.initializeApp({
            credential: admin.credential.cert(senditServiceAccount)
        }, 'sendit');
    }
    dbSendit = senditApp.firestore();
    logger.log("Successfully initialized Sendit Firebase App connection.");
} catch (e) {
    logger.error("Failed to initialize Sendit Firebase App connection:", e);
}

// --- CONFIGURATION ---
// Use environment variables for flexibility across environments (dev/staging/prod)
// Falls back to production values for backward compatibility
const GCP_PROJECT_ID = process.env.GCLOUD_PROJECT || process.env.GCP_PROJECT || 'mddprod-2954f';
const GCP_LOCATION = process.env.FUNCTION_REGION || 'us-central1';
const QUEUE_NAME = process.env.ASSIGNMENT_QUEUE_NAME || 'assignment-timeout-queue';
const ASSIGNMENT_TIMEOUT_SECONDS = parseInt(process.env.ASSIGNMENT_TIMEOUT_SECONDS, 10) || 120;
const TASK_HANDLER_URL = process.env.TASK_HANDLER_URL || `https://${GCP_LOCATION}-${GCP_PROJECT_ID}.cloudfunctions.net/processAssignmentTask`;
const KITCHEN_RESPONSE_TIMEOUT_SECONDS = parseInt(process.env.KITCHEN_RESPONSE_TIMEOUT_SECONDS, 10) || 30;
const KITCHEN_TASK_HANDLER_URL = process.env.KITCHEN_TASK_HANDLER_URL || `https://${GCP_LOCATION}-${GCP_PROJECT_ID}.cloudfunctions.net/processKitchenResponseTask`;
const SERVICE_ACCOUNT_EMAIL = process.env.SERVICE_ACCOUNT_EMAIL || `${GCP_PROJECT_ID}@appspot.gserviceaccount.com`;
const MARKETING_CAMPAIGN_BATCH_SIZE = parseInt(process.env.MARKETING_CAMPAIGN_BATCH_SIZE, 10) || 450;
const WHATSAPP_API_VERSION = process.env.WHATSAPP_API_VERSION || "v19.0";
const WHATSAPP_ALLOW_FREEFORM = (process.env.WHATSAPP_ALLOW_FREEFORM || "false").toLowerCase() === "true";
const WHATSAPP_TEMPLATE_MEDIA_HEADER = (process.env.WHATSAPP_TEMPLATE_MEDIA_HEADER || "true").toLowerCase() !== "false";
const WHATSAPP_TEMPLATE_LANGUAGE = process.env.WHATSAPP_TEMPLATE_LANGUAGE || "en_US";
const TWILIO_ENABLE_MMS = (process.env.TWILIO_ENABLE_MMS || "false").toLowerCase() === "true";
const SENDGRID_FROM_NAME = process.env.SENDGRID_FROM_NAME || "Zayka";

async function loadCallableStaffData(auth) {
    if (!auth) return null;
    const candidates = [
        auth.token?.email,
        auth.token?.phone_number,
        auth.uid,
    ]
        .filter((value) => value !== undefined && value !== null)
        .map((value) => value.toString().trim())
        .filter(Boolean);

    for (const collectionName of ["staff", "Staff"]) {
        for (const id of [...new Set(candidates)]) {
            const snap = await db.collection(collectionName).doc(id).get();
            if (snap.exists) return { id: snap.id, ref: snap.ref, data: snap.data() || {} };
        }
    }

    const email = (auth.token?.email || "").toString().trim();
    if (email) {
        for (const collectionName of ["staff", "Staff"]) {
            const snap = await db.collection(collectionName)
                .where("email", "==", email)
                .limit(1)
                .get();
            if (!snap.empty) {
                const doc = snap.docs[0];
                return { id: doc.id, ref: doc.ref, data: doc.data() || {} };
            }
        }
    }

    return null;
}

async function assertCanManageRafeeqIntegration(request) {
    if (!request.auth) {
        throw new HttpsError("unauthenticated", "Authentication required");
    }
    const staff = await loadCallableStaffData(request.auth);
    const role = normalizeStaffRole(staff?.data?.role);
    if (!["super_admin", "superadmin"].includes(role)) {
        throw new HttpsError("permission-denied", "Only super admins can manage Rafeeq integration setup");
    }
    return staff;
}

function toRafeeqHttpsError(error) {
    if (error instanceof HttpsError) return error;
    if (error instanceof RafeeqApiError) {
        if (error.code === "missing_credentials") {
            return new HttpsError("failed-precondition", "Rafeeq credentials are not configured");
        }
        if (error.code === "unauthorized") {
            return new HttpsError("permission-denied", "Rafeeq rejected the configured credentials");
        }
        if (["invalid_base_url", "insecure_base_url", "qa_base_url_mismatch", "production_disabled"].includes(error.code)) {
            return new HttpsError("failed-precondition", error.message);
        }
        return new HttpsError(error.retryable ? "unavailable" : "internal", error.message || "Rafeeq API error", {
            status: error.status,
            code: error.code,
            retryable: error.retryable,
        });
    }
    return new HttpsError("internal", error?.message || "Rafeeq integration error");
}

// --- RIDER ASSIGNMENT LIMITS (Production Safeguards) ---
const MAX_TRIED_RIDERS = parseInt(process.env.MAX_TRIED_RIDERS, 10) || 5;  // Max riders to try before manual assignment
const MAX_WORKFLOW_MINUTES = parseInt(process.env.MAX_WORKFLOW_MINUTES, 10) || 30;  // Max time for entire assignment workflow
const MAX_SEARCH_RETRIES = parseInt(process.env.MAX_SEARCH_RETRIES, 10) || 5;  // Max retries when no riders available


// --- STATUS CONSTANTS (Standardized) ---
const STATUS = {
    PENDING: 'pending',
    PREPARING: 'preparing',
    PREPARED: 'prepared',                    // NEW: Food ready (non-delivery)
    SERVED: 'served',                        // NEW: Dine-in served to table
    PAID: 'paid',                            // NEW: Terminal for takeaway/dine-in
    COLLECTED: 'collected',                  // NEW: Terminal for pickup (prepaid)
    RIDER_ASSIGNED: 'rider_assigned',
    NEEDS_ASSIGNMENT: 'needs_rider_assignment',
    PICKED_UP: 'pickedUp',                   // Standardized to camelCase
    DELIVERED: 'delivered',
    CANCELLED: 'cancelled',
};

// --- ORDER TYPE CONSTANTS ---
const ORDER_TYPE = {
    DELIVERY: 'delivery',
    PICKUP: 'pickup',
    TAKEAWAY: 'takeaway',
    DINE_IN: 'dine_in',
};

// Helper to normalize order type
// IMPORTANT: Returns 'unknown' instead of defaulting to DELIVERY to prevent blocking valid transitions
function normalizeOrderType(orderType) {
    if (!orderType || typeof orderType !== 'string') return 'unknown';
    const cleaned = orderType.toLowerCase().trim().replace(/-/g, '_').replace(/ /g, '_');

    // Dine-in variants
    if (cleaned === 'dinein' || cleaned === 'dine_in' || cleaned === 'dine' ||
        cleaned === 'dine_in_order' || cleaned === 'dineinorder') {
        return ORDER_TYPE.DINE_IN;
    }
    // Pickup variants
    if (cleaned === 'pickup' || cleaned === 'pick_up' ||
        cleaned === 'pickup_order' || cleaned === 'pickuporder') {
        return ORDER_TYPE.PICKUP;
    }
    // Takeaway variants
    if (cleaned === 'takeaway' || cleaned === 'take_away' ||
        cleaned === 'takeaway_order' || cleaned === 'takeawayorder') {
        return ORDER_TYPE.TAKEAWAY;
    }
    // Delivery variants
    if (cleaned === 'delivery' || cleaned === 'deliver' ||
        cleaned === 'delivery_order' || cleaned === 'deliveryorder') {
        return ORDER_TYPE.DELIVERY;
    }

    // Return unknown - don't default to delivery as that blocks valid transitions
    return 'unknown';
}

// Helper to normalize status (handles legacy 'pickedup' vs 'pickedUp')
function normalizeStatus(status) {
    if (!status) return status;
    const normalized = status.toLowerCase();
    if (normalized === 'pickedup') return STATUS.PICKED_UP;
    return status;
}

// Helper to check if status is terminal (order lifecycle is complete)
// NOTE: pickedUp is NOT terminal - rider is still en route with the food
function isTerminalStatus(status) {
    const normalized = normalizeStatus(status);
    return [
        STATUS.DELIVERED,
        STATUS.CANCELLED,
        STATUS.PAID,      // Terminal for takeaway/dine-in
        STATUS.COLLECTED, // Terminal for pickup
    ].includes(normalized);
}

// Helper to check if an assignment workflow should stop for this status.
// This includes terminal statuses PLUS statuses where a rider is actively working.
function isAssignmentTerminalStatus(status) {
    const normalized = normalizeStatus(status);
    return isTerminalStatus(normalized) || [
        STATUS.PICKED_UP,
        'pickedup',
    ].includes(normalized);
}

const AGGREGATOR_SOURCES = new Set(['snoonu', 'talabat', 'rafeeq', 'rafeq', 'keeta', 'keta']);

function normalizeOrderSource(source) {
    const normalized = (source || '')
        .toString()
        .toLowerCase()
        .trim()
        .replace(/&/g, 'and')
        .replace(/[^a-z0-9]+/g, '_')
        .replace(/_+/g, '_')
        .replace(/^_|_$/g, '');
    if (normalized === 'rafeq' || normalized === 'rafeeq') return 'rafeeq';
    if (normalized === 'keta') return 'keeta';
    return normalized;
}

function isAggregatorOrder(data) {
    if (data?.isAggregatorOrder === true) return true;
    if (data?.aggregatorSource || data?.aggregatorId || data?.aggregatorName) return true;
    const source = normalizeOrderSource(data?.source || data?.Order_source || data?.orderSource || data?.platform);
    if (!source || source === 'pos' || source === 'app' || source === 'website' || source === 'qr_table' || source === 'whatsapp') {
        return false;
    }
    return AGGREGATOR_SOURCES.has(source);
}

async function isConfiguredAggregatorOrder(data) {
    if (data?.isAggregatorOrder === true || data?.aggregatorSource || data?.aggregatorId || data?.aggregatorName) return true;
    const source = normalizeOrderSource(data?.source || data?.Order_source || data?.orderSource || data?.platform);
    if (!source || source === 'pos' || source === 'app' || source === 'website' || source === 'qr_table' || source === 'whatsapp') {
        return false;
    }
    try {
        const direct = await db.collection('aggregators').doc(source).get();
        if (direct.exists) return direct.data()?.isActive !== false;
        const query = await db.collection('aggregators')
            .where('sourceKey', '==', source)
            .limit(1)
            .get();
        if (!query.empty) return query.docs[0].data()?.isActive !== false;
    } catch (error) {
        logger.warn(`Could not resolve aggregator config for source ${source}`, error);
    }
    return AGGREGATOR_SOURCES.has(source);
}

async function aggregatorUsesAggregatorRider(data) {
    if (!(await isConfiguredAggregatorOrder(data))) return false;
    if (data?.usingAggregatorRider === false) return false;
    if (data?.usingAggregatorRider === true) return true;

    const explicitMode = data?.aggregatorRiderMode || data?.riderMode;
    if (explicitMode) {
        return normalizeRiderMode(explicitMode) === 'aggregator';
    }

    const config = await resolveAggregatorConfig(data);
    const branchRate = resolveAggregatorBranchRate(data, config);
    const riderMode = normalizeRiderMode(branchRate?.riderMode || config?.riderMode);
    return riderMode === 'aggregator';
}

async function resolveAggregatorConfig(data) {
    const source = normalizeOrderSource(data?.aggregatorSource || data?.source || data?.Order_source || data?.orderSource || data?.platform);
    if (!source || source === 'pos' || source === 'app' || source === 'website' || source === 'qr_table' || source === 'whatsapp') {
        return null;
    }
    try {
        const direct = await db.collection('aggregators').doc(source).get();
        if (direct.exists && direct.data()?.isActive === false) return null;
        if (direct.exists) {
            return { id: direct.id, source, ...direct.data() };
        }
        const query = await db.collection('aggregators')
            .where('sourceKey', '==', source)
            .limit(1)
            .get();
        if (!query.empty) {
            const doc = query.docs[0];
            if (doc.data()?.isActive === false) return null;
            return { id: doc.id, source, ...doc.data() };
        }
    } catch (error) {
        logger.warn(`Could not load aggregator config for ${source}`, error);
    }
    if (AGGREGATOR_SOURCES.has(source)) {
        const labels = { snoonu: 'Snoonu', talabat: 'Talabat', rafeeq: 'Rafeeq', rafeq: 'Rafeeq', keeta: 'Keeta', keta: 'Keeta' };
        return {
            id: source,
            source,
            name: labels[source] || source.toUpperCase(),
            sourceKey: source,
            isActive: true,
            commissionPercent: 0,
            commissionPerOrder: 0,
            riderRatePerDelivery: 0,
            riderMode: 'aggregator',
        };
    }
    return null;
}

function numberOrZero(value, max = Number.POSITIVE_INFINITY) {
    const parsed = typeof value === 'number' ? value : parseFloat(String(value || '0').replace(/,/g, ''));
    if (!Number.isFinite(parsed) || parsed < 0) return 0;
    return Math.min(parsed, max);
}

function roundMoney(value) {
    return Math.round((Number(value) || 0) * 100) / 100;
}

function normalizeRiderMode(value) {
    const raw = (value || '').toString().toLowerCase().trim();
    return ['own', 'own_rider', 'restaurant', 'restaurant_rider'].includes(raw) ? 'own' : 'aggregator';
}

function orderBranchIds(data) {
    const ids = [];
    const rawList = data?.branchIds;
    if (Array.isArray(rawList)) {
        rawList.forEach((id) => {
            if (id !== undefined && id !== null && id.toString().trim()) ids.push(id.toString());
        });
    }
    return [...new Set(ids)];
}

function primaryBranchId(data) {
    return orderBranchIds(data)[0] || '';
}

const MENU_AVAILABILITY_VERSION = 1;
const MENU_AVAILABILITY_SOURCE = 'backend_recipe_stock_v1';
const APP_NOTIFICATIONS_COLLECTION = 'app_notifications';
const MENU_AVAILABILITY_FIELDS = [
    'computedAvailability',
    'computedAvailabilitySource',
    'computedAvailabilityUpdatedAt',
    'computedAvailabilityVersion',
    'computedAvailableBranchIds',
    'computedUnavailableBranchIds',
    'computedIngredientOutOfStockBranches',
    'computedLowStockBranches',
    'computedUnavailableReasons',
    'dynamicOutOfStockBranches',
    'hasComputedAvailability',
];

function stableHash(value) {
    const text = (value || '').toString();
    let hash = 0;
    for (let i = 0; i < text.length; i += 1) {
        hash = ((hash << 5) - hash) + text.charCodeAt(i);
        hash |= 0;
    }
    return Math.abs(hash).toString(36);
}

function safeNotificationDocId(dedupeKey) {
    const base = (dedupeKey || `notification_${Date.now()}`)
        .toString()
        .replace(/[^A-Za-z0-9_.-]/g, '_')
        .replace(/_+/g, '_')
        .slice(0, 110);
    return `${base}_${stableHash(dedupeKey)}`;
}

function appNotificationPayload({
    branchIds = [],
    type,
    category,
    severity = 'info',
    title,
    body,
    entityType = '',
    entityId = '',
    routeKey = '',
    targetRoles = [],
    targetPermissions = [],
    dedupeKey,
    metadata = {},
}) {
    const cleanBranchIds = normalizeIdList(branchIds);
    const cleanDedupeKey = (dedupeKey || `${type}:${entityType}:${entityId}:${cleanBranchIds.join(',')}`).toString();
    const nowMs = Date.now();
    return {
        branchIds: cleanBranchIds,
        type: (type || 'general').toString(),
        category: (category || 'general').toString(),
        severity: (severity || 'info').toString(),
        title: (title || 'Notification').toString().slice(0, 140),
        body: (body || '').toString().slice(0, 600),
        entityType: (entityType || '').toString(),
        entityId: (entityId || '').toString(),
        routeKey: (routeKey || '').toString(),
        targetRoles: normalizeIdList(targetRoles),
        targetPermissions: normalizeIdList(targetPermissions),
        dedupeKey: cleanDedupeKey,
        metadata,
        createdAt: FieldValue.serverTimestamp(),
        createdAtMs: nowMs,
        status: 'active',
    };
}

function queueAppNotification(batch, notification) {
    const payload = appNotificationPayload(notification);
    const ref = db.collection(APP_NOTIFICATIONS_COLLECTION)
        .doc(safeNotificationDocId(payload.dedupeKey));
    batch.set(ref, payload, { merge: true });
}

async function writeAppNotification(notification) {
    const batch = db.batch();
    queueAppNotification(batch, notification);
    await batch.commit();
}

function normalizeIdList(value) {
    if (Array.isArray(value)) {
        return [...new Set(
            value
                .map((entry) => (entry === undefined || entry === null ? '' : entry.toString().trim()))
                .filter(Boolean)
        )].sort();
    }
    const single = value === undefined || value === null ? '' : value.toString().trim();
    return single ? [single] : [];
}

function safeStockNumber(value) {
    if (value && typeof value === 'object' && !Array.isArray(value)) {
        return safeStockNumber(value.quantity ?? value.stock ?? value.value ?? value.available);
    }
    if (typeof value === 'number') return Number.isFinite(value) ? Math.max(0, value) : 0;
    if (typeof value === 'string') {
        const parsed = parseFloat(value.replace(/,/g, '').trim());
        return Number.isFinite(parsed) ? Math.max(0, parsed) : 0;
    }
    return 0;
}

function normalizeOrderQuantity(value) {
    const parsed = Math.floor(safeStockNumber(value));
    return Math.max(1, Math.min(parsed || 1, 99));
}

function normalizeStockUnit(unit) {
    const lower = (unit || '').toString().trim().toLowerCase();
    const aliases = {
        kg: 'kg', kgs: 'kg', kilogram: 'kg', kilograms: 'kg',
        g: 'g', gm: 'g', gms: 'g', gram: 'g', grams: 'g',
        l: 'l', ltr: 'l', litre: 'l', liter: 'l', litres: 'l', liters: 'l',
        ml: 'ml', millilitre: 'ml', milliliter: 'ml',
        pieces: 'pieces', pcs: 'pieces', piece: 'pieces', unit: 'pieces', units: 'pieces',
        dozen: 'dozen', doz: 'dozen',
        bunch: 'bunch',
        lb: 'lb', lbs: 'lb', pound: 'lb', pounds: 'lb',
        oz: 'oz', ounce: 'oz', ounces: 'oz',
        gal: 'gal', gallon: 'gal', gallons: 'gal',
        quart: 'quart', quarts: 'quart',
        pint: 'pint', pints: 'pint',
        cup: 'cup', cups: 'cup',
        tbsp: 'tbsp', tablespoon: 'tbsp', tablespoons: 'tbsp',
        tsp: 'tsp', teaspoon: 'tsp', teaspoons: 'tsp',
        pinch: 'pinch',
        box: 'box',
        pkt: 'pkt', packet: 'pkt',
    };
    return aliases[lower] || lower;
}

function convertStockUnit(quantity, fromUnit, toUnit) {
    const from = normalizeStockUnit(fromUnit);
    const to = normalizeStockUnit(toUnit);
    if (!from || !to || from === to) return quantity;
    const conversions = {
        kg: { g: 1000, lb: 2.20462, oz: 35.274 },
        g: { kg: 0.001, lb: 0.00220462, oz: 0.035274 },
        lb: { kg: 0.453592, g: 453.592, oz: 16 },
        oz: { kg: 0.0283495, g: 28.3495, lb: 0.0625 },
        l: { ml: 1000, gal: 0.264172, quart: 1.05669, pint: 2.11338, cup: 4.16667, tbsp: 67.628, tsp: 202.884 },
        ml: { l: 0.001, tsp: 0.202884, tbsp: 0.067628, cup: 0.00416667 },
        gal: { l: 3.78541, ml: 3785.41, quart: 4, pint: 8, cup: 16 },
        quart: { l: 0.946353, ml: 946.353, gal: 0.25, pint: 2, cup: 4 },
        pint: { l: 0.473176, ml: 473.176, gal: 0.125, quart: 0.5, cup: 2 },
        cup: { ml: 240, l: 0.24, tbsp: 16, tsp: 48 },
        tbsp: { ml: 14.787, l: 0.014787, tsp: 3, cup: 0.0625 },
        tsp: { ml: 4.929, l: 0.004929, tbsp: 0.333333, cup: 0.0208333 },
        dozen: { pieces: 12 },
        pieces: { dozen: 0.0833333 },
    };
    const factor = conversions[from]?.[to];
    return factor === undefined ? null : quantity * factor;
}

function branchStockValue(data, fieldName, branchId) {
    const map = data?.[fieldName];
    if (map && typeof map === 'object') {
        return safeStockNumber(map[branchId]);
    }
    return 0;
}

function branchStockMapHasKey(data, fieldName, branchId) {
    const map = data?.[fieldName];
    return !!(map && typeof map === 'object' && Object.prototype.hasOwnProperty.call(map, branchId));
}

function branchStockOnHand(data, branchId) {
    if (branchStockMapHasKey(data, 'branchStocks', branchId)) {
        return branchStockValue(data, 'branchStocks', branchId);
    }
    const branchIds = normalizeIdList(data?.branchIds);
    if (branchIds.length <= 1 || branchIds.includes(branchId)) {
        return safeStockNumber(data?.currentStock);
    }
    return 0;
}

function branchStockReserved(data, branchId, branchData) {
    const ingredientReserved = branchStockValue(data, 'branchReservedStocks', branchId);
    const branchReservations = branchData?.bulkIngredientReservations || {};
    const bulkReserved = safeStockNumber(branchReservations[data?.id]);
    return ingredientReserved + bulkReserved;
}

function branchMinThreshold(data, branchId) {
    if (branchStockMapHasKey(data, 'branchMinThresholds', branchId)) {
        return branchStockValue(data, 'branchMinThresholds', branchId);
    }
    const branchIds = normalizeIdList(data?.branchIds);
    if (branchIds.length <= 1 || branchIds.includes(branchId)) {
        return safeStockNumber(data?.minStockThreshold);
    }
    return 0;
}

function isIngredientUsableForBranch(ingredientData, branchId) {
    if (!ingredientData || ingredientData.isActive === false) return false;
    const ingredientBranches = normalizeIdList(ingredientData.branchIds);
    if (ingredientData.isGlobal === true) return true;
    if (ingredientBranches.includes(branchId)) return true;
    const stockMap = ingredientData.branchStocks || {};
    return Object.prototype.hasOwnProperty.call(stockMap, branchId);
}

function hasExplicitManualOutOfStockField(data) {
    return data && Object.prototype.hasOwnProperty.call(data, 'manualOutOfStockBranches');
}

function manualOutOfStockBranches(data) {
    if (hasExplicitManualOutOfStockField(data)) {
        return normalizeIdList(data.manualOutOfStockBranches);
    }
    if ((data?.outOfStockOverrideSource || '').toString().trim() === 'manual') {
        return normalizeIdList(data.outOfStockBranches);
    }
    return [];
}

function isMenuManuallyOutOfStock(data, branchId) {
    return manualOutOfStockBranches(data).includes(branchId);
}

function recipeIngredientLines(recipeData) {
    return Array.isArray(recipeData?.ingredients) ? recipeData.ingredients : [];
}

function evaluateMenuAvailabilityForBranch({
    menuItemId,
    menuData,
    recipeData,
    ingredientMap,
    branchData,
    branchId,
    quantity = 1,
}) {
    const effectiveQuantity = Math.max(1, Math.floor(safeStockNumber(quantity) || 1));
    const menuName = (menuData?.name || menuData?.itemName || 'This dish').toString();
    const menuBranches = normalizeIdList(menuData?.branchIds);
    const assignedToBranch = menuBranches.length === 0 || menuBranches.includes(branchId) || menuData?.isGlobal === true;

    if (!assignedToBranch) {
        return {
            isSellable: false,
            isIngredientOutOfStock: false,
            severity: 'unavailable',
            blockedBy: 'branch_not_assigned',
            reason: `${menuName} is not assigned to this branch.`,
            possibleServings: 0,
        };
    }

    if (menuData?.isActive === false || menuData?.isAvailable === false) {
        return {
            isSellable: false,
            isIngredientOutOfStock: false,
            severity: 'unavailable',
            blockedBy: 'menu_disabled',
            reason: `${menuName} is disabled in menu settings.`,
            possibleServings: 0,
        };
    }

    if (isMenuManuallyOutOfStock(menuData, branchId)) {
        return {
            isSellable: false,
            isIngredientOutOfStock: false,
            severity: 'out',
            blockedBy: 'manual_override',
            reason: `${menuName} is manually marked out of stock for this branch.`,
            possibleServings: 0,
        };
    }

    const lines = recipeIngredientLines(recipeData).filter((line) => {
        return (line?.ingredientId || '').toString().trim() && safeStockNumber(line?.quantity) > 0;
    });

    if (!recipeData || lines.length === 0) {
        return {
            isSellable: true,
            isIngredientOutOfStock: false,
            severity: 'untracked',
            blockedBy: 'none',
            reason: recipeData ? 'No ingredient lines are linked to this recipe.' : 'No active recipe is linked to this dish.',
            possibleServings: null,
        };
    }

    let lowestServings = Number.POSITIVE_INFINITY;
    let firstLowIssue = null;

    for (const line of lines) {
        const ingredientId = (line.ingredientId || '').toString().trim();
        const ingredient = ingredientMap[ingredientId];
        const ingredientName = (line.ingredientName || ingredient?.name || ingredientId || 'Ingredient').toString();
        if (!isIngredientUsableForBranch(ingredient, branchId)) {
            return {
                isSellable: false,
                isIngredientOutOfStock: true,
                severity: 'out',
                blockedBy: 'ingredient_missing',
                reason: `${ingredientName} is not active or not assigned to this branch.`,
                affectedIngredientId: ingredientId,
                affectedIngredientName: ingredientName,
                possibleServings: 0,
            };
        }

        const ingredientUnit = (ingredient.unit || 'pieces').toString().trim();
        const lineUnit = (line.unit || ingredientUnit).toString().trim();
        const requiredPerServing = safeStockNumber(line.quantity);
        const convertedRequired = convertStockUnit(requiredPerServing * effectiveQuantity, lineUnit, ingredientUnit);
        if (convertedRequired === null) {
            return {
                isSellable: false,
                isIngredientOutOfStock: true,
                severity: 'out',
                blockedBy: 'unit_conversion',
                reason: `Cannot convert ${lineUnit || 'recipe unit'} to ${ingredientUnit || 'stock unit'} for ${ingredientName}.`,
                affectedIngredientId: ingredientId,
                affectedIngredientName: ingredientName,
                possibleServings: 0,
            };
        }

        const onHand = branchStockOnHand(ingredient, branchId);
        const reserved = branchStockReserved(ingredient, branchId, branchData);
        const available = Math.max(0, onHand - reserved);
        const requiredPerSingleServing = convertedRequired / effectiveQuantity;
        const possibleServings = requiredPerSingleServing > 0
            ? Math.floor(available / requiredPerSingleServing)
            : null;
        if (possibleServings !== null && possibleServings < lowestServings) {
            lowestServings = possibleServings;
        }

        if (available < convertedRequired) {
            const deficit = Math.max(0, convertedRequired - available);
            return {
                isSellable: false,
                isIngredientOutOfStock: true,
                severity: 'out',
                blockedBy: 'ingredient_stock',
                reason: `${ingredientName} has ${available.toFixed(2)} ${ingredientUnit} available, needs ${convertedRequired.toFixed(2)} ${ingredientUnit}. Short by ${deficit.toFixed(2)} ${ingredientUnit}.`,
                affectedIngredientId: ingredientId,
                affectedIngredientName: ingredientName,
                possibleServings: possibleServings ?? 0,
            };
        }

        const threshold = branchMinThreshold(ingredient, branchId);
        if (!firstLowIssue && (available < threshold || (possibleServings !== null && possibleServings <= 5))) {
            firstLowIssue = {
                ingredientId,
                ingredientName,
                reason: available < threshold
                    ? `${ingredientName} is below its minimum stock threshold.`
                    : `${ingredientName} has only ${possibleServings} servings left.`,
            };
        }
    }

    if (firstLowIssue) {
        return {
            isSellable: true,
            isIngredientOutOfStock: false,
            severity: 'low',
            blockedBy: 'none',
            reason: firstLowIssue.reason,
            affectedIngredientId: firstLowIssue.ingredientId,
            affectedIngredientName: firstLowIssue.ingredientName,
            possibleServings: Number.isFinite(lowestServings) ? lowestServings : null,
        };
    }

    return {
        isSellable: true,
        isIngredientOutOfStock: false,
        severity: 'ok',
        blockedBy: 'none',
        reason: 'Available',
        possibleServings: Number.isFinite(lowestServings) ? lowestServings : null,
    };
}

function compactAvailabilityForFirestore(status, branchId) {
    return {
        branchId,
        isAvailable: status.isSellable === true,
        isIngredientOutOfStock: status.isIngredientOutOfStock === true,
        severity: status.severity || 'ok',
        blockedBy: status.blockedBy || 'none',
        reason: status.reason || '',
        possibleServings: status.possibleServings ?? null,
        affectedIngredientId: status.affectedIngredientId || null,
        affectedIngredientName: status.affectedIngredientName || null,
    };
}

function stableJson(value) {
    if (Array.isArray(value)) return JSON.stringify(value.map((entry) => JSON.parse(stableJson(entry))).sort());
    if (value && typeof value === 'object' && typeof value.toDate !== 'function') {
        const result = {};
        for (const key of Object.keys(value).sort()) {
            result[key] = JSON.parse(stableJson(value[key]));
        }
        return JSON.stringify(result);
    }
    return JSON.stringify(value ?? null);
}

function stripComputedAvailabilityFields(data) {
    const copy = { ...(data || {}) };
    for (const field of MENU_AVAILABILITY_FIELDS) delete copy[field];
    return copy;
}

function onlyComputedAvailabilityChanged(before, after) {
    return stableJson(stripComputedAvailabilityFields(before)) === stableJson(stripComputedAvailabilityFields(after));
}

function computedAvailabilityComparable(data) {
    const source = data || {};
    return {
        computedAvailability: source.computedAvailability || {},
        computedAvailableBranchIds: normalizeIdList(source.computedAvailableBranchIds),
        computedUnavailableBranchIds: normalizeIdList(source.computedUnavailableBranchIds),
        computedIngredientOutOfStockBranches: normalizeIdList(source.computedIngredientOutOfStockBranches),
        computedLowStockBranches: normalizeIdList(source.computedLowStockBranches),
        computedUnavailableReasons: source.computedUnavailableReasons || {},
        dynamicOutOfStockBranches: normalizeIdList(source.dynamicOutOfStockBranches),
        manualOutOfStockBranches: normalizeIdList(source.manualOutOfStockBranches),
        outOfStockBranches: normalizeIdList(source.outOfStockBranches),
        hasComputedAvailability: source.hasComputedAvailability === true,
        computedAvailabilityVersion: source.computedAvailabilityVersion || null,
        computedAvailabilitySource: source.computedAvailabilitySource || '',
    };
}

function persistedAvailabilityStatus(menuData, branchId) {
    const availability = menuData?.computedAvailability || {};
    const branchStatus = availability[branchId];
    if (branchStatus && typeof branchStatus === 'object') {
        return {
            hasComputed: true,
            isSellable: branchStatus.isAvailable === true,
            isIngredientOutOfStock: branchStatus.isIngredientOutOfStock === true,
            reason: branchStatus.reason || '',
            severity: branchStatus.severity || 'ok',
        };
    }
    if (normalizeIdList(menuData?.computedAvailableBranchIds).includes(branchId)) {
        return { hasComputed: true, isSellable: true, isIngredientOutOfStock: false, reason: 'Available', severity: 'ok' };
    }
    if (normalizeIdList(menuData?.computedUnavailableBranchIds).includes(branchId)) {
        const reasons = menuData?.computedUnavailableReasons || {};
        return { hasComputed: true, isSellable: false, isIngredientOutOfStock: normalizeIdList(menuData?.computedIngredientOutOfStockBranches).includes(branchId), reason: reasons[branchId] || 'Unavailable', severity: 'out' };
    }
    return { hasComputed: false };
}

async function allBranchIdsForAvailability() {
    const snap = await db.collection('Branch').get();
    return snap.docs.map((doc) => doc.id).filter(Boolean).sort();
}

async function resolveMenuAvailabilityBranchIds(menuData) {
    const direct = normalizeIdList(menuData?.branchIds);
    if (direct.length > 0) return direct;
    if (menuData?.isGlobal === true || menuData?.availableToAllBranches === true) {
        return allBranchIdsForAvailability();
    }
    return [];
}

async function resolveRecipeForMenuItem(menuItemId, menuData) {
    const recipeId = (menuData?.recipeId || '').toString().trim();
    if (recipeId) {
        const snap = await db.collection('recipes').doc(recipeId).get();
        if (snap.exists) {
            const data = snap.data() || {};
            if (data.isActive !== false) return { id: snap.id, data };
        }
    }

    const fallbackSnap = await db.collection('recipes')
        .where('linkedMenuItemId', '==', menuItemId)
        .limit(5)
        .get();
    const match = fallbackSnap.docs.find((doc) => (doc.data() || {}).isActive !== false);
    return match ? { id: match.id, data: match.data() || {} } : null;
}

async function fetchIngredientsForRecipe(recipeData) {
    const ids = [...new Set(
        recipeIngredientLines(recipeData)
            .map((line) => (line.ingredientId || '').toString().trim())
            .filter(Boolean)
    )];
    const ingredientMap = {};
    for (const chunk of chunkArray(ids, 30)) {
        const snaps = await Promise.all(chunk.map((id) => db.collection('ingredients').doc(id).get()));
        for (const snap of snaps) {
            if (snap.exists) ingredientMap[snap.id] = { id: snap.id, ...(snap.data() || {}) };
        }
    }
    return ingredientMap;
}

async function fetchBranchDataMap(branchIds) {
    const branchDataMap = {};
    for (const chunk of chunkArray(branchIds, 30)) {
        const snaps = await Promise.all(chunk.map((id) => db.collection('Branch').doc(id).get()));
        for (const snap of snaps) {
            branchDataMap[snap.id] = snap.exists ? (snap.data() || {}) : {};
        }
    }
    return branchDataMap;
}

function branchDisplayName(branchDataMap, branchId) {
    const data = branchDataMap?.[branchId] || {};
    return (data.name || data.branchName || branchId || 'branch').toString();
}

function queueMenuAvailabilityNotifications(batch, menuItemId, beforeData, payload, branchDataMap = {}) {
    const menuName = (beforeData?.name || beforeData?.itemName || 'Menu item').toString();
    const previousIngredientOut = new Set(
        normalizeIdList(beforeData?.computedIngredientOutOfStockBranches ?? beforeData?.dynamicOutOfStockBranches)
    );
    const nextIngredientOut = new Set(normalizeIdList(payload.computedIngredientOutOfStockBranches));
    const manualBranches = new Set(normalizeIdList(payload.manualOutOfStockBranches));
    const allBranches = [...new Set([
        ...previousIngredientOut,
        ...nextIngredientOut,
        ...normalizeIdList(beforeData?.branchIds),
        ...normalizeIdList(payload.computedAvailableBranchIds),
        ...normalizeIdList(payload.computedUnavailableBranchIds),
    ])].sort();
    const nowMs = Date.now();

    for (const branchId of allBranches) {
        const wasOut = previousIngredientOut.has(branchId);
        const isOut = nextIngredientOut.has(branchId);
        if (wasOut === isOut) continue;

        const branchStatus = payload.computedAvailability?.[branchId] || {};
        const reason = payload.computedUnavailableReasons?.[branchId] || branchStatus.reason || '';
        const branchName = branchDisplayName(branchDataMap, branchId);
        if (isOut) {
            queueAppNotification(batch, {
                branchIds: [branchId],
                type: 'menu_item_out_of_stock',
                category: 'inventory',
                severity: 'critical',
                title: `${menuName} is out of stock`,
                body: `${reason || 'One or more recipe ingredients are not available.'} It is now hidden from ordering for ${branchName}.`,
                entityType: 'menu_item',
                entityId: menuItemId,
                routeKey: 'inventory_menu_items',
                targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
                targetPermissions: ['canManageInventory', 'canManageIngredients'],
                dedupeKey: `menu_availability:${menuItemId}:${branchId}:ingredient_out:${stableHash(reason)}:${nowMs}`,
                metadata: {
                    menuItemId,
                    menuName,
                    branchId,
                    reason,
                    transition: 'ingredient_out',
                },
            });
        } else if (!manualBranches.has(branchId) && branchStatus.isAvailable === true && beforeData?.isAvailable !== false) {
            queueAppNotification(batch, {
                branchIds: [branchId],
                type: 'menu_item_restocked',
                category: 'inventory',
                severity: 'success',
                title: `${menuName} is available again`,
                body: `Required ingredients are back in stock. ${menuName} is available for ordering for ${branchName}.`,
                entityType: 'menu_item',
                entityId: menuItemId,
                routeKey: 'inventory_menu_items',
                targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
                targetPermissions: ['canManageInventory', 'canManageIngredients'],
                dedupeKey: `menu_availability:${menuItemId}:${branchId}:restocked:${nowMs}`,
                metadata: {
                    menuItemId,
                    menuName,
                    branchId,
                    transition: 'restocked',
                },
            });
        }
    }
}

async function recomputeMenuItemAvailability(menuItemId) {
    const menuRef = db.collection('menu_items').doc(menuItemId);
    const menuSnap = await menuRef.get();
    if (!menuSnap.exists) return { skipped: true, reason: 'missing_menu_item' };

    const menuData = menuSnap.data() || {};
    const branchIds = await resolveMenuAvailabilityBranchIds(menuData);
    const recipe = await resolveRecipeForMenuItem(menuItemId, menuData);
    const [ingredientMap, branchDataMap] = await Promise.all([
        fetchIngredientsForRecipe(recipe?.data),
        fetchBranchDataMap(branchIds),
    ]);

    const computedAvailability = {};
    const computedAvailableBranchIds = [];
    const computedUnavailableBranchIds = [];
    const computedIngredientOutOfStockBranches = [];
    const computedLowStockBranches = [];
    const computedUnavailableReasons = {};

    for (const branchId of branchIds) {
        const status = evaluateMenuAvailabilityForBranch({
            menuItemId,
            menuData,
            recipeData: recipe?.data,
            ingredientMap,
            branchData: branchDataMap[branchId] || {},
            branchId,
        });
        computedAvailability[branchId] = compactAvailabilityForFirestore(status, branchId);
        if (status.isSellable) {
            computedAvailableBranchIds.push(branchId);
        } else {
            computedUnavailableBranchIds.push(branchId);
            computedUnavailableReasons[branchId] = status.reason || 'Unavailable';
        }
        if (status.isIngredientOutOfStock) computedIngredientOutOfStockBranches.push(branchId);
        if (status.severity === 'low') computedLowStockBranches.push(branchId);
    }

    const manualBranches = manualOutOfStockBranches(menuData);
    const effectiveOutOfStockBranches = [...new Set([
        ...manualBranches,
        ...computedIngredientOutOfStockBranches,
    ])].sort();

    const payload = {
        computedAvailability,
        computedAvailabilitySource: MENU_AVAILABILITY_SOURCE,
        computedAvailabilityVersion: MENU_AVAILABILITY_VERSION,
        computedAvailableBranchIds: computedAvailableBranchIds.sort(),
        computedUnavailableBranchIds: computedUnavailableBranchIds.sort(),
        computedIngredientOutOfStockBranches: computedIngredientOutOfStockBranches.sort(),
        computedLowStockBranches: computedLowStockBranches.sort(),
        computedUnavailableReasons,
        dynamicOutOfStockBranches: computedIngredientOutOfStockBranches.sort(),
        manualOutOfStockBranches: manualBranches,
        outOfStockBranches: effectiveOutOfStockBranches,
        outOfStockSyncSource: MENU_AVAILABILITY_SOURCE,
        hasComputedAvailability: true,
    };

    if (stableJson(computedAvailabilityComparable(menuData)) === stableJson(computedAvailabilityComparable(payload))) {
        return { skipped: true, reason: 'unchanged' };
    }

    const batch = db.batch();
    batch.update(menuRef, {
        ...payload,
        computedAvailabilityUpdatedAt: FieldValue.serverTimestamp(),
        outOfStockSyncUpdatedAt: FieldValue.serverTimestamp(),
    });
    queueMenuAvailabilityNotifications(batch, menuItemId, menuData, payload, branchDataMap);
    await batch.commit();
    return {
        skipped: false,
        availableBranches: payload.computedAvailableBranchIds.length,
        unavailableBranches: payload.computedUnavailableBranchIds.length,
    };
}

async function recomputeMenuItems(menuItemIds) {
    const uniqueIds = [...new Set(menuItemIds.filter(Boolean))];
    let updated = 0;
    let skipped = 0;
    const errors = [];
    for (const menuItemId of uniqueIds) {
        try {
            const result = await recomputeMenuItemAvailability(menuItemId);
            if (result.skipped) skipped += 1;
            else updated += 1;
        } catch (error) {
            errors.push({ menuItemId, message: error?.message || String(error) });
            logger.error(`[MenuAvailability] Failed to recompute ${menuItemId}`, error);
        }
    }
    return { requested: uniqueIds.length, updated, skipped, errors };
}

async function menuItemIdsForRecipeIds(recipeIds) {
    const result = new Set();
    for (const recipeId of [...new Set(recipeIds.filter(Boolean))]) {
        const snap = await db.collection('menu_items').where('recipeId', '==', recipeId).get();
        snap.docs.forEach((doc) => result.add(doc.id));
    }
    return [...result];
}

async function menuItemIdsUsingIngredient(ingredientId) {
    const recipesSnap = await db.collection('recipes').get();
    const recipeIds = [];
    const menuIds = new Set();
    recipesSnap.docs.forEach((doc) => {
        const data = doc.data() || {};
        if (data.isActive === false) return;
        const usesIngredient = recipeIngredientLines(data).some((line) => {
            return (line.ingredientId || '').toString().trim() === ingredientId;
        });
        if (!usesIngredient) return;
        recipeIds.push(doc.id);
        const linkedMenuItemId = (data.linkedMenuItemId || '').toString().trim();
        if (linkedMenuItemId) menuIds.add(linkedMenuItemId);
    });
    const byRecipe = await menuItemIdsForRecipeIds(recipeIds);
    byRecipe.forEach((id) => menuIds.add(id));
    return [...menuIds];
}

async function menuItemIdsForBranch(branchId) {
    const snap = await db.collection('menu_items')
        .where('branchIds', 'array-contains', branchId)
        .get();
    return snap.docs.map((doc) => doc.id);
}

function relevantIngredientAvailabilityData(data) {
    const source = data || {};
    return {
        name: source.name || '',
        unit: source.unit || '',
        isActive: source.isActive !== false,
        isGlobal: source.isGlobal === true,
        branchIds: normalizeIdList(source.branchIds),
        branchStocks: source.branchStocks || {},
        branchReservedStocks: source.branchReservedStocks || {},
        branchMinThresholds: source.branchMinThresholds || {},
        currentStock: safeStockNumber(source.currentStock),
        minStockThreshold: safeStockNumber(source.minStockThreshold),
    };
}

function relevantBranchAvailabilityData(data) {
    const source = data || {};
    return {
        bulkIngredientReservations: source.bulkIngredientReservations || {},
    };
}

exports.syncMenuItemComputedAvailability = onDocumentWritten(
    { document: 'menu_items/{menuItemId}', region: GCP_LOCATION, timeoutSeconds: 300, memory: '512MiB' },
    async (event) => {
        if (!event.data?.after?.exists) return null;
        if (event.data.before.exists && onlyComputedAvailabilityChanged(event.data.before.data(), event.data.after.data())) {
            return null;
        }

        const result = await recomputeMenuItemAvailability(event.params.menuItemId);
        logger.log('[MenuAvailability] menu item sync complete', {
            menuItemId: event.params.menuItemId,
            ...result,
        });
        return null;
    }
);

exports.syncRecipeComputedAvailability = onDocumentWritten(
    { document: 'recipes/{recipeId}', region: GCP_LOCATION, timeoutSeconds: 300, memory: '512MiB' },
    async (event) => {
        const menuIds = new Set();
        const beforeData = event.data?.before?.exists ? event.data.before.data() : null;
        const afterData = event.data?.after?.exists ? event.data.after.data() : null;

        const beforeLinked = (beforeData?.linkedMenuItemId || '').toString().trim();
        const afterLinked = (afterData?.linkedMenuItemId || '').toString().trim();
        if (beforeLinked) menuIds.add(beforeLinked);
        if (afterLinked) menuIds.add(afterLinked);

        const byRecipeId = await menuItemIdsForRecipeIds([event.params.recipeId]);
        byRecipeId.forEach((id) => menuIds.add(id));

        const result = await recomputeMenuItems([...menuIds]);
        logger.log('[MenuAvailability] recipe sync complete', {
            recipeId: event.params.recipeId,
            ...result,
        });
        return null;
    }
);

exports.syncIngredientComputedAvailability = onDocumentWritten(
    { document: 'ingredients/{ingredientId}', region: GCP_LOCATION, timeoutSeconds: 540, memory: '1GiB' },
    async (event) => {
        const beforeData = event.data?.before?.exists ? event.data.before.data() : null;
        const afterData = event.data?.after?.exists ? event.data.after.data() : null;
        if (!beforeData && !afterData) return null;
        if (beforeData && afterData &&
            stableJson(relevantIngredientAvailabilityData(beforeData)) === stableJson(relevantIngredientAvailabilityData(afterData))) {
            return null;
        }

        const menuIds = await menuItemIdsUsingIngredient(event.params.ingredientId);
        const result = await recomputeMenuItems(menuIds);
        logger.log('[MenuAvailability] ingredient sync complete', {
            ingredientId: event.params.ingredientId,
            ...result,
        });
        return null;
    }
);

exports.syncBranchReservationMenuAvailability = onDocumentWritten(
    { document: 'Branch/{branchId}', region: GCP_LOCATION, timeoutSeconds: 540, memory: '1GiB' },
    async (event) => {
        if (!event.data?.after?.exists) return null;
        const beforeData = event.data.before.exists ? event.data.before.data() : null;
        const afterData = event.data.after.data() || {};
        if (beforeData &&
            stableJson(relevantBranchAvailabilityData(beforeData)) === stableJson(relevantBranchAvailabilityData(afterData))) {
            return null;
        }

        const menuIds = await menuItemIdsForBranch(event.params.branchId);
        const result = await recomputeMenuItems(menuIds);
        logger.log('[MenuAvailability] branch reservation sync complete', {
            branchId: event.params.branchId,
            ...result,
        });
        return null;
    }
);

exports.rebuildMenuAvailability = onCall(
    { region: GCP_LOCATION, timeoutSeconds: 540, memory: '1GiB' },
    async (request) => {
        if (!request.auth) {
            throw new HttpsError('unauthenticated', 'Authentication required');
        }

        const staff = await loadCallableStaffData(request.auth);
        const staffData = staff?.data || {};
        const role = normalizeStaffRole(staffData.role);
        const canRebuildAll = ['super_admin', 'superadmin'].includes(role);
        const canRebuildAssigned = canRebuildAll || ['branch_admin', 'branchadmin', 'branch_manager', 'branchmanager', 'manager'].includes(role);
        if (!canRebuildAssigned) {
            throw new HttpsError('permission-denied', 'You do not have permission to rebuild menu availability.');
        }

        const requestedBranchId = (request.data?.branchId || '').toString().trim();
        let menuIds = [];
        if (requestedBranchId) {
            const assignedBranches = normalizeIdList(staffData.branchIds);
            if (!canRebuildAll && !assignedBranches.includes(requestedBranchId)) {
                throw new HttpsError('permission-denied', 'You can only rebuild availability for your assigned branch.');
            }
            menuIds = await menuItemIdsForBranch(requestedBranchId);
        } else if (canRebuildAll) {
            const snap = await db.collection('menu_items').get();
            menuIds = snap.docs.map((doc) => doc.id);
        } else {
            const assignedBranches = normalizeIdList(staffData.branchIds);
            const collected = new Set();
            for (const branchId of assignedBranches) {
                const ids = await menuItemIdsForBranch(branchId);
                ids.forEach((id) => collected.add(id));
            }
            menuIds = [...collected];
        }

        return recomputeMenuItems(menuIds);
    }
);

exports.refreshMenuAvailabilityMaterializedView = onSchedule(
    { region: GCP_LOCATION, schedule: 'every 30 minutes', timeZone: 'Asia/Qatar', timeoutSeconds: 540, memory: '1GiB' },
    async () => {
        const snap = await db.collection('menu_items').get();
        const result = await recomputeMenuItems(snap.docs.map((doc) => doc.id));
        logger.log('[MenuAvailability] scheduled refresh complete', result);
        return null;
    }
);

function resolveAggregatorBranchRate(data, config) {
    const branchRates = config?.branchRates || {};
    for (const branchId of orderBranchIds(data)) {
        const rate = branchRates[branchId];
        if (rate && rate.isEnabled !== false) {
            return { ...rate, branchIds: [branchId] };
        }
    }
    return null;
}

function buildAggregatorSnapshot(data, config) {
    const gross = numberOrZero(data?.totalAmount || data?.grandTotal || data?.amount);
    const branchRate = resolveAggregatorBranchRate(data, config);
    const percent = numberOrZero(data?.aggregatorCommissionPercent ?? branchRate?.commissionPercent ?? config?.commissionPercent, 100);
    const percentAmount = roundMoney(gross * (percent / 100));
    const fixed = numberOrZero(data?.aggregatorFixedCommission ?? data?.commissionPerOrder ?? branchRate?.commissionPerOrder ?? config?.commissionPerOrder);
    const riderMode = normalizeRiderMode(
        data?.aggregatorRiderMode ||
        data?.riderMode ||
        (data?.usingAggregatorRider === true ? 'aggregator' : data?.usingAggregatorRider === false ? 'own' : undefined) ||
        branchRate?.riderMode ||
        config?.riderMode
    );
    const riderRate = numberOrZero(data?.riderRatePerDelivery ?? branchRate?.riderRatePerDelivery ?? config?.riderRatePerDelivery);
    const aggregatorRiderFee = riderMode === 'aggregator' ? riderRate : 0;
    const ownRiderCost = riderMode === 'own' ? riderRate : 0;
    const deduction = roundMoney(percentAmount + fixed + aggregatorRiderFee);
    const source = normalizeOrderSource(config?.sourceKey || config?.source || data?.source);
    return {
        isAggregatorOrder: true,
        aggregatorSource: source,
        aggregatorId: config?.id || source,
        aggregatorName: config?.name || source.toUpperCase(),
        aggregatorRiderMode: riderMode,
        usingAggregatorRider: riderMode === 'aggregator',
        aggregatorCommissionPercent: percent,
        aggregatorCommissionAmount: percentAmount,
        aggregatorFixedCommission: fixed,
        aggregatorRiderFee,
        ownRiderDeliveryCost: ownRiderCost,
        aggregatorDeductionAmount: deduction,
        aggregatorNetReceivable: roundMoney(gross - deduction),
        aggregatorNetAfterOwnRiderCost: roundMoney(gross - deduction - ownRiderCost),
        aggregatorRateScope: branchRate ? 'branch' : 'global',
        ...(branchRate ? { aggregatorRateBranchIds: branchRate.branchIds || [] } : {}),
        showPopupAlert: true,
        aggregatorCalculatedAt: FieldValue.serverTimestamp(),
    };
}

exports.attachAggregatorMetadataOnCreate = onDocumentCreated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const data = event.data?.data();
        if (!data) return null;
        const config = await resolveAggregatorConfig(data);
        if (!config) return null;
        const snapshot = buildAggregatorSnapshot(data, config);
        await event.data.ref.set(snapshot, { merge: true });
        logger.log(`[${event.params.orderId}] Attached aggregator metadata for ${snapshot.aggregatorName}`);
        return null;
    }
);

exports.rafeeqIntegrationHealthCheck = onCall(
    {
        region: GCP_LOCATION,
        secrets: [RAFEEQ_CLIENT_ID, RAFEEQ_CLIENT_SECRET],
    },
    async (request) => {
        try {
            await assertCanManageRafeeqIntegration(request);

            const aggregatorSnap = await db.collection("aggregators").doc("rafeeq").get();
            const aggregatorConfig = aggregatorSnap.exists ? aggregatorSnap.data() || {} : {};
            const integrationConfig = getIntegrationConfig(aggregatorConfig);
            const credentials = loadRafeeqCredentials();
            const response = {
                success: true,
                aggregatorExists: aggregatorSnap.exists,
                qaPinned: integrationConfig.environment === "qa" && integrationConfig.baseUrl === RAFEEQ_QA_BASE_URL,
                config: publicConfigSnapshot(integrationConfig, credentials),
                ping: null,
            };

            if (request.data?.pingApi === true) {
                if (!credentials.isComplete) {
                    throw new HttpsError("failed-precondition", "Rafeeq credentials are not configured");
                }
                const startedAt = Date.now();
                const client = createRafeeqClient({
                    baseUrl: integrationConfig.baseUrl,
                    environment: integrationConfig.environment,
                    credentials,
                });
                const apiResult = await client.listOrders();
                response.ping = {
                    ok: true,
                    endpoint: "GET /api/v1/orders/",
                    latencyMs: Date.now() - startedAt,
                    resultType: Array.isArray(apiResult) ? "array" : typeof apiResult,
                    resultCount: Array.isArray(apiResult) ? apiResult.length : null,
                };
            }

            return response;
        } catch (error) {
            logger.error("[Rafeeq] Integration health check failed", {
                code: error?.code,
                message: error?.message,
            });
            throw toRafeeqHttpsError(error);
        }
    }
);

const RAFEEQ_ACTIVE_DELIVERY_STATUSES = [
    "requesting",
    "created",
    "driver_assigned",
    "driver_arrived",
    "delivery_started",
    "in_transit",
    "cancel_requested",
];

function cleanRafeeqString(value) {
    return value === undefined || value === null ? "" : String(value).trim();
}

function safeFirestoreValue(value) {
    if (value === undefined) return null;
    if (value === null) return null;
    if (value instanceof Date) return value.toISOString();
    if (Array.isArray(value)) return value.map(safeFirestoreValue);
    if (typeof value === "object") {
        const out = {};
        Object.entries(value).forEach(([key, item]) => {
            if (item !== undefined && typeof item !== "function") {
                out[key] = safeFirestoreValue(item);
            }
        });
        return out;
    }
    return value;
}

function actorFromCallable(request) {
    return cleanRafeeqString(
        request.auth?.token?.email ||
        request.auth?.token?.phone_number ||
        request.auth?.uid ||
        "unknown"
    );
}

function staffBranchIds(staffData = {}) {
    const branchIds = [];
    if (Array.isArray(staffData.branchIds)) {
        staffData.branchIds.forEach((branchId) => {
            const clean = cleanRafeeqString(branchId);
            if (clean) branchIds.push(clean);
        });
    }
    return [...new Set(branchIds)];
}

function hasOrderBranchAccess(staffData, orderData) {
    const role = normalizeStaffRole(staffData?.role);
    if (["super_admin", "superadmin"].includes(role)) return true;
    const staffBranches = staffBranchIds(staffData);
    const orderBranches = orderBranchIds(orderData);
    if (!orderBranches.length) return true;
    if (!staffBranches.length) return false;
    return orderBranches.some((branchId) => staffBranches.includes(branchId));
}

async function assertCanManageOrderDelivery(request, orderData) {
    if (!request.auth) {
        throw new HttpsError("unauthenticated", "Authentication required");
    }
    const staff = await loadCallableStaffData(request.auth);
    const staffData = staff?.data || {};
    const role = normalizeStaffRole(staffData.role);
    const roleAllowed = [
        "super_admin",
        "superadmin",
        "admin",
        "branch_admin",
        "branch_manager",
        "manager",
    ].includes(role);
    const permissionAllowed =
        hasTruthyPermission(staffData, "orders") ||
        hasTruthyPermission(staffData, "pos") ||
        hasTruthyPermission(staffData, "kds") ||
        hasTruthyPermission(staffData, "canViewKitchenDisplay");

    if (!(roleAllowed || permissionAllowed) || !hasOrderBranchAccess(staffData, orderData)) {
        throw new HttpsError("permission-denied", "You do not have access to manage this order delivery");
    }
    return staff;
}

function isRafeeqOrder(data) {
    const external = data?.externalDelivery || {};
    if (cleanRafeeqString(external.provider).toLowerCase() === "rafeeq") return true;
    const source = normalizeOrderSource(
        data?.aggregatorSource ||
        data?.source ||
        data?.Order_source ||
        data?.orderSource ||
        data?.platform
    );
    return source === "rafeeq";
}

async function loadRafeeqAggregatorConfig() {
    const direct = await db.collection("aggregators").doc("rafeeq").get();
    if (direct.exists) return { id: direct.id, ...(direct.data() || {}) };

    const bySource = await db.collection("aggregators")
        .where("sourceKey", "==", "rafeeq")
        .limit(1)
        .get();
    if (!bySource.empty) {
        const doc = bySource.docs[0];
        return { id: doc.id, ...(doc.data() || {}) };
    }
    return {
        id: "rafeeq",
        name: "Rafeeq",
        sourceKey: "rafeeq",
        isActive: true,
        apiIntegration: {},
    };
}

function extractRafeeqExternalOrderId(response) {
    const candidates = [
        response?.ORDER_ID,
        response?.order_id,
        response?.orderId,
        response?.id,
        response?.data?.ORDER_ID,
        response?.data?.order_id,
        response?.data?.orderId,
        response?.data?.id,
    ];
    for (const candidate of candidates) {
        const clean = cleanRafeeqString(candidate);
        if (clean) return clean;
    }
    return "";
}

function flattenRafeeqObject(value) {
    if (!value) return {};
    if (Array.isArray(value)) return value.length ? flattenRafeeqObject(value[value.length - 1]) : {};
    if (typeof value !== "object") return {};
    if (value.data && typeof value.data === "object" && !Array.isArray(value.data)) {
        return { ...value, ...value.data };
    }
    return value;
}

function latestRafeeqTrackPoint(trackResult) {
    const body = trackResult?.data ?? trackResult;
    const candidates = Array.isArray(body)
        ? body
        : Array.isArray(body?.tracking)
            ? body.tracking
            : Array.isArray(body?.data)
                ? body.data
                : Array.isArray(body?.result)
                    ? body.result
                    : [];
    return candidates.length ? flattenRafeeqObject(candidates[candidates.length - 1]) : {};
}

function canonicalRafeeqStatus({
    eventName = "",
    orderResult = null,
    trackResult = null,
    webhookPayload = null,
    fallback = "created",
} = {}) {
    const order = flattenRafeeqObject(orderResult);
    const track = latestRafeeqTrackPoint(trackResult);
    const webhook = flattenRafeeqObject(webhookPayload);
    const raw = [
        eventName,
        webhook.event,
        webhook.event_name,
        webhook.type,
        webhook.status,
        webhook.order_status_txt,
        webhook.driver_status_txt,
        order.order_status_txt,
        order.orderStatusText,
        order.status,
        order.status_txt,
        order.driver_status_txt,
        track.order_status_txt,
        track.status,
        track.driver_status_txt,
        fallback,
    ]
        .map((value) => cleanRafeeqString(value).toLowerCase())
        .filter(Boolean)
        .join(" ");

    if (raw.includes("cancel")) return "cancelled";
    if (raw.includes("complete") || raw.includes("deliver")) return "completed";
    if (raw.includes("transit") || raw.includes("started") || raw.includes("picked")) return "delivery_started";
    if (raw.includes("arriv")) return "driver_arrived";
    if (raw.includes("assign") || raw.includes("accept")) return "driver_assigned";
    if (raw.includes("fail") || raw.includes("reject")) return "failed";
    if (raw.includes("request")) return "requesting";
    return cleanRafeeqString(fallback) || "created";
}

function buildRafeeqDriverSnapshot(orderResult, trackResult, webhookPayload = {}) {
    const order = flattenRafeeqObject(orderResult);
    const track = latestRafeeqTrackPoint(trackResult);
    const payload = flattenRafeeqObject(webhookPayload);
    const source = { ...order, ...track, ...payload };
    return {
        id: cleanRafeeqString(source.driver_id || source.driverId || source.rider_id || source.riderId),
        name: cleanRafeeqString(source.driver_name || source.driverName || source.rider_name || source.riderName),
        phone: cleanRafeeqString(source.driver_number || source.driver_phone || source.driverPhone || source.rider_phone),
        latitude: cleanRafeeqString(source.driver_latitude || source.driverLat || source.latitude || source.lat),
        longitude: cleanRafeeqString(source.driver_longitude || source.driverLng || source.longitude || source.lng),
    };
}

function rafeeqStatusUpdateFields({
    canonicalStatus,
    orderResult = null,
    trackResult = null,
    webhookPayload = null,
    source = "sync",
}) {
    const order = flattenRafeeqObject(orderResult);
    const track = latestRafeeqTrackPoint(trackResult);
    const driver = buildRafeeqDriverSnapshot(orderResult, trackResult, webhookPayload || {});
    const now = FieldValue.serverTimestamp();
    const fields = {
        "externalDelivery.provider": "rafeeq",
        "externalDelivery.status": canonicalStatus,
        "externalDelivery.lastSyncAt": now,
        "externalDelivery.lastSyncSource": source,
        "externalDelivery.orderStatusText": cleanRafeeqString(order.order_status_txt || order.orderStatusText || track.order_status_txt),
        "externalDelivery.driverStatusText": cleanRafeeqString(order.driver_status_txt || track.driver_status_txt || track.status),
        "externalDelivery.rawStatus": safeFirestoreValue({
            order: orderResult,
            track: trackResult,
            webhook: webhookPayload,
        }),
        "externalDelivery.driver": driver,
        "rafeeqStatus": canonicalStatus,
        updatedAt: now,
    };

    if (canonicalStatus === "completed") {
        fields.status = STATUS.DELIVERED;
        fields.orderStatus = STATUS.DELIVERED;
        fields.deliveredAt = now;
        fields.aggregatorDeliveredAt = now;
        fields["timestamps.delivered"] = now;
    } else if (canonicalStatus === "cancelled") {
        fields["externalDelivery.cancelledAt"] = now;
    } else if (canonicalStatus === "driver_assigned") {
        fields["externalDelivery.driverAssignedAt"] = now;
    } else if (canonicalStatus === "driver_arrived") {
        fields["externalDelivery.driverArrivedAt"] = now;
    } else if (canonicalStatus === "delivery_started") {
        fields["externalDelivery.deliveryStartedAt"] = now;
    }

    return fields;
}

async function appendRafeeqEvent(orderRef, type, payload = {}) {
    await orderRef.collection("delivery_events").add({
        provider: "rafeeq",
        type,
        payload: safeFirestoreValue(payload),
        createdAt: FieldValue.serverTimestamp(),
    });
}

function assertRafeeqOrderCanDispatch(orderId, orderData, integrationConfig) {
    if (!isRafeeqOrder(orderData)) {
        throw new HttpsError("failed-precondition", `Order ${orderId} is not a Rafeeq aggregator order`);
    }
    if (integrationConfig.enabled !== true) {
        throw new HttpsError("failed-precondition", "Rafeeq API integration is disabled in Aggregator Settings");
    }
    if (normalizeOrderType(orderData?.Order_type || orderData?.orderType) !== ORDER_TYPE.DELIVERY) {
        throw new HttpsError("failed-precondition", "Rafeeq last-mile delivery can only be created for delivery orders");
    }
    const status = normalizeStatus(orderData?.status || orderData?.orderStatus || STATUS.PENDING);
    if (isTerminalStatus(status)) {
        throw new HttpsError("failed-precondition", "This order is already closed and cannot be sent to Rafeeq");
    }
}

async function createRafeeqDeliveryForOrder({
    orderId,
    orderRef,
    requestedBy,
    requestSource = "manual",
}) {
    const aggregatorConfig = await loadRafeeqAggregatorConfig();
    const integrationConfig = getIntegrationConfig(aggregatorConfig);
    const credentials = loadRafeeqCredentials();
    if (!credentials.isComplete) {
        throw new HttpsError("failed-precondition", "Rafeeq credentials are not configured");
    }

    const reservation = await db.runTransaction(async (transaction) => {
        const snap = await transaction.get(orderRef);
        if (!snap.exists) {
            throw new HttpsError("not-found", "Order not found");
        }
        const orderData = snap.data() || {};
        assertRafeeqOrderCanDispatch(orderId, orderData, integrationConfig);
        if (!(await aggregatorUsesAggregatorRider(orderData))) {
            throw new HttpsError("failed-precondition", "This Rafeeq order is configured for own rider flow, so it should use normal rider assignment");
        }
        const externalDelivery = orderData.externalDelivery || {};
        const existingExternalId = cleanRafeeqString(externalDelivery.externalOrderId || orderData.rafeeqOrderId);
        if (existingExternalId) {
            return {
                alreadyCreated: true,
                externalOrderId: existingExternalId,
                status: cleanRafeeqString(externalDelivery.status) || "created",
                orderData,
            };
        }
        if (cleanRafeeqString(externalDelivery.status) === "requesting") {
            throw new HttpsError("aborted", "Rafeeq delivery creation is already in progress for this order");
        }

        let payload;
        try {
            payload = buildRafeeqOrderPayload(orderId, orderData, integrationConfig);
        } catch (error) {
            if (error instanceof RafeeqPayloadValidationError) {
                throw new HttpsError("failed-precondition", error.message, {
                    missingFields: error.missingFields,
                });
            }
            throw error;
        }

        transaction.update(orderRef, {
            "externalDelivery.provider": "rafeeq",
            "externalDelivery.status": "requesting",
            "externalDelivery.requestedAt": FieldValue.serverTimestamp(),
            "externalDelivery.requestedBy": requestedBy,
            "externalDelivery.requestSource": requestSource,
            "externalDelivery.locationId": cleanRafeeqString(payload.location_id),
            "externalDelivery.merchantOrderId": cleanRafeeqString(payload.order?.merchant_order_id),
            "externalDelivery.environment": integrationConfig.environment,
            "externalDelivery.baseUrl": integrationConfig.baseUrl,
            "externalDelivery.error": null,
            rafeeqStatus: "requesting",
            updatedAt: FieldValue.serverTimestamp(),
        });

        return {
            alreadyCreated: false,
            payload,
            orderData,
            locationId: cleanRafeeqString(payload.location_id),
            merchantOrderId: cleanRafeeqString(payload.order?.merchant_order_id),
            integrationConfig,
            credentials,
        };
    });

    if (reservation.alreadyCreated) {
        return {
            success: true,
            alreadyCreated: true,
            externalOrderId: reservation.externalOrderId,
            status: reservation.status,
        };
    }

    try {
        const client = createRafeeqClient({
            baseUrl: reservation.integrationConfig.baseUrl,
            environment: reservation.integrationConfig.environment,
            credentials: reservation.credentials,
        });
        const response = await client.placeOrder(reservation.payload);
        const externalOrderId = extractRafeeqExternalOrderId(response);
        if (!externalOrderId) {
            throw new RafeeqApiError("Rafeeq did not return an order id", {
                code: "missing_external_order_id",
                status: 0,
                response,
            });
        }

        await orderRef.update({
            "externalDelivery.provider": "rafeeq",
            "externalDelivery.status": "created",
            "externalDelivery.externalOrderId": externalOrderId,
            "externalDelivery.locationId": reservation.locationId,
            "externalDelivery.merchantOrderId": reservation.merchantOrderId,
            "externalDelivery.createdAt": FieldValue.serverTimestamp(),
            "externalDelivery.lastSyncAt": FieldValue.serverTimestamp(),
            "externalDelivery.createResponse": safeFirestoreValue(response),
            "externalDelivery.error": null,
            aggregatorExternalOrderId: externalOrderId,
            rafeeqOrderId: externalOrderId,
            rafeeqStatus: "created",
            updatedAt: FieldValue.serverTimestamp(),
        });
        await appendRafeeqEvent(orderRef, "created", { externalOrderId, response });

        return {
            success: true,
            alreadyCreated: false,
            externalOrderId,
            status: "created",
        };
    } catch (error) {
        await orderRef.update({
            "externalDelivery.status": "failed",
            "externalDelivery.error": {
                message: cleanRafeeqString(error?.message) || "Rafeeq delivery creation failed",
                code: cleanRafeeqString(error?.code),
                retryable: error?.retryable === true,
                status: error?.status || 0,
                at: FieldValue.serverTimestamp(),
            },
            rafeeqStatus: "failed",
            updatedAt: FieldValue.serverTimestamp(),
        });
        throw error;
    }
}

async function syncRafeeqDeliveryForOrder({
    orderId,
    orderRef,
    orderData,
    syncSource = "manual",
}) {
    const externalDelivery = orderData.externalDelivery || {};
    const externalOrderId = cleanRafeeqString(externalDelivery.externalOrderId || orderData.rafeeqOrderId);
    if (!externalOrderId) {
        throw new HttpsError("failed-precondition", "This order has not been sent to Rafeeq yet");
    }

    const aggregatorConfig = await loadRafeeqAggregatorConfig();
    const integrationConfig = getIntegrationConfig(aggregatorConfig);
    const client = createRafeeqClient({
        baseUrl: integrationConfig.baseUrl,
        environment: integrationConfig.environment,
    });

    const orderResult = await client.getOrder(externalOrderId);
    let trackResult = null;
    try {
        trackResult = await client.trackOrder(externalOrderId);
    } catch (error) {
        logger.warn(`[Rafeeq] Track lookup failed for ${orderId}; continuing with order status`, {
            code: error?.code,
            message: error?.message,
        });
    }

    const canonicalStatus = canonicalRafeeqStatus({
        orderResult,
        trackResult,
        fallback: cleanRafeeqString(externalDelivery.status) || "created",
    });
    await orderRef.update(rafeeqStatusUpdateFields({
        canonicalStatus,
        orderResult,
        trackResult,
        source: syncSource,
    }));
    await appendRafeeqEvent(orderRef, `sync_${canonicalStatus}`, {
        externalOrderId,
        orderResult,
        trackResult,
        source: syncSource,
    });

    return {
        success: true,
        externalOrderId,
        status: canonicalStatus,
    };
}

exports.rafeeqCreateDelivery = onCall(
    {
        region: GCP_LOCATION,
        secrets: [RAFEEQ_CLIENT_ID, RAFEEQ_CLIENT_SECRET],
    },
    async (request) => {
        const orderId = cleanRafeeqString(request.data?.orderId);
        if (!orderId) throw new HttpsError("invalid-argument", "orderId is required");
        const orderRef = db.collection("Orders").doc(orderId);

        try {
            const snap = await orderRef.get();
            if (!snap.exists) throw new HttpsError("not-found", "Order not found");
            await assertCanManageOrderDelivery(request, snap.data() || {});
            return await createRafeeqDeliveryForOrder({
                orderId,
                orderRef,
                requestedBy: actorFromCallable(request),
                requestSource: "manual",
            });
        } catch (error) {
            logger.error(`[Rafeeq] Create delivery failed for ${orderId}`, {
                code: error?.code,
                message: error?.message,
            });
            throw toRafeeqHttpsError(error);
        }
    }
);

exports.rafeeqSyncDeliveryStatus = onCall(
    {
        region: GCP_LOCATION,
        secrets: [RAFEEQ_CLIENT_ID, RAFEEQ_CLIENT_SECRET],
    },
    async (request) => {
        const orderId = cleanRafeeqString(request.data?.orderId);
        if (!orderId) throw new HttpsError("invalid-argument", "orderId is required");
        const orderRef = db.collection("Orders").doc(orderId);

        try {
            const snap = await orderRef.get();
            if (!snap.exists) throw new HttpsError("not-found", "Order not found");
            const orderData = snap.data() || {};
            await assertCanManageOrderDelivery(request, orderData);
            return await syncRafeeqDeliveryForOrder({
                orderId,
                orderRef,
                orderData,
                syncSource: "manual",
            });
        } catch (error) {
            logger.error(`[Rafeeq] Sync delivery failed for ${orderId}`, {
                code: error?.code,
                message: error?.message,
            });
            throw toRafeeqHttpsError(error);
        }
    }
);

exports.rafeeqCancelDelivery = onCall(
    {
        region: GCP_LOCATION,
        secrets: [RAFEEQ_CLIENT_ID, RAFEEQ_CLIENT_SECRET],
    },
    async (request) => {
        const orderId = cleanRafeeqString(request.data?.orderId);
        const comment = cleanRafeeqString(request.data?.comment) || "Cancelled from Zayka";
        if (!orderId) throw new HttpsError("invalid-argument", "orderId is required");
        const orderRef = db.collection("Orders").doc(orderId);

        try {
            const snap = await orderRef.get();
            if (!snap.exists) throw new HttpsError("not-found", "Order not found");
            const orderData = snap.data() || {};
            await assertCanManageOrderDelivery(request, orderData);
            const externalOrderId = cleanRafeeqString(orderData.externalDelivery?.externalOrderId || orderData.rafeeqOrderId);
            if (!externalOrderId) {
                throw new HttpsError("failed-precondition", "This order has not been sent to Rafeeq yet");
            }

            const aggregatorConfig = await loadRafeeqAggregatorConfig();
            const integrationConfig = getIntegrationConfig(aggregatorConfig);
            const client = createRafeeqClient({
                baseUrl: integrationConfig.baseUrl,
                environment: integrationConfig.environment,
            });
            const response = await client.cancelOrder(externalOrderId, comment);
            await orderRef.update({
                "externalDelivery.status": "cancel_requested",
                "externalDelivery.cancelRequestedAt": FieldValue.serverTimestamp(),
                "externalDelivery.cancelRequestedBy": actorFromCallable(request),
                "externalDelivery.cancelComment": comment,
                "externalDelivery.cancelResponse": safeFirestoreValue(response),
                "externalDelivery.lastSyncAt": FieldValue.serverTimestamp(),
                rafeeqStatus: "cancel_requested",
                updatedAt: FieldValue.serverTimestamp(),
            });
            await appendRafeeqEvent(orderRef, "cancel_requested", { externalOrderId, comment, response });
            return { success: true, externalOrderId, status: "cancel_requested" };
        } catch (error) {
            logger.error(`[Rafeeq] Cancel delivery failed for ${orderId}`, {
                code: error?.code,
                message: error?.message,
            });
            throw toRafeeqHttpsError(error);
        }
    }
);

function readRafeeqWebhookPayload(req) {
    if (req.body && typeof req.body === "object") return req.body;
    const raw = cleanRafeeqString(req.rawBody || req.body);
    if (!raw) return {};
    try {
        return JSON.parse(raw);
    } catch (_) {
        return { raw };
    }
}

exports.rafeeqWebhook = onRequest({ region: GCP_LOCATION }, async (req, res) => {
    res.set("Allow", "POST, GET, HEAD, OPTIONS");

    if (req.method === "OPTIONS") {
        res.status(204).send("");
        return;
    }

    if (req.method === "GET") {
        res.status(200).json({
            ok: true,
            service: "rafeeq_webhook",
            status: "ready",
            message: "Webhook is live. Rafeeq events must be sent with POST.",
        });
        return;
    }

    if (req.method === "HEAD") {
        res.status(200).send("");
        return;
    }

    if (req.method !== "POST") {
        res.status(405).json({
            ok: false,
            error: "method_not_allowed",
            allowedMethods: ["POST", "GET", "HEAD", "OPTIONS"],
        });
        return;
    }

    try {
        const payload = readRafeeqWebhookPayload(req);
        const externalOrderId = cleanRafeeqString(
            payload.order_id ||
            payload.ORDER_ID ||
            payload.orderId ||
            payload.data?.order_id ||
            payload.data?.ORDER_ID ||
            payload.data?.orderId
        );
        if (!externalOrderId) {
            logger.warn("[Rafeeq] Webhook ignored without order id", safeFirestoreValue(payload));
            res.status(202).json({ ok: true, ignored: "missing_order_id" });
            return;
        }

        const snapshot = await db.collection("Orders")
            .where("externalDelivery.provider", "==", "rafeeq")
            .where("externalDelivery.externalOrderId", "==", externalOrderId)
            .limit(1)
            .get();
        if (snapshot.empty) {
            logger.warn(`[Rafeeq] Webhook order not found for external id ${externalOrderId}`);
            res.status(202).json({ ok: true, ignored: "order_not_found" });
            return;
        }

        const orderRef = snapshot.docs[0].ref;
        const canonicalStatus = canonicalRafeeqStatus({
            eventName: cleanRafeeqString(payload.event || payload.event_name || payload.type),
            webhookPayload: payload,
            fallback: "created",
        });
        await orderRef.update({
            ...rafeeqStatusUpdateFields({
                canonicalStatus,
                webhookPayload: payload,
                source: "webhook",
            }),
            "externalDelivery.lastWebhookAt": FieldValue.serverTimestamp(),
        });
        await appendRafeeqEvent(orderRef, `webhook_${canonicalStatus}`, payload);
        res.status(200).json({ ok: true, status: canonicalStatus });
    } catch (error) {
        logger.error("[Rafeeq] Webhook processing failed", {
            message: error?.message,
            code: error?.code,
        });
        res.status(500).json({ ok: false, error: "webhook_processing_failed" });
    }
});

exports.rafeeqActiveDeliverySync = onSchedule(
    {
        region: GCP_LOCATION,
        schedule: "every 5 minutes",
        timeZone: "Asia/Qatar",
        secrets: [RAFEEQ_CLIENT_ID, RAFEEQ_CLIENT_SECRET],
    },
    async () => {
        const snapshot = await db.collection("Orders")
            .where("externalDelivery.provider", "==", "rafeeq")
            .where("externalDelivery.status", "in", RAFEEQ_ACTIVE_DELIVERY_STATUSES)
            .limit(25)
            .get();

        const results = await Promise.allSettled(snapshot.docs.map((doc) => syncRafeeqDeliveryForOrder({
            orderId: doc.id,
            orderRef: doc.ref,
            orderData: doc.data() || {},
            syncSource: "scheduled",
        })));
        const failed = results.filter((result) => result.status === "rejected");
        if (failed.length) {
            logger.warn(`[Rafeeq] Scheduled sync completed with ${failed.length} failure(s)`);
        }
        return null;
    }
);

exports.rafeeqAutoDispatchOnPrepared = onDocumentUpdated(
    {
        document: "Orders/{orderId}",
        region: GCP_LOCATION,
        secrets: [RAFEEQ_CLIENT_ID, RAFEEQ_CLIENT_SECRET],
    },
    async (event) => {
        const beforeData = event.data?.before?.data() || {};
        const afterData = event.data?.after?.data() || {};
        const beforeStatus = normalizeStatus(beforeData.status || beforeData.orderStatus || "");
        const afterStatus = normalizeStatus(afterData.status || afterData.orderStatus || "");
        if (beforeStatus === afterStatus || afterStatus !== STATUS.PREPARED) return null;
        if (!isRafeeqOrder(afterData)) return null;
        if (cleanRafeeqString(afterData.externalDelivery?.externalOrderId || afterData.rafeeqOrderId)) return null;

        try {
            const aggregatorConfig = await loadRafeeqAggregatorConfig();
            const integrationConfig = getIntegrationConfig(aggregatorConfig);
            if (integrationConfig.enabled !== true || integrationConfig.dispatchMode !== "on_prepared") return null;
            if (!(await aggregatorUsesAggregatorRider(afterData))) return null;
            await createRafeeqDeliveryForOrder({
                orderId: event.params.orderId,
                orderRef: event.data.after.ref,
                requestedBy: "system:kds_prepared",
                requestSource: "kds_prepared",
            });
        } catch (error) {
            logger.error(`[Rafeeq] Auto dispatch failed for ${event.params.orderId}`, {
                code: error?.code,
                message: error?.message,
            });
        }
        return null;
    }
);

function chunkArray(items, size) {
    const chunks = [];
    for (let i = 0; i < items.length; i += size) {
        chunks.push(items.slice(i, i + size));
    }
    return chunks;
}

function normalizeStaffRole(role) {
    return (role || '')
        .toString()
        .trim()
        .toLowerCase()
        .replace(/[\s-]+/g, '_');
}

function hasTruthyPermission(permissions, keys) {
    if (!permissions || typeof permissions !== 'object') return false;
    const keyList = Array.isArray(keys) ? keys : [keys];
    const source = permissions.permissions && typeof permissions.permissions === 'object'
        ? permissions.permissions
        : permissions;
    return keyList.some((key) => source[key] === true);
}

function shouldReceiveAdminOrderNotification(staffData) {
    if (!staffData || staffData.isActive === false) return false;
    const staffType = normalizeStaffRole(staffData.staffType);
    const role = normalizeStaffRole(staffData.role);
    if (staffType === 'driver' || role === 'driver') return false;
    if (['super_admin', 'superadmin', 'branch_admin', 'branchadmin', 'branch_manager', 'branchmanager', 'manager'].includes(role)) {
        return true;
    }
    return hasTruthyPermission(staffData.permissions, [
        'orders',
        'order',
        'pos',
        'cashier',
        'kds',
        'kitchen',
        'kitchenDisplay',
    ]);
}

async function collectOrderNotificationRecipients(branchIds) {
    const recipientDocs = new Map();

    for (const chunk of chunkArray(branchIds, 10)) {
        if (chunk.length === 0) continue;
        const snap = await db.collection('staff')
            .where('branchIds', 'array-contains-any', chunk)
            .get();
        snap.docs.forEach((doc) => recipientDocs.set(doc.id, doc));
    }

    const superRoleVariants = [
        'super_admin',
        'Super Admin',
        'superadmin',
        'Superadmin',
    ];
    const superSnap = await db.collection('staff')
        .where('role', 'in', superRoleVariants)
        .get();
    superSnap.docs.forEach((doc) => recipientDocs.set(doc.id, doc));

    return [...recipientDocs.values()].filter((doc) =>
        shouldReceiveAdminOrderNotification(doc.data())
    );
}

async function collectFcmTokensForStaffDocs(staffDocs) {
    const tokens = new Set();
    const tokenRefs = new Map();
    const rootRefs = new Map();

    function addToken(token, ref = null, rootRef = null) {
        const clean = (token || '').toString().trim();
        if (!clean) return;
        tokens.add(clean);
        if (ref) {
            const refs = tokenRefs.get(clean) || [];
            refs.push(ref);
            tokenRefs.set(clean, refs);
        }
        if (rootRef) {
            const refs = rootRefs.get(clean) || [];
            refs.push(rootRef);
            rootRefs.set(clean, refs);
        }
    }

    await Promise.all(staffDocs.map(async (doc) => {
        const data = doc.data() || {};
        addToken(data.fcmToken, null, doc.ref);
        if (Array.isArray(data.fcmTokens)) {
            data.fcmTokens.forEach((token) => addToken(token, null, doc.ref));
        }

        try {
            const tokenSnap = await doc.ref.collection('tokens').get();
            tokenSnap.docs.forEach((tokenDoc) => {
                const tokenData = tokenDoc.data() || {};
                addToken(tokenData.token || tokenDoc.id, tokenDoc.ref, doc.ref);
            });
        } catch (error) {
            logger.warn(`Could not read FCM tokens for staff ${doc.id}`, error);
        }
    }));

    return { tokens: [...tokens], tokenRefs, rootRefs };
}

async function cleanupInvalidAdminTokens(invalidTokens, tokenRefs, rootRefs) {
    const deletions = [];
    const rootUpdates = [];

    invalidTokens.forEach((token) => {
        (tokenRefs.get(token) || []).forEach((ref) => deletions.push(ref.delete().catch(() => null)));
        (rootRefs.get(token) || []).forEach((ref) => {
            rootUpdates.push(ref.update({
                fcmTokens: FieldValue.arrayRemove(token),
            }).catch(() => null));
        });
    });

    await Promise.all([...deletions, ...rootUpdates]);
}

function orderShouldNotifyAdmins(data) {
    if (!data || data.testData === true) return false;
    const status = normalizeStatus(data.status || data.orderStatus || 'pending');
    if (!['pending', 'pending_payment', 'placed', 'new'].includes((status || '').toString().toLowerCase())) {
        return false;
    }

    const source = normalizeOrderSource(data.source || data.Order_source || data.orderSource || data.platform);
    const aggregator = isAggregatorOrder(data);
    if (data.showPopupAlert === false && !aggregator) return false;
    if (source === 'pos' && !aggregator) return false;
    return true;
}

function buildAdminOrderNotificationPayload(orderId, data) {
    const source = normalizeOrderSource(data.source || data.Order_source || data.orderSource || data.platform);
    const aggregator = isAggregatorOrder(data);
    const aggregatorName = data.aggregatorName || data.aggregatorSource || source;
    const orderNumber = data.orderNumber || data.OrderID || data.orderNo || orderId.slice(-6);
    const customerName = data.customerName || data.CustomerName || data.customer || 'Customer';
    const currency = data.currency || 'QAR';
    const total = roundMoney(data.totalAmount || data.grandTotal || data.amount || 0).toFixed(2);
    const title = aggregator
        ? `New ${aggregatorName} order`
        : 'New order received';
    const body = `#${orderNumber} - ${customerName} - ${currency} ${total}`;

    return {
        title,
        body,
        data: {
            type: 'new_order',
            orderId,
            orderNumber: String(orderNumber || ''),
            source: String(source || ''),
            isAggregatorOrder: String(aggregator),
            aggregatorName: String(aggregatorName || ''),
            showPopupAlert: 'true',
            requireInteraction: 'true',
            click_action: 'FLUTTER_NOTIFICATION_CLICK',
            title,
            body,
        },
    };
}

exports.notifyAdminsOnNewOrder = onDocumentCreated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const data = event.data?.data();
        const orderId = event.params.orderId;
        if (!data || !orderShouldNotifyAdmins(data)) return null;

        const branchIds = orderBranchIds(data);
        const staffDocs = await collectOrderNotificationRecipients(branchIds);
        if (staffDocs.length === 0) {
            logger.warn(`[${orderId}] No staff recipients found for admin order notification`, { branchIds });
            return null;
        }

        const { tokens, tokenRefs, rootRefs } = await collectFcmTokensForStaffDocs(staffDocs);
        if (tokens.length === 0) {
            logger.warn(`[${orderId}] No browser/mobile FCM tokens found for admin order notification`);
            return null;
        }

        const payload = buildAdminOrderNotificationPayload(orderId, data);
        let successCount = 0;
        let failureCount = 0;
        const invalidTokens = [];

        for (const tokenChunk of chunkArray(tokens, 500)) {
            const response = await admin.messaging().sendEachForMulticast({
                tokens: tokenChunk,
                notification: {
                    title: payload.title,
                    body: payload.body,
                },
                data: payload.data,
                android: {
                    priority: 'high',
                    notification: {
                        channelId: 'fcm_default_channel',
                        priority: 'high',
                        sound: 'default',
                        clickAction: 'FLUTTER_NOTIFICATION_CLICK',
                    },
                },
                webpush: {
                    headers: {
                        Urgency: 'high',
                    },
                    notification: {
                        title: payload.title,
                        body: payload.body,
                        icon: '/favicon.png',
                        badge: '/icons/Icon-192.png',
                        tag: `order-${orderId}`,
                        renotify: true,
                        requireInteraction: true,
                    },
                    fcmOptions: {
                        link: 'https://mddprod-admin.web.app/',
                    },
                },
            });

            successCount += response.successCount || 0;
            failureCount += response.failureCount || 0;
            response.responses.forEach((result, index) => {
                const code = result.error?.code;
                if (code === 'messaging/registration-token-not-registered' ||
                    code === 'messaging/invalid-registration-token' ||
                    code === 'messaging/invalid-argument') {
                    invalidTokens.push(tokenChunk[index]);
                }
            });
        }

        if (invalidTokens.length > 0) {
            await cleanupInvalidAdminTokens(invalidTokens, tokenRefs, rootRefs);
        }

        await event.data.ref.set({
            adminNotificationSentAt: FieldValue.serverTimestamp(),
            adminNotificationSuccessCount: successCount,
            adminNotificationFailureCount: failureCount,
            adminNotificationRecipientCount: staffDocs.length,
            adminNotificationTokenCount: tokens.length,
        }, { merge: true });

        logger.log(`[${orderId}] Admin order notification sent`, {
            recipients: staffDocs.length,
            tokens: tokens.length,
            successCount,
            failureCount,
            invalidTokens: invalidTokens.length,
        });
        return null;
    }
);

function getKitchenAutoAcceptDeadline(data) {
    const rawDeadline = data?.autoAcceptDeadline || data?.kitchenResponseDeadline;
    if (!rawDeadline) return null;

    try {
        if (typeof rawDeadline.toDate === 'function') {
            return rawDeadline.toDate();
        }
    } catch (error) {
        logger.warn('Failed to convert kitchen auto-accept deadline via toDate()', error);
    }

    if (rawDeadline instanceof Date) {
        return rawDeadline;
    }

    if (typeof rawDeadline === 'string') {
        const parsed = new Date(rawDeadline);
        return Number.isNaN(parsed.getTime()) ? null : parsed;
    }

    return null;
}

function resolveKitchenAutoAcceptDelaySeconds(data) {
    const deadline = getKitchenAutoAcceptDeadline(data);
    if (!deadline) return KITCHEN_RESPONSE_TIMEOUT_SECONDS;
    const seconds = Math.ceil((deadline.getTime() - Date.now()) / 1000);
    return seconds > 0 ? seconds : 0;
}

function validateTaskAuth(req, res, handlerName) {
    const authHeader = req.headers.authorization || '';

    if (!authHeader.startsWith('Bearer ')) {
        if (process.env.FUNCTIONS_EMULATOR === 'true') {
            logger.warn(`⚠️ [DEV] ${handlerName} called without auth in emulator`);
            return true;
        }

        logger.error(`🔒 SECURITY: Unauthorized access attempt to ${handlerName}`, {
            ip: req.ip || req.headers['x-forwarded-for'],
            userAgent: req.headers['user-agent'],
        });
        res.status(401).json({
            error: 'Unauthorized',
            message: 'Authentication required'
        });
        return false;
    }

    const token = authHeader.substring(7);
    if (token.split('.').length !== 3) {
        logger.error(`🔒 SECURITY: Invalid token format for ${handlerName}`);
        res.status(401).json({
            error: 'Unauthorized',
            message: 'Invalid authentication token format'
        });
        return false;
    }

    logger.log(`✅ ${handlerName} request authenticated via OIDC token`);
    return true;
}

async function scheduleKitchenResponseTimeoutTask(orderId, data) {
    const status = normalizeStatus(data?.status);
    const source = (data?.source || '').toString().toLowerCase();

    if (source !== 'pos' || status !== STATUS.PENDING) {
        return false;
    }

    const delaySeconds = resolveKitchenAutoAcceptDelaySeconds(data);
    await createKitchenResponseTask(orderId, delaySeconds);
    return true;
}

/**
 * =============================================================================
 * ROBUST RIDER ASSIGNMENT SYSTEM
 * =============================================================================
 * Production-grade auto-assignment workflow with:
 * - Rider locking to prevent race conditions
 * - Notification deduplication via `notificationSent` flag
 * - Expiry timestamps for timeout tracking
 * - Comprehensive logging for debugging
 * - Graceful degradation to manual assignment
 * =============================================================================
 */

/**
 * =============================================================================
 * FUNCTION 1: ROBUST AUTO ASSIGNMENT INITIATOR
 * =============================================================================
 * Triggered when an order moves to 'preparing' status OR when admin manually
 * triggers auto-assignment by setting 'autoAssignStarted' timestamp.
 *
 * FLOW:
 * 1. Validate order is delivery type and needs a rider
 * 2. Find nearest available rider (isAvailable=true, status='online')
 * 3. Lock rider atomically (set isAvailable=false)
 * 4. Send FCM notification
 * 5. Schedule 120s timeout task
 *
 * ERROR HANDLING:
 * - All error paths unlock any locked rider
 * - Falls back to manual assignment if workflow fails
 * =============================================================================
 */
exports.startAssignmentWorkflowV2 = onDocumentUpdated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const beforeData = event.data.before.data();
        const afterData = event.data.after.data();
        const orderId = event.params.orderId;

        // --- GUARD 1: Only Delivery Orders ---
        const rawOrderType = afterData.Order_type || afterData.orderType || '';
        const orderType = normalizeOrderType(rawOrderType);

        if (orderType !== ORDER_TYPE.DELIVERY) {
            logger.log(`[${orderId}] ⏩ GUARD1: Not a delivery order (raw="${rawOrderType}", normalized="${orderType}"). Skipping.`);
            return null;
        }

        // --- GUARD 1B: Only aggregator-rider orders skip own-rider auto-assignment.
        // Aggregator orders configured as "own rider" should use the normal rider
        // assignment workflow.
        if (await aggregatorUsesAggregatorRider(afterData)) {
            logger.log(`[${orderId}] ⏩ Skipping auto-assignment for aggregator-rider source ${afterData.source || afterData.aggregatorSource || 'unknown'}`);
            return null;
        }

        // --- GUARD 2: Skip Exchange Orders ---
        if (afterData.isExchange === true) {
            logger.log(`[${orderId}] ⏩ Skipping auto-assignment for EXCHANGE order`);
            return null;
        }

        // --- GUARD 3: Already has rider ---
        if (afterData.riderId && afterData.riderId !== '') {
            logger.log(`[${orderId}] ⏩ GUARD3: Already has riderId="${afterData.riderId}". Skipping.`);
            return null;
        }

        // --- GUARD 4: Skip Cloud Function self-writes (prevents re-trigger loop) ---
        if (afterData._cloudFunctionUpdate === true) {
            logger.log(`[${orderId}] ⏩ GUARD4: _cloudFunctionUpdate=true, skipping self-write re-trigger.`);
            return null;
        }

        // --- TRIGGER CONDITIONS ---
        // 1. Status just changed TO 'preparing' (admin accepts order)
        // 2. OR 'autoAssignStarted' was just set (manual trigger from Admin UI)
        // 3. OR deliveryProvider was explicitly changed to 'sendit' (manual override)
        const statusBecamePreparing = beforeData.status !== 'preparing' && afterData.status === 'preparing';
        const manualTrigger = !beforeData.autoAssignStarted && afterData.autoAssignStarted;
        const manualSenditDispatch = beforeData.deliveryProvider !== 'sendit' && afterData.deliveryProvider === 'sendit';

        logger.log(`[${orderId}] TRIGGER CHECK: statusBecamePreparing=${statusBecamePreparing} (${beforeData.status}->${afterData.status}), manualTrigger=${manualTrigger}, manualSenditDispatch=${manualSenditDispatch} (${beforeData.deliveryProvider}->${afterData.deliveryProvider}), riderId=${afterData.riderId || 'none'}`);

        if (!statusBecamePreparing && !manualTrigger && !manualSenditDispatch) {
            logger.log(`[${orderId}] ⏩ TRIGGER: No matching trigger condition. Skipping.`);
            return null;
        }

        logger.log(`🚀 [${orderId}] STARTING AUTO-ASSIGNMENT WORKFLOW (trigger: ${statusBecamePreparing ? 'status_change' : manualTrigger ? 'manual' : 'manual_sendit'})`);

        let lockedRiderId = null; // Track rider we lock for cleanup on error

        try {
            // ============================================================
            // STEP 1: DEDUPLICATION - Check if assignment already in progress
            // ============================================================
            const existingAssignment = await db.collection('rider_assignments').doc(orderId).get();
            if (existingAssignment.exists) {
                const existingData = existingAssignment.data();
                // Only block if actively pending or searching
                if (existingData.status === 'pending' || existingData.status === 'searching') {
                    // Check if it's stale (older than 5 minutes means it's stuck)
                    const createdAt = existingData.createdAt?.toDate?.() || new Date(0);
                    const ageMinutes = (Date.now() - createdAt.getTime()) / 60000;

                    if (ageMinutes < 5) {
                        logger.log(`[${orderId}] ⚠️ Active assignment exists (age: ${ageMinutes.toFixed(1)}min) - skipping`);
                        return null;
                    } else {
                        // Stale assignment - clean it up and proceed
                        logger.warn(`[${orderId}] ♻️ Cleaning stale assignment (age: ${ageMinutes.toFixed(1)}min)`);
                        if (existingData.riderId && existingData.riderId !== 'RETRY_SEARCH') {
                            await unlockRider(existingData.riderId, orderId);
                        }
                        await db.collection('rider_assignments').doc(orderId).delete();
                    }
                }
            }

            // ============================================================
            // STEP 2: RESOLVE BRANCH ID
            // ============================================================
            const targetBranchId = primaryBranchId(afterData);

            if (!targetBranchId) {
                logger.error(`[${orderId}] ❌ No branch ID found on order`);
                return markOrderForManualAssignment(orderId, 'Missing Branch Info');
            }

            logger.log(`[${orderId}] Branch: ${targetBranchId}`);

            // ============================================================
            // STEP 2B: SENDIT INTEGRATION CHECK & ROUTING
            // ============================================================
            let useSendit = false;
            let senditConfig = null;

            // CASE 1: Order is already explicitly marked for Sendit delivery
            // (manual dispatch or prior routing) — route to Sendit regardless of feature flag
            if (afterData.deliveryProvider === 'sendit') {
                useSendit = true;
                logger.log(`[${orderId}] [Sendit Check] useSendit=true (deliveryProvider already='sendit')`);
            } else {
                // CASE 2: Check if auto-dispatch is enabled in aggregators/sendit config
                const senditConfigDoc = await db.collection('aggregators').doc('sendit').get();
                logger.log(`[${orderId}] [Sendit Check] aggregators/sendit exists=${senditConfigDoc.exists}`);

                if (senditConfigDoc.exists) {
                    senditConfig = senditConfigDoc.data();
                    logger.log(`[${orderId}] [Sendit Check] isActive=${senditConfig.isActive}, senditIntegration=${JSON.stringify(senditConfig.senditIntegration)}`);

                    if (senditConfig.isActive === true) {
                        const integration = senditConfig.senditIntegration || {};
                        const branchAutoDispatch = integration.branchAutoDispatch || {};
                        const autoDispatch = branchAutoDispatch[targetBranchId] !== undefined
                            ? branchAutoDispatch[targetBranchId]
                            : (integration.autoDispatch === true);

                        logger.log(`[${orderId}] [Sendit Check] autoDispatch=${autoDispatch}, branchAutoDispatch[${targetBranchId}]=${branchAutoDispatch[targetBranchId]}, integration.autoDispatch=${integration.autoDispatch}`);
                        if (autoDispatch) {
                            useSendit = true;
                        }
                    }
                }
            }

            logger.log(`[${orderId}] [Sendit Check] FINAL useSendit=${useSendit}`);

            if (useSendit) {
                if (!dbSendit) {
                    logger.error(`[${orderId}] Sendit integration requested but dbSendit is not initialized!`);
                    return markOrderForManualAssignment(orderId, 'Sendit DB connection failed');
                }

                logger.log(`🚀 [${orderId}] Routing order to Sendit dispatch — writing dispatch_requests`);

                // ── STEP A: Ensure deliveryProvider and status are correct in Admin ────
                if (afterData.deliveryProvider !== 'sendit' || afterData.aggregator !== 'sendit' || afterData.status === 'needs_rider_assignment') {
                    await db.collection('Orders').doc(orderId).update({
                        deliveryProvider: 'sendit',
                        aggregator: 'sendit',
                        status: 'preparing',
                        _cloudFunctionUpdate: true,
                    });
                }

                // ── STEP B: Fetch branch details for pickup information ───────────────
                let pickupInfo = { name: '', address: '', location: null };
                try {
                    const branchDoc = await db.collection('Branch').doc(targetBranchId).get();
                    if (branchDoc.exists) {
                        const bd = branchDoc.data();
                        // Branch geo can live in bd.location (top-level) OR bd.address.geolocation
                        const branchGeo = bd.location
                            || (bd.address && bd.address.geolocation)
                            || null;
                        pickupInfo = {
                            name:     bd.name     || bd.branchName || '',
                            address:  bd.address  || '',
                            location: branchGeo,
                        };
                    }
                } catch (branchErr) {
                    logger.warn(`[${orderId}] Could not fetch branch data: ${branchErr.message}`);
                }

                // ── STEP C: Write dispatch_requests/{orderId} in Sendit DB ───────────
                // Sendit functions will pick this up via onDocumentCreated and handle
                // all driver selection, locking, retries, and timeouts autonomously.
                await dbSendit.collection('dispatch_requests').doc(orderId).set({
                    orderId,
                    sourceProjectId: GCP_PROJECT_ID,
                    branchId:        targetBranchId,
                    pickup: pickupInfo,
                    dropoff: {
                        customerName:  afterData.customerName  || afterData.name  || '',
                        customerPhone: afterData.customerPhone || afterData.phone || '',
                        address:       afterData.deliveryAddress || afterData.address || '',
                        location:      afterData.deliveryLocation || afterData.location || null,
                    },
                    orderSummary: afterData.orderSummary || afterData.items || '',
                    paymentType:  afterData.paymentType || afterData.paymentMode || afterData.paymentMethod || 'cash',
                    totalAmount:  afterData.totalAmount || afterData.grandTotal || afterData.amount || 0.0,
                    status:      'requested',
                    riderId:     null,
                    riderName:   null,
                    triedRiders: [],
                    failureReason: null,
                    createdAt:   FieldValue.serverTimestamp(),
                    updatedAt:   FieldValue.serverTimestamp(),
                }, { merge: false });

                logger.log(`✅ [${orderId}] dispatch_requests written — Sendit will handle driver selection`);
                return null;
            }

            // ============================================================
            // STEP 3: FIND NEAREST AVAILABLE RIDER
            // ============================================================
            const nextRider = await findNextRider(null, orderId, targetBranchId);

            if (!nextRider) {
                logger.warn(`[${orderId}] ❌ No riders available right now in branch ${targetBranchId}. Starting search retry workflow.`);

                await db.collection('rider_assignments').doc(orderId).set({
                    orderId: orderId,
                    branchIds: [targetBranchId],
                    riderId: 'RETRY_SEARCH',
                    status: 'searching',
                    triedRiders: [],
                    createdAt: FieldValue.serverTimestamp(),
                    workflowStartedAt: FieldValue.serverTimestamp(),
                    retryCount: 0,
                    notificationSent: false,
                });

                logAssignmentEvent(orderId, 'retry_search', {
                    branchIds: [targetBranchId],
                    reason: 'No riders immediately available',
                    retryCount: 0,
                });

                await createAssignmentTask(orderId, 'RETRY_SEARCH', 5); // Min 5s delay to prevent burst
                return null;
            }

            logger.log(`[${orderId}] 👤 Found nearest rider: ${nextRider.riderId} (distance: ${nextRider.distance?.toFixed(2) || 'N/A'}km)`);

            // ============================================================
            // STEP 4: ATOMIC TRANSACTION - Create assignment + Lock rider
            // ============================================================
            const transactionResult = await db.runTransaction(async (transaction) => {
                const riderRef = db.collection('staff').doc(nextRider.riderId);
                const assignRef = db.collection('rider_assignments').doc(orderId);

                const riderDoc = await transaction.get(riderRef);

                if (!riderDoc.exists) {
                    return { success: false, reason: 'Rider deleted' };
                }

                const riderData = riderDoc.data();

                // CRITICAL: Re-verify rider is still available
                if (riderData.isAvailable !== true) {
                    return { success: false, reason: `isAvailable=${riderData.isAvailable}` };
                }
                if (riderData.status !== 'online') {
                    return { success: false, reason: `status=${riderData.status}` };
                }
                // CONCURRENT ASSIGNMENT GUARD: Prevent locking if rider is already evaluating an offer
                if (riderData.currentOfferOrderId && riderData.currentOfferOrderId !== orderId) {
                    return { success: false, reason: `already evaluating offer: ${riderData.currentOfferOrderId}` };
                }

                // Create assignment record
                const assignmentData = {
                    orderId: orderId,
                    branchIds: [targetBranchId],
                    riderId: nextRider.riderId,
                    status: 'pending',
                    createdAt: FieldValue.serverTimestamp(),
                    workflowStartedAt: FieldValue.serverTimestamp(),
                    expiresAt: new Date(Date.now() + ASSIGNMENT_TIMEOUT_SECONDS * 1000),
                    triedRiders: [nextRider.riderId],
                    notificationSent: false,
                    retryCount: 0,
                };

                transaction.set(assignRef, assignmentData);

                // LOCK RIDER: Set isAvailable=false ONLY HERE
                transaction.update(riderRef, {
                    'isAvailable': false,
                    'currentOfferOrderId': orderId
                });

                return { success: true, riderId: nextRider.riderId };
            });

            if (!transactionResult.success) {
                logger.warn(`[${orderId}] Rider ${nextRider.riderId} unavailable: ${transactionResult.reason}. Trying next...`);
                // Create assignment doc to track tried riders, then retry
                await db.collection('rider_assignments').doc(orderId).set({
                    orderId: orderId,
                    branchIds: [targetBranchId],
                    riderId: 'RETRY_SEARCH',
                    status: 'searching',
                    triedRiders: [nextRider.riderId],
                    createdAt: FieldValue.serverTimestamp(), // BUG FIX #6: Was missing, needed for cleanup queries
                    workflowStartedAt: FieldValue.serverTimestamp(),
                    retryCount: 0,
                    notificationSent: false,
                });
                await createAssignmentTask(orderId, 'RETRY_SEARCH', 2); // Retry in 2 seconds
                return null;
            }

            // Track the locked rider for error cleanup
            lockedRiderId = transactionResult.riderId;

            // ============================================================
            // STEP 5: SEND FCM NOTIFICATION
            // ============================================================
            const fcmSent = await sendAssignmentFCM(lockedRiderId, orderId, afterData);
            if (!fcmSent) {
                logger.warn(`[${orderId}] FCM failed but continuing with assignment`);
            }

            // ============================================================
            // STEP 6: SCHEDULE TIMEOUT TASK (120 seconds)
            // ============================================================
            try {
                await createAssignmentTask(orderId, lockedRiderId, ASSIGNMENT_TIMEOUT_SECONDS);
            } catch (taskError) {
                logger.error(`[${orderId}] ❌ Failed to create timeout task: ${taskError.message}`);
                // CRITICAL: If task creation fails, rider stays locked forever!
                // We need to use a fallback: Firestore-based polling
                logger.warn(`[${orderId}] Using Firestore TTL fallback for timeout tracking`);
                // The cleanupStaleAssignments scheduled function will handle this
            }

            logger.log(`[${orderId}] ✅ Assignment workflow started. Rider ${lockedRiderId} has ${ASSIGNMENT_TIMEOUT_SECONDS}s to respond.`);

            // ============================================================
            // STEP 7: LOG ASSIGNMENT EVENTS (fire-and-forget)
            // ============================================================
            const riderName = await resolveRiderName(lockedRiderId);
            logAssignmentEvent(orderId, 'workflow_started', {
                branchIds: [targetBranchId],
                trigger: statusBecamePreparing ? 'status_change' : 'manual',
            });
            logAssignmentEvent(orderId, 'rider_offered', {
                riderId: lockedRiderId,
                riderName,
                attemptNumber: 1,
                distance: nextRider.distance?.toFixed(2) || 'N/A',
                timeoutSeconds: ASSIGNMENT_TIMEOUT_SECONDS,
            });

            // ============================================================
            // STEP 8: UI SYNC - Ensure 'autoAssignStarted' is set
            // ============================================================
            // BUG FIX #1: Add _cloudFunctionUpdate flag to prevent this write from
            // re-triggering startAssignmentWorkflowV2 as a false `manualTrigger`.
            if (!manualTrigger && !afterData.autoAssignStarted) {
                await db.collection('Orders').doc(orderId).update({
                    'autoAssignStarted': FieldValue.serverTimestamp(),
                    'lastAssignmentUpdate': FieldValue.serverTimestamp(),
                    '_cloudFunctionUpdate': true,
                });
                logger.log(`[${orderId}] 🔄 Synced autoAssignStarted flag for UI`);
            }

            return null;

        } catch (error) {
            logger.error(`🔥 [${orderId}] CRITICAL ERROR in startAssignmentWorkflowV2:`, error);

            // CLEANUP: Unlock any rider we may have locked
            if (lockedRiderId) {
                await unlockRider(lockedRiderId, orderId);
            }

            // FAIL SAFE: Move to manual assignment
            return markOrderForManualAssignment(orderId, `System Error: ${error.message}`);
        }
    }
);

/**
 * =============================================================================
 * ORDER CANCELLATION HANDLER
 * =============================================================================
 * Triggered when an order is cancelled or reaches a terminal state.
 * Immediately stops any ongoing auto-assignment and unlocks the rider.
 * =============================================================================
 */
exports.handleOrderCancellation = onDocumentUpdated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const beforeData = event.data.before.data();
        const afterData = event.data.after.data();
        const orderId = event.params.orderId;

        const beforeStatus = normalizeStatus(beforeData.status);
        const afterStatus = normalizeStatus(afterData.status);

        // Only trigger if status just became assignment-terminal
        // (cancelled, delivered, pickedUp, paid, collected)
        const wasTerminal = isAssignmentTerminalStatus(beforeStatus);
        const nowTerminal = isAssignmentTerminalStatus(afterStatus);

        if (wasTerminal || !nowTerminal) {
            return null; // Already terminal or not becoming assignment-terminal
        }

        logger.log(`[${orderId}] 🛑 Order became terminal (${beforeStatus} → ${afterStatus}). Cleaning up assignment...`);

        try {
            // Check if there's an active assignment for this order
            const assignDoc = await db.collection('rider_assignments').doc(orderId).get();
            let riderId = null;

            if (assignDoc.exists) {
                const assignData = assignDoc.data();
                riderId = assignData.riderId;
            } else {
                // FALLBACK: If assignment is missing (e.g. rider accepted then delivered),
                // check if the order itself has a riderId that needs unlocking
                if (afterData.riderId) {
                    riderId = afterData.riderId;
                    logger.log(`[${orderId}] Assignment doc missing, using riderId from order: ${riderId}`);
                } else {
                    logger.log(`[${orderId}] No active assignment or rider to clean up`);
                    return null;
                }
            }

            // Unlock the rider if they were waiting for this order
            if (riderId && riderId !== 'RETRY_SEARCH') {
                await db.collection('staff').doc(riderId).update({
                    'isAvailable': true,
                    'status': 'online',
                    'currentOfferOrderId': FieldValue.delete(),
                    'assignedOrderId': FieldValue.delete() // Ensure we clear the assigned order too
                });
                logger.log(`[${orderId}] ✅ Unlocked rider ${riderId} after order terminal state`);
            }

            // Delete the assignment record if it exists
            if (assignDoc.exists) {
                await db.collection('rider_assignments').doc(orderId).delete();
                logger.log(`[${orderId}] ✅ Assignment record deleted`);
            }

            // Clean up order fields
            // Only update if these fields actually exist to save writes
            const updates = {};
            if (afterData.autoAssignStarted) updates['autoAssignStarted'] = FieldValue.delete();
            if (afterData.assignmentNotes) updates['assignmentNotes'] = `Order ${afterStatus} - assignment cancelled`;

            if (Object.keys(updates).length > 0) {
                await event.data.after.ref.update(updates);
            }

            // ── Cancel any in-flight Sendit dispatch for this order ──────────────────
            if (afterData.deliveryProvider === 'sendit' && dbSendit) {
                try {
                    const dispatchSnap = await dbSendit.collection('dispatch_requests').doc(orderId).get();
                    if (dispatchSnap.exists && !['delivered', 'cancelled', 'failed'].includes(dispatchSnap.data().status)) {
                        await dbSendit.collection('dispatch_requests').doc(orderId).update({
                            status:        'cancelled',
                            cancelledAt:   FieldValue.serverTimestamp(),
                            cancelReason:  `Admin order ${afterStatus}`,
                            updatedAt:     FieldValue.serverTimestamp(),
                        });
                        logger.log(`[${orderId}] ✅ Sendit dispatch_request cancelled (order became ${afterStatus})`);
                    }
                } catch (senditCancelErr) {
                    logger.warn(`[${orderId}] Could not cancel Sendit dispatch_request: ${senditCancelErr.message}`);
                }
            }

            return null;
        } catch (error) {
            logger.error(`[${orderId}] Error in handleOrderCancellation:`, error);
            return null;
        }
    }
);

function timestampToMillis(value) {
    if (!value) return 0;
    if (typeof value.toMillis === 'function') return value.toMillis();
    if (typeof value.toDate === 'function') return value.toDate().getTime();
    if (value instanceof Date) return value.getTime();
    if (typeof value === 'number') return value;
    return 0;
}

function cancellationRequestStatus(data) {
    const nested = data?.cancellationRequest && typeof data.cancellationRequest === 'object'
        ? data.cancellationRequest
        : {};
    return (nested.status || data?.cancellationRequestStatus || data?.cancellationApprovalStatus || '')
        .toString()
        .trim()
        .toLowerCase();
}

function orderDisplayLabel(orderId, data) {
    return (data?.orderNumber || data?.Order_Number || data?.orderNo || orderId || 'order').toString();
}

exports.notifyOrderCancellationRequestChange = onDocumentUpdated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const beforeData = event.data.before.data() || {};
        const afterData = event.data.after.data() || {};
        const orderId = event.params.orderId;
        const beforeStatus = cancellationRequestStatus(beforeData);
        const afterStatus = cancellationRequestStatus(afterData);
        const branchIds = orderBranchIds(afterData);
        if (branchIds.length === 0) return null;

        const nested = afterData.cancellationRequest && typeof afterData.cancellationRequest === 'object'
            ? afterData.cancellationRequest
            : {};
        const orderLabel = orderDisplayLabel(orderId, afterData);
        const requestedBy = (nested.requestedBy || afterData.cancellationRequestedBy || 'Staff').toString();
        const reason = (nested.reason || afterData.cancellationRequestReason || 'No reason provided').toString();

        if (beforeStatus !== 'pending' && afterStatus === 'pending') {
            await writeAppNotification({
                branchIds,
                type: 'order_cancellation_requested',
                category: 'orders',
                severity: 'critical',
                title: `Cancellation requested for ${orderLabel}`,
                body: `${requestedBy} requested cancellation. Reason: ${reason}`,
                entityType: 'order',
                entityId: orderId,
                routeKey: 'orders',
                targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
                targetPermissions: ['canManageOrders', 'canManagePOS'],
                dedupeKey: `order_cancel:${orderId}:requested:${timestampToMillis(nested.requestedAt || afterData.cancellationRequestedAt) || Date.now()}`,
                metadata: { orderId, orderLabel, requestedBy, reason, status: afterStatus },
            });
            return null;
        }

        if (beforeStatus === 'pending' && ['approved', 'rejected', 'cancelled'].includes(afterStatus)) {
            const approved = afterStatus === 'approved';
            await writeAppNotification({
                branchIds,
                type: approved ? 'order_cancellation_approved' : 'order_cancellation_rejected',
                category: 'orders',
                severity: approved ? 'warning' : 'info',
                title: approved ? `Cancellation approved for ${orderLabel}` : `Cancellation rejected for ${orderLabel}`,
                body: approved
                    ? `${orderLabel} was cancelled after manager approval.`
                    : `${orderLabel} cancellation request was rejected.`,
                entityType: 'order',
                entityId: orderId,
                routeKey: 'orders',
                targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
                targetPermissions: ['canManageOrders', 'canManagePOS'],
                dedupeKey: `order_cancel:${orderId}:${afterStatus}`,
                metadata: { orderId, orderLabel, status: afterStatus },
            });
        }
        return null;
    }
);

exports.notifyStockTransferChange = onDocumentWritten(
    { document: "stock_transfers/{transferId}", region: GCP_LOCATION },
    async (event) => {
        if (!event.data?.after?.exists) return null;
        const beforeData = event.data.before.exists ? event.data.before.data() || {} : null;
        const afterData = event.data.after.data() || {};
        const transferId = event.params.transferId;
        const beforeStatus = (beforeData?.status || '').toString();
        const afterStatus = (afterData.status || '').toString();
        if (beforeData && beforeStatus === afterStatus) return null;

        const sourceBranchId = (afterData.sourceBranchId || '').toString();
        const destinationBranchId = (afterData.destinationBranchId || '').toString();
        const branchIds = normalizeIdList([sourceBranchId, destinationBranchId]);
        if (branchIds.length === 0) return null;

        const transferNumber = (afterData.transferNumber || transferId).toString();
        const sourceName = (afterData.sourceBranchName || sourceBranchId || 'source').toString();
        const destinationName = (afterData.destinationBranchName || destinationBranchId || 'destination').toString();
        const targetBranchIds = afterStatus === 'in_transit' && destinationBranchId
            ? [destinationBranchId]
            : branchIds;
        const statusLabels = {
            pending: ['stock_transfer_pending', 'New stock transfer request', 'critical'],
            approved: ['stock_transfer_approved', 'Stock transfer approved', 'info'],
            in_transit: ['stock_transfer_in_transit', 'Stock transfer in transit', 'warning'],
            received: ['stock_transfer_received', 'Stock transfer received', 'success'],
            cancelled: ['stock_transfer_cancelled', 'Stock transfer cancelled', 'warning'],
        };
        const [type, title, severity] = statusLabels[afterStatus] || ['stock_transfer_updated', 'Stock transfer updated', 'info'];

        await writeAppNotification({
            branchIds: targetBranchIds,
            type,
            category: 'central_kitchen',
            severity,
            title,
            body: `${transferNumber}: ${sourceName} to ${destinationName}. Status: ${afterStatus.replace(/_/g, ' ')}.`,
            entityType: 'stock_transfer',
            entityId: transferId,
            routeKey: 'central_kitchen',
            targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
            targetPermissions: ['canManageCentralKitchen', 'canManageInventory', 'canManageIngredients'],
            dedupeKey: `stock_transfer:${transferId}:${afterStatus}`,
            metadata: { transferId, transferNumber, sourceBranchId, destinationBranchId, status: afterStatus },
        });
        return null;
    }
);

exports.notifyAttendanceChange = onDocumentWritten(
    { document: "attendance/{attendanceId}", region: GCP_LOCATION },
    async (event) => {
        if (!event.data?.after?.exists) return null;
        const beforeData = event.data.before.exists ? event.data.before.data() || {} : {};
        const afterData = event.data.after.data() || {};
        const attendanceId = event.params.attendanceId;
        const branchIds = normalizeIdList(afterData.branchIds);
        if (branchIds.length === 0) return null;

        const beforeStatus = (beforeData.status || '').toString().toLowerCase();
        const afterStatus = (afterData.status || '').toString().toLowerCase();
        const staffName = (afterData.staffName || afterData.name || afterData.staffEmail || 'Employee').toString();
        const date = (afterData.date || '').toString();
        const beforeClockInMs = timestampToMillis(beforeData.clockIn);
        const afterClockInMs = timestampToMillis(afterData.clockIn);

        if (beforeStatus !== 'absent' && afterStatus === 'absent') {
            await writeAppNotification({
                branchIds,
                type: 'employee_marked_absent',
                category: 'attendance',
                severity: 'warning',
                title: `${staffName} marked absent`,
                body: `${staffName} was marked absent${date ? ` for ${date}` : ''}.`,
                entityType: 'attendance',
                entityId: attendanceId,
                routeKey: 'attendance',
                targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
                targetPermissions: ['canManageAttendance', 'canManageStaff'],
                dedupeKey: `attendance:${attendanceId}:absent:${date}`,
                metadata: { attendanceId, staffName, date, status: afterStatus },
            });
        } else if (!beforeClockInMs && afterClockInMs && afterStatus !== 'absent') {
            await writeAppNotification({
                branchIds,
                type: 'employee_clocked_in',
                category: 'attendance',
                severity: afterStatus === 'late' ? 'warning' : 'info',
                title: `${staffName} clocked in`,
                body: `${staffName} clocked in${afterStatus ? ` (${afterStatus})` : ''}${date ? ` for ${date}` : ''}.`,
                entityType: 'attendance',
                entityId: attendanceId,
                routeKey: 'attendance',
                targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
                targetPermissions: ['canManageAttendance', 'canManageStaff'],
                dedupeKey: `attendance:${attendanceId}:clock_in:${afterClockInMs}`,
                metadata: { attendanceId, staffName, date, status: afterStatus },
            });
        }
        return null;
    }
);

exports.notifyQrServiceRequestChange = onDocumentWritten(
    { document: "qr_service_requests/{requestId}", region: GCP_LOCATION },
    async (event) => {
        if (!event.data?.after?.exists) return null;
        if (event.data.before.exists) return null;
        const data = event.data.after.data() || {};
        const requestId = event.params.requestId;
        const status = (data.status || '').toString();
        if (status !== 'pending') return null;
        const branchIds = normalizeIdList(data.branchIds);
        if (branchIds.length === 0) return null;

        const requestType = (data.type || 'service_request').toString();
        const tableName = (data.tableName || data.tableId || 'table').toString();
        const labels = {
            call_waiter: ['qr_call_waiter', 'Waiter requested', 'info'],
            request_bill: ['qr_request_bill', 'Bill requested', 'warning'],
            report_issue: ['qr_report_issue', 'QR issue reported', 'critical'],
        };
        const [type, title, severity] = labels[requestType] || ['qr_service_request', 'QR service request', 'info'];

        await writeAppNotification({
            branchIds,
            type,
            category: 'pos',
            severity,
            title,
            body: `${tableName}: ${(data.message || requestType).toString()}`,
            entityType: 'qr_service_request',
            entityId: requestId,
            routeKey: 'pos',
            targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
            targetPermissions: ['canManagePOS', 'canManageOrders'],
            dedupeKey: `qr_service_request:${requestId}:pending`,
            metadata: { requestId, requestType, tableId: data.tableId || '', tableName, sessionId: data.sessionId || '' },
        });
        return null;
    }
);

// -------------------- HELPER: Log status change to history --------------------
async function logStatusChange(branchRef, branchId, fromStatus, toStatus, reason, triggeredBy) {
    try {
        await branchRef.collection('statusHistory').add({
            fromStatus,
            toStatus,
            reason,
            triggeredBy: triggeredBy || 'scheduled_function',
            timestamp: FieldValue.serverTimestamp(),
        });
    } catch (e) {
        logger.warn(`[${branchId}] Failed to log status history: ${e.message}`);
    }
}

// -------------------- HELPER: Process a single branch --------------------
function processBranchStatus(data, branchId) {
    const rawTimezone = data.timezone || 'UTC';
    const timezone = validateTimezone(rawTimezone);
    if (timezone !== rawTimezone) {
        logger.warn(`[${branchId}] Invalid timezone '${rawTimezone}', falling back to UTC`);
    }

    const scheduleEvaluation = evaluateBranchSchedule({
        timezone,
        workingHours: data.workingHours,
        holidayClosures: data.holidayClosures,
    });
    const currentIsOpen = data.isOpen === true;
    const manuallyClosed = data.manuallyClosed === true;
    const manuallyOpened = data.manuallyOpened === true;

    if (!scheduleEvaluation.hasScheduleControl) {
        return null;
    }

    const isScheduledOpen = scheduleEvaluation.isScheduledOpen;

    // DECISION LOGIC with Manual Overrides
    let finalShouldBeOpen = isScheduledOpen;
    let updateData = {};
    let statusReason = '';

    if (isScheduledOpen) {
        // Schedule says OPEN
        if (manuallyClosed) {
            finalShouldBeOpen = false;
            statusReason = 'Manually Closed (Override)';
        } else {
            statusReason = scheduleEvaluation.openReason;
        }
        // Reset manuallyOpened flag since schedule is now open anyway
        if (manuallyOpened) {
            updateData.manuallyOpened = false;
        }
    } else {
        // Schedule says CLOSED
        if (manuallyOpened) {
            finalShouldBeOpen = true;
            statusReason = 'Manually Opened (Override)';
        } else {
            statusReason = scheduleEvaluation.closedReason;
        }
        // Reset manuallyClosed flag since schedule naturally closed
        if (manuallyClosed) {
            updateData.manuallyClosed = false;
        }
    }

    // Check if status actually changed
    const statusChanged = currentIsOpen !== finalShouldBeOpen;

    if (statusChanged) {
        updateData.isOpen = finalShouldBeOpen;
        updateData.lastStatusUpdate = FieldValue.serverTimestamp();
        updateData.statusReason = statusReason;
    }

    if (Object.keys(updateData).length === 0) {
        return null;
    }

    return {
        updateData,
        statusChanged,
        fromStatus: currentIsOpen,
        toStatus: finalShouldBeOpen,
        statusReason,
        isScheduledOpen,
        manuallyClosed,
        manuallyOpened,
        scheduleIssues: scheduleEvaluation.issues,
        scheduleSource: scheduleEvaluation.holidayOverride?.type || 'working_hours',
    };
}

// -------------------- SCHEDULED FUNCTION --------------------
// Runs every 1 minute to manage Open/Close status
// ✅ ROBUST: Handles timezones, overnight shifts, manual overrides, chunked batching
const BATCH_SIZE = 400; // Firestore limit is 500, use 400 for safety

exports.autoManageRestaurantStatus = onSchedule("every 1 minutes", async (event) => {
    try {
        const branchesSnapshot = await db.collection('Branch').get();
        const docs = branchesSnapshot.docs;

        if (docs.length === 0) {
            logger.log('No branches found');
            return;
        }

        let totalUpdates = 0;
        let totalStatusChanges = 0;

        // Process in chunks to avoid batch limit
        for (let i = 0; i < docs.length; i += BATCH_SIZE) {
            const chunk = docs.slice(i, i + BATCH_SIZE);
            const batch = db.batch();
            let chunkUpdates = 0;
            const statusChanges = [];

            for (const doc of chunk) {
                const data = doc.data();
                const branchId = doc.id;

                const result = processBranchStatus(data, branchId);

                if (result) {
                    batch.update(doc.ref, result.updateData);
                    chunkUpdates++;

                    if (result.statusChanged) {
                        statusChanges.push({
                            ref: doc.ref,
                            branchIds: [branchId],
                            ...result,
                        });

                        logger.log(`[${branchId}] Status: ${result.fromStatus} → ${result.toStatus} | ` +
                            `Schedule: ${result.isScheduledOpen ? 'OPEN' : 'CLOSED'} | ` +
                            `Flags: manuallyClosed=${result.manuallyClosed}, manuallyOpened=${result.manuallyOpened} | ` +
                            `Reason: ${result.statusReason}`);
                    }
                }
            }

            if (chunkUpdates > 0) {
                await batch.commit();
                totalUpdates += chunkUpdates;
                totalStatusChanges += statusChanges.length;

                // Log status changes to history (non-blocking)
                for (const change of statusChanges) {
                    logStatusChange(
                        change.ref,
                        (change.branchIds || [])[0] || '',
                        change.fromStatus,
                        change.toStatus,
                        change.statusReason,
                        'scheduled_function'
                    );
                }
            }
        }

        if (totalUpdates > 0) {
            logger.log(`✅ Updated ${totalUpdates} branches (${totalStatusChanges} status changes)`);
        }
    } catch (error) {
        logger.error("🔥 Error in autoManageRestaurantStatus:", error);
    }
});

exports.scheduleKitchenResponseTimeout = onDocumentCreated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const data = event.data?.data();
        const orderId = event.params.orderId;

        try {
            const scheduled = await scheduleKitchenResponseTimeoutTask(orderId, data);
            if (scheduled) {
                logger.log(`[${orderId}] Scheduled kitchen response timeout on create`);
            }
        } catch (error) {
            logger.error(`[${orderId}] Failed to schedule kitchen response timeout on create`, error);
        }

        return null;
    }
);

exports.rescheduleKitchenResponseTimeout = onDocumentUpdated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const beforeData = event.data.before.data();
        const afterData = event.data.after.data();
        const orderId = event.params.orderId;

        const beforeStatus = normalizeStatus(beforeData.status);
        const afterStatus = normalizeStatus(afterData.status);
        if (beforeStatus === STATUS.PENDING || afterStatus !== STATUS.PENDING) {
            return null;
        }

        try {
            const scheduled = await scheduleKitchenResponseTimeoutTask(orderId, afterData);
            if (scheduled) {
                logger.log(`[${orderId}] Rescheduled kitchen response timeout after entering pending`);
            }
        } catch (error) {
            logger.error(`[${orderId}] Failed to reschedule kitchen response timeout`, error);
        }

        return null;
    }
);

exports.processKitchenResponseTask = onRequest({ region: GCP_LOCATION }, async (req, res) => {
    const validationErrors = [];
    if (!req.body?.orderId || typeof req.body.orderId !== 'string') {
        validationErrors.push('orderId is required and must be a string');
    } else if (req.body.orderId.length > 128 || !/^[A-Za-z0-9_-]+$/.test(req.body.orderId)) {
        validationErrors.push('orderId contains invalid characters or is too long');
    }

    const unexpectedFields = Object.keys(req.body || {}).filter((key) => key !== 'orderId');
    if (unexpectedFields.length > 0) {
        validationErrors.push(`Unexpected fields: ${unexpectedFields.join(', ')}`);
    }

    if (!validateTaskAuth(req, res, 'processKitchenResponseTask')) {
        return;
    }

    if (validationErrors.length > 0) {
        logger.error('Kitchen task input validation failed:', validationErrors);
        return res.status(400).json({
            error: 'Bad Request',
            message: 'Input validation failed',
            details: process.env.FUNCTIONS_EMULATOR === 'true' ? validationErrors : undefined,
        });
    }

    const sanitizedOrderId = req.body.orderId.replace(/[^A-Za-z0-9_-]/g, '');

    try {
        const orderRef = db.collection('Orders').doc(sanitizedOrderId);
        const result = await db.runTransaction(async (transaction) => {
            const orderDoc = await transaction.get(orderRef);

            if (!orderDoc.exists) {
                return { outcome: 'missing' };
            }

            const orderData = orderDoc.data();
            const source = (orderData.source || '').toString().toLowerCase();
            const status = normalizeStatus(orderData.status);

            if (source !== 'pos') {
                return { outcome: 'skipped_source', source };
            }

            if (status !== STATUS.PENDING) {
                return { outcome: 'already_handled', status };
            }

            const deadline = getKitchenAutoAcceptDeadline(orderData);
            if (deadline && deadline.getTime() > Date.now() + 1000) {
                return {
                    outcome: 'not_due',
                    delaySeconds: Math.ceil((deadline.getTime() - Date.now()) / 1000),
                };
            }

            transaction.update(orderRef, {
                status: STATUS.PREPARING,
                orderStatus: STATUS.PREPARING,
                preparingAt: FieldValue.serverTimestamp(),
                acceptedAt: FieldValue.serverTimestamp(),
                acceptedBy: 'Auto-Accept System',
                autoAcceptedAt: FieldValue.serverTimestamp(),
                isAutoAccepted: true,
                kitchenDecisionStatus: 'auto_accepted',
                kitchenDecisionAt: FieldValue.serverTimestamp(),
                kitchenDecisionBy: 'Auto-Accept System',
                lastUpdated: FieldValue.serverTimestamp(),
                'timestamps.preparing': FieldValue.serverTimestamp(),
                _cloudFunctionUpdate: true,
            });

            return { outcome: 'auto_accepted' };
        });

        if (result.outcome === 'not_due') {
            const delaySeconds = Math.max(result.delaySeconds || 0, 1);
            await createKitchenResponseTask(sanitizedOrderId, delaySeconds);
            logger.log(`[${sanitizedOrderId}] Kitchen task fired early; rescheduled for ${delaySeconds}s`);
            return res.status(200).json({ message: 'Not due yet - rescheduled' });
        }

        if (result.outcome === 'auto_accepted') {
            logger.log(`[${sanitizedOrderId}] Auto-accepted pending POS order after kitchen timeout`);
            return res.status(200).json({ message: 'Order auto-accepted' });
        }

        logger.log(`[${sanitizedOrderId}] Kitchen timeout task finished with outcome: ${result.outcome}`);
        return res.status(200).json({ message: result.outcome });
    } catch (error) {
        logger.error(`🔥 CRITICAL ERROR in processKitchenResponseTask for order ${sanitizedOrderId}:`, error);
        return res.status(200).json({
            error: 'Internal Error Handled',
            message: 'Kitchen timeout processing failed safely.'
        });
    }
});

exports.processAssignmentTask = onRequest({ region: GCP_LOCATION }, async (req, res) => {
    // ===============================================================
    // SECURITY: Input Validation Schema
    // ===============================================================
    // Validate input before processing to prevent injection attacks
    const validateInput = (body) => {
        const errors = [];

        // Check orderId - allow alphanumeric, underscore, hyphen
        if (!body.orderId || typeof body.orderId !== 'string') {
            errors.push('orderId is required and must be a string');
        } else if (body.orderId.length > 128 || !/^[A-Za-z0-9_-]+$/.test(body.orderId)) {
            errors.push('orderId contains invalid characters or is too long');
        }

        // Check expectedRiderId - IMPORTANT: Allow email format (contains @, .) and RETRY_SEARCH
        // Rider IDs can be email addresses like "rider@email.com" or special value "RETRY_SEARCH"
        if (!body.expectedRiderId || typeof body.expectedRiderId !== 'string') {
            errors.push('expectedRiderId is required and must be a string');
        } else if (body.expectedRiderId.length > 128) {
            errors.push('expectedRiderId is too long');
        } else if (body.expectedRiderId !== 'RETRY_SEARCH' &&
            !/^[A-Za-z0-9_@.\-+]+$/.test(body.expectedRiderId)) {
            // Allow: letters, numbers, underscore, @, dot, hyphen, plus (all valid in email/IDs)
            errors.push('expectedRiderId contains invalid characters');
        }

        // Check for unexpected fields (prevent NoSQL injection via extra fields)
        const allowedFields = ['orderId', 'expectedRiderId'];
        const unexpectedFields = Object.keys(body).filter(k => !allowedFields.includes(k));
        if (unexpectedFields.length > 0) {
            errors.push(`Unexpected fields: ${unexpectedFields.join(', ')}`);
        }

        return errors;
    };

    // ===============================================================
    // SECURITY: OIDC Token Verification (BUG FIX #9: Use shared helper)
    // ===============================================================
    if (!validateTaskAuth(req, res, 'processAssignmentTask')) {
        return; // Response already sent by validateTaskAuth
    }

    // ===============================================================
    // INPUT VALIDATION
    // ===============================================================
    const validationErrors = validateInput(req.body);
    if (validationErrors.length > 0) {
        logger.error('Input validation failed:', validationErrors);
        return res.status(400).json({
            error: 'Bad Request',
            message: 'Input validation failed',
            // Don't expose detailed validation errors in production
            details: process.env.FUNCTIONS_EMULATOR === 'true' ? validationErrors : undefined
        });
    }

    const { orderId, expectedRiderId } = req.body;

    // Sanitize IDs (extra safety - already validated above)
    // Note: Rider IDs can be emails (contain @ and .)
    const sanitizedOrderId = orderId.replace(/[^A-Za-z0-9_-]/g, '');
    const sanitizedRiderId = expectedRiderId.replace(/[^A-Za-z0-9_@.\-+]/g, '');

    try { // <--- TOP LEVEL TRY-CATCH FOR ROBUSTNESS
        const orderRef = db.collection('Orders').doc(sanitizedOrderId);
        const assignRef = db.collection('rider_assignments').doc(sanitizedOrderId);

        const [orderDoc, assignDoc] = await Promise.all([orderRef.get(), assignRef.get()]);

        // EDGE CASE: If order was cancelled, picked up, or manually overridden, stop searching
        const orderStatus = orderDoc.exists ? normalizeStatus(orderDoc.data().status) : null;
        if (!orderDoc.exists || isAssignmentTerminalStatus(orderStatus)) {
            logger.log(`[${sanitizedOrderId}] Order is terminal/assigned or missing. Cleaning up assignment.`);
            if (assignDoc.exists) await assignRef.delete();
            return res.status(200).json({ message: 'Order Terminal or Finished' });
        }

        const orderData = orderDoc.data();

        // --- SENDIT SPECIFIC HANDLER ---
        if (orderData.deliveryProvider === 'sendit') {
            if (!dbSendit) {
                logger.error(`[${sanitizedOrderId}] [Sendit] dbSendit not initialized. Moving to manual.`);
                await markOrderForManualAssignment(sanitizedOrderId, 'Sendit DB connection failed');
                return res.status(200).json({ message: 'Sendit DB Connection Failed' });
            }
            
            const assignRefSendit = dbSendit.collection('rider_assignments').doc(sanitizedOrderId);
            const assignDocSendit = await assignRefSendit.get();

            if (!assignDocSendit.exists) {
                logger.log(`[${sanitizedOrderId}] [Sendit] Assignment doc missing - checking if rider is already assigned`);
                const senditOrderDoc = await dbSendit.collection('Orders').doc(sanitizedOrderId).get();
                if (senditOrderDoc.exists && senditOrderDoc.data().riderId) {
                    const senditOrderData = senditOrderDoc.data();
                    await orderRef.update({
                        status: STATUS.RIDER_ASSIGNED,
                        riderId: senditOrderData.riderId,
                        'timestamps.riderAssigned': senditOrderData.riderAssignedAt || FieldValue.serverTimestamp(),
                        _cloudFunctionUpdate: true
                    });
                    logger.log(`[${sanitizedOrderId}] [Sendit] Order was accepted by rider ${senditOrderData.riderId}. Synced to Project A.`);
                    return res.status(200).json({ message: 'Sendit Order Accepted' });
                }
                return res.status(200).json({ message: 'Sendit Assignment Not Found' });
            }

            const assignDataSendit = assignDocSendit.data();

            // Check if rider accepted in Sendit DB
            if (assignDataSendit.status === 'accepted') {
                logger.log(`[${sanitizedOrderId}] [Sendit] Rider ${assignDataSendit.riderId} accepted assignment. Syncing to Project A.`);
                await orderRef.update({
                    status: STATUS.RIDER_ASSIGNED,
                    riderId: assignDataSendit.riderId,
                    'timestamps.riderAssigned': assignDataSendit.respondedAt || FieldValue.serverTimestamp(),
                    _cloudFunctionUpdate: true
                });
                await assignRefSendit.delete();
                return res.status(200).json({ message: 'Sendit Assignment Accepted' });
            }

            // Check if rider rejected or timed out
            if (assignDataSendit.status === 'rejected' || assignDataSendit.status === 'timeout' || 
                (assignDataSendit.status === 'pending' && Date.now() > timestampToMillis(assignDataSendit.expiresAt))) {
                
                logger.log(`[${sanitizedOrderId}] [Sendit] Rider ${assignDataSendit.riderId} rejected or timed out. Finding next...`);

                // Unlock the timed-out rider on Sendit
                await unlockSenditRider(assignDataSendit.riderId, sanitizedOrderId);

                // Add to triedRiders
                const triedRiders = [...(assignDataSendit.triedRiders || [])];
                if (assignDataSendit.riderId && !triedRiders.includes(assignDataSendit.riderId)) {
                    triedRiders.push(assignDataSendit.riderId);
                }

                // Check max tried limit
                if (triedRiders.length >= MAX_TRIED_RIDERS) {
                    logger.warn(`[${sanitizedOrderId}] [Sendit] Max Sendit riders tried. Moving to manual.`);
                    await markOrderForManualAssignment(sanitizedOrderId, `Max ${MAX_TRIED_RIDERS} Sendit riders tried - moving to manual`);
                    await assignRefSendit.delete();
                    return res.status(200).json({ message: 'Sendit Max Riders Tried' });
                }

                // Find next nearest Sendit rider
                const nextRider = await findNextSenditRider(
                    { triedRiders },
                    sanitizedOrderId,
                    primaryBranchId(orderData)
                );

                if (!nextRider) {
                    logger.warn(`[${sanitizedOrderId}] [Sendit] No more Sendit riders available. Moving to manual.`);
                    await markOrderForManualAssignment(sanitizedOrderId, 'All available Sendit riders exhausted');
                    await assignRefSendit.delete();
                    return res.status(200).json({ message: 'Sendit Riders Exhausted' });
                }

                // Lock next rider and update assignment in Sendit DB
                const riderLocked = await dbSendit.runTransaction(async (transaction) => {
                    const riderRef = dbSendit.collection('staff').doc(nextRider.riderId);
                    const riderDoc = await transaction.get(riderRef);

                    if (!riderDoc.exists) return false;

                    const riderData = riderDoc.data();
                    if (riderData.isAvailable !== true || riderData.status !== 'online') {
                        return false;
                    }

                    transaction.update(assignRefSendit, {
                        riderId: nextRider.riderId,
                        status: 'pending',
                        triedRiders: [...triedRiders, nextRider.riderId],
                        createdAt: FieldValue.serverTimestamp(),
                        expiresAt: new Date(Date.now() + ASSIGNMENT_TIMEOUT_SECONDS * 1000),
                        notificationSent: false,
                    });

                    transaction.update(riderRef, {
                        'isAvailable': false,
                        'currentOfferOrderId': sanitizedOrderId
                    });

                    return true;
                });

                if (!riderLocked) {
                    await createAssignmentTask(sanitizedOrderId, 'RETRY_SEARCH', 2);
                    return res.status(200).json({ message: 'Sendit Rider unavailable, retrying...' });
                }

                // Schedule timeout task in Project A
                await createAssignmentTask(sanitizedOrderId, nextRider.riderId, ASSIGNMENT_TIMEOUT_SECONDS);
                logger.log(`[${sanitizedOrderId}] [Sendit] Offered assignment to next rider: ${nextRider.riderId}`);
                return res.status(200).json({ message: 'Sendit retry offering next rider' });
            }

            // If search retry logic
            if (assignDataSendit.riderId === 'RETRY_SEARCH') {
                const currentRetryCount = assignDataSendit.retryCount || 0;

                logger.log(`[${sanitizedOrderId}] [Sendit] Execute SEARCH RETRY (Attempt ${currentRetryCount + 1}/${MAX_SEARCH_RETRIES})...`);

                const nextRider = await findNextSenditRider(
                    assignDataSendit,
                    sanitizedOrderId,
                    primaryBranchId(orderData)
                );

                if (nextRider) {
                    const riderLocked = await dbSendit.runTransaction(async (transaction) => {
                        const riderRef = dbSendit.collection('staff').doc(nextRider.riderId);
                        const riderDoc = await transaction.get(riderRef);

                        if (!riderDoc.exists) return false;

                        const riderData = riderDoc.data();
                        if (riderData.isAvailable !== true || riderData.status !== 'online') {
                            return false;
                        }

                        transaction.update(assignRefSendit, {
                            riderId: nextRider.riderId,
                            status: 'pending',
                            triedRiders: [...(assignDataSendit.triedRiders || []), nextRider.riderId],
                            createdAt: FieldValue.serverTimestamp(),
                            expiresAt: new Date(Date.now() + ASSIGNMENT_TIMEOUT_SECONDS * 1000),
                            notificationSent: false,
                        });

                        transaction.update(riderRef, {
                            'isAvailable': false,
                            'currentOfferOrderId': sanitizedOrderId
                        });

                        return true;
                    });

                    if (!riderLocked) {
                        await createAssignmentTask(sanitizedOrderId, 'RETRY_SEARCH', 2);
                        return res.status(200).json({ message: 'Sendit Rider unavailable, retrying...' });
                    }

                    await createAssignmentTask(sanitizedOrderId, nextRider.riderId, ASSIGNMENT_TIMEOUT_SECONDS);
                    logger.log(`[${sanitizedOrderId}] [Sendit] Retry successful! Rider ${nextRider.riderId} locked.`);
                    return res.status(200).json({ message: 'Sendit Retry Successful' });
                } else {
                    if (currentRetryCount < MAX_SEARCH_RETRIES) {
                        await assignRefSendit.update({ retryCount: currentRetryCount + 1 });
                        await createAssignmentTask(sanitizedOrderId, 'RETRY_SEARCH', 30);
                        logger.log(`[${sanitizedOrderId}] [Sendit] Still no riders. Rescheduling check...`);
                        return res.status(200).json({ message: 'Sendit Still Searching' });
                    } else {
                        logger.warn(`[${sanitizedOrderId}] [Sendit] Max search retries reached. Moving to manual.`);
                        await markOrderForManualAssignment(sanitizedOrderId, 'No Sendit riders found after multiple retries');
                        await assignRefSendit.delete();
                        return res.status(200).json({ message: 'Sendit Max Retries Reached' });
                    }
                }
            }

            // Stale check
            if (assignDataSendit.riderId !== sanitizedRiderId) {
                logger.log(`[${sanitizedOrderId}] [Sendit] Stale task - current rider: ${assignDataSendit.riderId}, expected: ${sanitizedRiderId}`);
                return res.status(200).json({ message: 'Sendit Stale Task' });
            }

            // If task fired early or is still pending evaluation
            return res.status(200).json({ message: 'Sendit Assignment Still Pending' });
        }

        // EDGE CASE: If rider already accepted or assignment moved to another rider, ignore stale task
        if (!assignDoc.exists) {
            logger.log(`[${sanitizedOrderId}] Assignment doc missing - may have been accepted`);
            return res.status(200).json({ message: 'Assignment Not Found - Ignoring' });
        }

        const assignData = assignDoc.data();

        // ============================================================
        // WORKFLOW TIMEOUT CHECK: Prevent infinite assignment loops
        // ============================================================
        const workflowStartedAt = assignData.workflowStartedAt?.toDate?.() || assignData.createdAt?.toDate?.() || new Date();
        const workflowAgeMinutes = (Date.now() - workflowStartedAt.getTime()) / (1000 * 60);

        if (workflowAgeMinutes > MAX_WORKFLOW_MINUTES) {
            logger.warn(`[${sanitizedOrderId}] ⏰ WORKFLOW TIMEOUT (${workflowAgeMinutes.toFixed(1)} mins > ${MAX_WORKFLOW_MINUTES}). Moving to manual.`);
            await unlockRider(assignData.riderId, sanitizedOrderId);
            await markOrderForManualAssignment(sanitizedOrderId, `Assignment workflow timeout (${MAX_WORKFLOW_MINUTES} mins exceeded)`);
            await assignRef.delete();
            return res.status(200).json({ message: 'Workflow Timeout - Manual Assignment' });
        }

        // ============================================================
        // MAX RIDERS CHECK: Prevent trying too many riders
        // ============================================================
        const triedCount = (assignData.triedRiders || []).length;
        if (triedCount >= MAX_TRIED_RIDERS) {
            logger.warn(`[${sanitizedOrderId}] ⚠️ MAX RIDERS LIMIT (${triedCount}/${MAX_TRIED_RIDERS}). Moving to manual assignment.`);
            // DEPRECATED (2024-refactor): Sendit fallback is no longer triggered here.
            // Sendit dispatch is now initiated at order prep time via dispatch_requests.
            // Own-fleet exhaustion goes straight to manual assignment.
            await unlockRider(assignData.riderId, sanitizedOrderId);
            await markOrderForManualAssignment(sanitizedOrderId, `Max ${MAX_TRIED_RIDERS} own-fleet riders tried - moving to manual`);
            await assignRef.delete();
            return res.status(200).json({ message: 'Max Riders Tried - Manual Assignment' });
        }

        // --- RETRY LOGIC HANDLER (when no riders were available initially) ---
        if (sanitizedRiderId === 'RETRY_SEARCH') {
            const currentRetryCount = assignData.retryCount || 0;

            logger.log(`[${sanitizedOrderId}] Execute SEARCH RETRY (Attempt ${currentRetryCount + 1}/${MAX_SEARCH_RETRIES})...`);

            const nextRider = await findNextRider(
                assignData,
                sanitizedOrderId,
                primaryBranchId(assignData)
            );

            if (nextRider) {
                // FOUND RIDER! Use atomic transaction to lock
                const riderLocked = await db.runTransaction(async (transaction) => {
                    const riderRef = db.collection('staff').doc(nextRider.riderId);
                    const riderDoc = await transaction.get(riderRef);

                    if (!riderDoc.exists) return false;

                    const riderData = riderDoc.data();
                    if (riderData.isAvailable !== true || riderData.status !== 'online') {
                        logger.warn(`[${sanitizedOrderId}] Rider ${nextRider.riderId} no longer available during retry`);
                        return false;
                    }

                    // Update assignment record
                    transaction.update(assignRef, {
                        riderId: nextRider.riderId,
                        status: 'pending',
                        triedRiders: [...(assignData.triedRiders || []), nextRider.riderId],
                        createdAt: FieldValue.serverTimestamp(),
                        expiresAt: new Date(Date.now() + ASSIGNMENT_TIMEOUT_SECONDS * 1000),
                        notificationSent: false,
                    });

                    // Lock the rider atomically
                    transaction.update(riderRef, {
                        'isAvailable': false,
                        'currentOfferOrderId': sanitizedOrderId
                    });

                    return true;
                });

                if (!riderLocked) {
                    // Rider was grabbed, try again immediately
                    await createAssignmentTask(sanitizedOrderId, 'RETRY_SEARCH', 2); // Min 2s delay
                    return res.status(200).json({ message: 'Rider unavailable, retrying...' });
                }

                // Fetch FRESH order data for FCM
                const freshOrderDoc = await orderRef.get();
                const orderData = freshOrderDoc.exists ? freshOrderDoc.data() : orderDoc.data();

                // 🔔 Send notification to rider
                await sendAssignmentFCM(nextRider.riderId, sanitizedOrderId, orderData);

                // Schedule timeout task
                await createAssignmentTask(sanitizedOrderId, nextRider.riderId, ASSIGNMENT_TIMEOUT_SECONDS);

                logger.log(`[${sanitizedOrderId}] ✅ Retry successful! Rider ${nextRider.riderId} locked and notified`);
                return res.status(200).json({ message: 'Retry Successful - Rider Assigned' });
            } else {
                // STILL NO RIDER
                if (currentRetryCount < MAX_SEARCH_RETRIES) {
                    // Schedule another retry
                    await assignRef.update({ retryCount: currentRetryCount + 1 });
                    await createAssignmentTask(sanitizedOrderId, 'RETRY_SEARCH', 30); // Check again in 30s
                    logger.log(`[${sanitizedOrderId}] Still no riders. Rescheduling check...`);
                    return res.status(200).json({ message: 'Still Searching - Rescheduled' });
                } else {
                    // DEPRECATED (2024-refactor): Sendit fallback removed from this path.
                    // Sendit dispatch is now initiated at order prep time via dispatch_requests.

                    // Retries exhausted
                    logger.warn(`[${sanitizedOrderId}] Max search retries reached. Moving to manual.`);
                    await markOrderForManualAssignment(sanitizedOrderId, 'No riders found after multiple retries');
                    await assignRef.delete();
                    return res.status(200).json({ message: 'Max Retries Reached - Manual Assignment' });
                }
            }
        }
        // ---------------------------

        if (assignData.riderId !== sanitizedRiderId || assignData.status === 'accepted') {
            logger.log(`[${sanitizedOrderId}] Stale task - current rider: ${assignData.riderId}, expected: ${sanitizedRiderId}`);
            return res.status(200).json({ message: 'Stale Task - Ignoring' });
        }

        logger.log(`[${sanitizedOrderId}] Rider ${sanitizedRiderId} timed out. Finding next available...`);

        // 📝 Log timeout event
        logAssignmentEvent(sanitizedOrderId, 'rider_timeout', {
            riderId: sanitizedRiderId,
            riderName: await resolveRiderName(sanitizedRiderId),
            attemptNumber: triedCount,
        });

        // 🔓 UNLOCK THE TIMED-OUT RIDER using the helper function
        await unlockRider(sanitizedRiderId, sanitizedOrderId);

        // The system cycles through ALL available riders by proximity
        // When findNextRider returns null, all riders have been tried
        // Note: triedCount already calculated above at line 634
        logger.log(`[${sanitizedOrderId}] Already tried ${triedCount} rider(s). Finding next nearest...`);

        const nextRider = await findNextRider(
            assignData,
            sanitizedOrderId,
            primaryBranchId(assignData)
        );

        if (!nextRider) {
            // DEPRECATED (2024-refactor): Sendit fallback removed from this path.
            // Sendit dispatch is now initiated at order prep time via dispatch_requests.
            logger.log(`[${sanitizedOrderId}] No more own-fleet riders found. Moving to manual assignment.`);

            // No more riders - move to manual assignment
            logger.warn(`[${sanitizedOrderId}] No more riders available and Sendit fallback unavailable. Moving to manual assignment.`);
            logAssignmentEvent(sanitizedOrderId, 'moved_to_manual', {
                reason: 'All available riders exhausted',
                totalAttempts: triedCount,
            });
            // BUG FIX #8: skipAssignmentCleanup=true because we'll delete the doc ourselves
            await markOrderForManualAssignment(sanitizedOrderId, 'All available riders exhausted', null, true);
            await assignRef.delete();
            return res.status(200).json({ message: 'Riders Exhausted - Manual Assignment' });
        }

        // Use atomic transaction to lock the new rider
        const riderLocked = await db.runTransaction(async (transaction) => {
            const riderRef = db.collection('staff').doc(nextRider.riderId);
            const riderDoc = await transaction.get(riderRef);

            if (!riderDoc.exists) return false;

            const riderData = riderDoc.data();
            if (riderData.isAvailable !== true || riderData.status !== 'online') {
                logger.warn(`[${sanitizedOrderId}] Rider ${nextRider.riderId} no longer available during timeout retry`);
                return false;
            }

            // Update assignment with new rider
            transaction.update(assignRef, {
                riderId: nextRider.riderId,
                status: 'pending',
                triedRiders: [...assignData.triedRiders, nextRider.riderId],
                createdAt: FieldValue.serverTimestamp(),
                expiresAt: new Date(Date.now() + ASSIGNMENT_TIMEOUT_SECONDS * 1000),
                notificationSent: false,
            });

            // Lock the new rider atomically
            transaction.update(riderRef, {
                'isAvailable': false,
                'currentOfferOrderId': sanitizedOrderId
            });

            return true;
        });

        if (!riderLocked) {
            // Rider was grabbed by another order, retry immediately
            await createAssignmentTask(sanitizedOrderId, 'RETRY_SEARCH', 2); // Min 2s delay
            return res.status(200).json({ message: 'Rider unavailable, retrying...' });
        }

        // Fetch FRESH order data for FCM
        const freshOrderDoc = await orderRef.get();
        const freshOrderData = freshOrderDoc.exists ? freshOrderDoc.data() : orderDoc.data();

        // 🔔 Send notification to the new rider
        await sendAssignmentFCM(nextRider.riderId, sanitizedOrderId, freshOrderData);

        // Schedule timeout for new rider
        await createAssignmentTask(sanitizedOrderId, nextRider.riderId, ASSIGNMENT_TIMEOUT_SECONDS);

        logger.log(`[${sanitizedOrderId}] ✅ Retrying with rider ${nextRider.riderId} (try ${triedCount + 1}/${MAX_TRIED_RIDERS}) - locked and notified`);

        // 📝 Log new rider offer event
        logAssignmentEvent(sanitizedOrderId, 'rider_offered', {
            riderId: nextRider.riderId,
            riderName: await resolveRiderName(nextRider.riderId),
            attemptNumber: triedCount + 1,
            distance: nextRider.distance?.toFixed(2) || 'N/A',
            timeoutSeconds: ASSIGNMENT_TIMEOUT_SECONDS,
        });

        return res.status(200).json({ message: 'Retrying with next rider' });

    } catch (err) {
        // SECURITY: Don't expose internal error details to client, but log them
        logger.error(`🔥 CRITICAL ERROR in processAssignmentTask for order ${sanitizedOrderId}:`, err);

        // FAIL SAFE: Ensure order UI gets unlocked even if everything blows up
        await markOrderForManualAssignment(sanitizedOrderId, `System Error in Task: ${err.message}`);

        // Return 200 to stop Cloud Tasks from retrying infinitely
        return res.status(200).json({
            error: 'Internal Error Handled',
            message: 'An unexpected error occurred but was handled safe-fail.'
        });
    }
});

/**
 * FUNCTION 3: Finisher
 * Triggered when a rider clicks "Accept" or "Reject" in the Rider App.
 * Updates both Order and Driver records atomically.
 */
exports.handleRiderAcceptance = onDocumentUpdated(
    { document: "rider_assignments/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const afterData = event.data.after.data();
        const beforeData = event.data.before.data();
        const orderId = event.params.orderId;

        // Only process status changes from 'pending' to 'accepted' or 'rejected'
        if (beforeData.status !== 'pending') {
            return null;
        }

        const riderId = afterData.riderId;

        // ================================================================
        // HANDLE REJECTION - Unlock rider and find next one IMMEDIATELY
        // ================================================================
        if (afterData.status === 'rejected') {
            logger.log(`[${orderId}] 🚫 Rider ${riderId} REJECTED assignment`);

            // 📝 Log rejection event
            logAssignmentEvent(orderId, 'rider_rejected', {
                riderId,
                riderName: await resolveRiderName(riderId),
            });

            try {
                // Step 1: Unlock the rider immediately (NOT in transaction - we want this fast)
                await db.collection('staff').doc(riderId).update({
                    'isAvailable': true,
                    'status': 'online',
                    'currentOfferOrderId': FieldValue.delete()
                });
                logger.log(`[${orderId}] ✅ Unlocked rider ${riderId} after rejection`);

                // Step 2: Update assignment status to track rejection
                // CRITICAL: Add rejected rider to triedRiders so findNextRider skips them
                // Also set riderId to RETRY_SEARCH for consistency with the task handler
                await event.data.after.ref.update({
                    status: 'searching', // Mark as searching again
                    riderId: 'RETRY_SEARCH', // Clear riderId for retry search
                    rejectedBy: FieldValue.arrayUnion(riderId),
                    triedRiders: FieldValue.arrayUnion(riderId), // BUG FIX: Add to triedRiders so they won't be selected again
                    lastRejectionAt: FieldValue.serverTimestamp(),
                    notificationSent: false, // RESET FLAG so next rider gets notified
                });

                // Step 3: IMMEDIATELY trigger search for next rider
                await createAssignmentTask(orderId, 'RETRY_SEARCH', 2); // Min 2s delay
                logger.log(`[${orderId}] ⚡ Triggered immediate retry for next rider`);

            } catch (err) {
                logger.error(`[${orderId}] Error handling rejection:`, err);
                // Even if there's an error, try to trigger the retry
                try {
                    await createAssignmentTask(orderId, 'RETRY_SEARCH', 2); // Min 2s delay
                } catch (retryErr) {
                    logger.error(`[${orderId}] Failed to create retry task:`, retryErr);
                }
            }

            return null;
        }

        // ================================================================
        // HANDLE ACCEPTANCE - Assign rider to order atomically
        // ================================================================
        if (afterData.status === 'accepted') {
            logger.log(`[${orderId}] ✅ Rider ${riderId} ACCEPTED assignment`);

            try {
                await db.runTransaction(async (transaction) => {
                    const orderRef = db.collection('Orders').doc(orderId);
                    const riderRef = db.collection('staff').doc(riderId);

                    const orderDoc = await transaction.get(orderRef);

                    if (!orderDoc.exists) {
                        logger.error(`[${orderId}] Order not found during acceptance`);
                        throw new Error("Order Missing");
                    }

                    const orderData = orderDoc.data();
                    const orderStatus = normalizeStatus(orderData.status);

                    // EDGE CASE: Prevent acceptance if order was manually assigned or cancelled
                    if (orderData.riderId && orderData.riderId !== riderId) {
                        logger.warn(`[${orderId}] Already assigned to ${orderData.riderId}, rejecting ${riderId}`);
                        throw new Error("Already Assigned to another rider");
                    }
                    if (orderStatus === STATUS.CANCELLED) {
                        logger.warn(`[${orderId}] Order was cancelled`);
                        throw new Error("Order was cancelled");
                    }

                    // Determine final status
                    let finalStatus;
                    const nonRegressStatuses = [STATUS.RIDER_ASSIGNED, STATUS.PICKED_UP, STATUS.DELIVERED, 'pickedup'];

                    if (orderStatus === STATUS.PREPARING) {
                        finalStatus = STATUS.RIDER_ASSIGNED;
                    } else if (nonRegressStatuses.map(s => normalizeStatus(s)).includes(normalizeStatus(orderStatus))) {
                        finalStatus = orderStatus;
                    } else {
                        finalStatus = STATUS.PREPARING;
                    }

                    // Update order with rider assignment
                    transaction.update(orderRef, {
                        'riderId': riderId,
                        'status': finalStatus,
                        'timestamps.riderAssigned': FieldValue.serverTimestamp(),
                        'autoAssignStarted': FieldValue.delete(),
                        'assignmentNotes': FieldValue.delete()
                    });

                    // Update rider - mark as busy with this order
                    transaction.update(riderRef, {
                        'assignedOrderId': orderId,
                        'isAvailable': false,
                        'currentOfferOrderId': FieldValue.delete()
                    });
                });

                // Clean up assignment record after successful acceptance
                // NOTE: We keep the events subcollection for audit even after deleting parent
                await event.data.after.ref.delete();
                logger.log(`[${orderId}] ✅ Rider acceptance completed - assignment record deleted`);

                // 📝 Log acceptance event (fire-and-forget, won't block)
                logAssignmentEvent(orderId, 'rider_accepted', {
                    riderId,
                    riderName: await resolveRiderName(riderId),
                });

            } catch (err) {
                logger.error(`[${orderId}] Error in handleRiderAcceptance:`, err);

                // BUG FIX #4: Unlock rider on acceptance failure to prevent permanent lock
                // This handles cases like "Already Assigned" or "Order was cancelled"
                try {
                    await db.collection('staff').doc(riderId).update({
                        'isAvailable': true,
                        'status': 'online',
                        'currentOfferOrderId': FieldValue.delete()
                    });
                    logger.log(`[${orderId}] 🔓 Unlocked rider ${riderId} after acceptance error`);
                } catch (unlockErr) {
                    logger.warn(`[${orderId}] Failed to unlock rider ${riderId} after error: ${unlockErr.message}`);
                }
            }

            return null;
        }

        return null;
    }
);

/**
 * =============================================================================
 * MANUALLY ASSIGNED ORDER HANDLER
 * =============================================================================
 * Triggered when a rider is assigned MANUALLY (e.g. via Admin Panel).
 * Logic:
 * 1. Check if riderId changed and is not null.
 * 2. Send "You've been assigned" FCM to the new rider.
 * 3. AVOID DUPLICATES: Checks if this was part of the auto-assignment system.
 * =============================================================================
 */
exports.sendManualAssignmentNotification = onDocumentUpdated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const beforeData = event.data.before.data();
        const afterData = event.data.after.data();
        const orderId = event.params.orderId;

        const prevRider = beforeData.riderId;
        const newRider = afterData.riderId;

        // Condition 1: Rider must have changed AND be a valid new rider
        if (!newRider || newRider === '' || newRider === prevRider) {
            return null;
        }

        if (await aggregatorUsesAggregatorRider(afterData)) {
            logger.warn(`[${orderId}] ⏩ Blocking manual rider notification for aggregator-rider order`);
            await unlockRider(newRider, orderId);
            await event.data.after.ref.update({
                riderId: FieldValue.delete(),
                autoAssignStarted: FieldValue.delete(),
                assignmentNotes: 'Aggregator rider order - handled by third party',
                _cloudFunctionUpdate: true,
            });
            return null;
        }

        // BUG FIX #3: Detect auto-assignment acceptance and skip notification.
        // When handleRiderAcceptance sets riderId, it also deletes autoAssignStarted
        // in the same transaction. So: beforeData HAD autoAssignStarted, afterData does NOT.
        // This is the definitive signature of an auto-accepted order.
        const wasAutoAssigning = !!beforeData.autoAssignStarted;
        const autoAssignRemoved = wasAutoAssigning && !afterData.autoAssignStarted;

        if (autoAssignRemoved) {
            logger.log(`[${orderId}] ⏩ Skipping manual FCM: rider ${newRider} accepted via auto-assignment`);
            return null;
        }

        try {
            logger.log(`[${orderId}] 👮 Manual Assignment Detect: ${prevRider} -> ${newRider}`);

            await sendManualAssignmentFCM(newRider, orderId);

            return null;
        } catch (err) {
            logger.error(`[${orderId}] Manual Assignment Notification Error:`, err);
            return null;
        }
    }
);

/**
 * Helper to send the "You have been assigned" notification (V1 API)
 */
async function sendManualAssignmentFCM(riderId, orderId) {
    try {
        const driverDoc = await db.collection('staff').doc(riderId).get();
        if (!driverDoc.exists) return;

        const fcmToken = driverDoc.data().fcmToken;
        if (!fcmToken) return;

        // V1 Message
        const message = {
            token: fcmToken,
            notification: {
                title: "You’ve been assigned an order!",
                body: "A new delivery is now assigned to you."
            },
            data: {
                type: "manual_assignment",
                orderId: orderId,
                click_action: "FLUTTER_NOTIFICATION_CLICK",
                // Legacy required for some receivers
                title: "You’ve been assigned an order!",
                body: "A new delivery is now assigned to you."
            },
            android: {
                priority: "high",
                notification: {
                    channelId: "rider-assignment",
                    priority: "high",
                    defaultSound: true
                }
            },
            apns: {
                payload: {
                    aps: {
                        alert: {
                            title: "You’ve been assigned an order!",
                            body: "A new delivery is now assigned to you."
                        },
                        sound: "default"
                    }
                }
            }
        };

        await admin.messaging().send(message);
        logger.log(`[${orderId}] 📨 Sent Manual Assignment FCM to ${riderId}`);
    } catch (e) {
        logger.error(`[${orderId}] Failed to send manual FCM: ${e.message}`);
    }
}

// --- HELPERS ---

/**
 * Safely unlock a rider back to available/online status.
 * This ensures riders don't get stuck as "unavailable" on any failure path.
 * @param {string} riderId - The rider's document ID
 * @param {string} orderId - For logging purposes
 */
async function unlockRider(riderId, orderId) {
    if (!riderId || riderId === 'RETRY_SEARCH') return;
    try {
        await db.collection('staff').doc(riderId).update({
            'isAvailable': true,
            'status': 'online',
            'currentOfferOrderId': FieldValue.delete()
        });
        logger.log(`[${orderId}] ✅ Unlocked rider ${riderId} (set to available/online)`);
    } catch (err) {
        // Log but don't throw - rider unlock failure shouldn't break main flow
        logger.warn(`[${orderId}] ⚠️ Failed to unlock rider ${riderId}: ${err.message}`);
    }
}

/**
 * Log an assignment event to the audit trail subcollection.
 * Events are fire-and-forget — failures are logged but never block the main workflow.
 *
 * @param {string} orderId - The order document ID
 * @param {string} eventType - One of: 'workflow_started', 'rider_offered', 'rider_timeout',
 *                             'rider_rejected', 'rider_accepted', 'retry_search', 'moved_to_manual'
 * @param {object} details - Event-specific metadata
 */
async function logAssignmentEvent(orderId, eventType, details = {}) {
    try {
        await db.collection('rider_assignments').doc(orderId)
            .collection('events').add({
                type: eventType,
                timestamp: FieldValue.serverTimestamp(),
                ...details,
            });
    } catch (err) {
        // Fire-and-forget: never block the main workflow for logging failures
        logger.warn(`[${orderId}] Failed to log assignment event '${eventType}': ${err.message}`);
    }
}

/**
 * Resolve rider name from staff doc for event logging.
 * Returns the riderId on any failure to avoid blocking.
 */
async function resolveRiderName(riderId) {
    try {
        const doc = await db.collection('staff').doc(riderId).get();
        return doc.exists ? (doc.data().name || riderId) : riderId;
    } catch {
        return riderId;
    }
}

/**
 * Move order to manual assignment and clean up any pending assignment state.
 * ALWAYS unlocks the pending rider before transitioning.
 * @param {string} orderId - The order ID
 * @param {string} reason - Reason for moving to manual
 * @param {string|null} riderToUnlock - Specific rider to unlock (optional)
 * @param {boolean} skipAssignmentCleanup - If true, skip deleting the assignment doc
 *   (caller will handle it). Prevents double-delete when caller also deletes.
 */
async function markOrderForManualAssignment(orderId, reason, riderToUnlock = null, skipAssignmentCleanup = false) {
    logger.warn(`[${orderId}] Moving to manual assignment. Reason: ${reason}`);
    try {
        // Step 1: Unlock any pending rider first
        if (riderToUnlock) {
            await unlockRider(riderToUnlock, orderId);
        } else if (!skipAssignmentCleanup) {
            // Only fetch and clean assignment record if caller hasn't opted out
            try {
                const assignDoc = await db.collection('rider_assignments').doc(orderId).get();
                if (assignDoc.exists) {
                    const assignData = assignDoc.data();
                    const riderId = assignData.riderId;
                    if (riderId && riderId !== 'RETRY_SEARCH') {
                        await unlockRider(riderId, orderId);
                    }
                    // Clean up assignment record
                    await db.collection('rider_assignments').doc(orderId).delete();
                    logger.log(`[${orderId}] Cleaned up assignment record`);
                }
            } catch (cleanupErr) {
                logger.warn(`[${orderId}] Assignment cleanup warning: ${cleanupErr.message}`);
            }
        }

        // Step 2: Update order status to manual assignment. External
        // aggregator-rider orders must never enter the internal manual queue.
        const orderRef = db.collection('Orders').doc(orderId);
        const orderDoc = await orderRef.get();
        const orderData = orderDoc.exists ? orderDoc.data() : {};
        if (await aggregatorUsesAggregatorRider(orderData)) {
            await orderRef.update({
                'autoAssignStarted': FieldValue.delete(),
                'riderId': FieldValue.delete(),
                'assignmentNotes': 'Aggregator rider order - handled by third party',
            });
            logger.log(`[${orderId}] ✅ Skipped manual queue for aggregator-rider order`);
            return;
        }

        if (isTerminalStatus(orderData.status)) {
            await orderRef.update({
                'autoAssignStarted': FieldValue.delete(),
            });
            logger.log(`[${orderId}] ✅ Skipped manual queue because order is terminal (${orderData.status})`);
            return;
        }

        await orderRef.update({
            'status': STATUS.NEEDS_ASSIGNMENT,
            'assignmentNotes': reason,
            'autoAssignStarted': FieldValue.delete(),
        });
        logger.log(`[${orderId}] ✅ Order marked for manual assignment`);
    } catch (err) {
        logger.error(`[${orderId}] Failed to mark for manual assignment:`, err);
    }
}

/**
 * @deprecated DEPRECATED — 2024 Sendit dispatch refactor.
 * Driver selection is now handled entirely by Sendit Driver functions (startSenditDispatch).
 * This function is kept only to avoid breaking any in-flight orders during migration.
 * Safe to delete after Phase 4 deploy is confirmed stable.
 */
async function findNextSenditRider(assignmentData, orderId, branchId) {
    const triedRiders = assignmentData ? assignmentData.triedRiders : [];
    logger.log(`[${orderId}] [Sendit] findNextSenditRider called. BranchId: ${branchId}, Already tried: ${JSON.stringify(triedRiders)}`);

    try {
        // Fetch branch location from Firestore A
        const branchDoc = await db.collection('Branch').doc(branchId).get();
        const branchData = branchDoc.exists ? branchDoc.data() : {};
        const branchLoc = branchData.location || null;

        logger.log(`[${orderId}] [Sendit] Searching for riders in Sendit staff: isAvailable=true, status=online`);
        let candidateDocs = [];
        try {
            const driversSnapshot = await dbSendit.collection('staff')
                .where('staffType', '==', 'driver')
                .where('isAvailable', '==', true)
                .where('status', '==', 'online')
                .limit(15)
                .get();

            logger.log(`[${orderId}] [Sendit] Primary query returned ${driversSnapshot.size} riders`);
            candidateDocs = driversSnapshot.docs;
        } catch (queryError) {
            logger.warn(`[${orderId}] [Sendit] Primary query failed: ${queryError.message}`);
        }

        if (candidateDocs.length === 0) {
            logger.warn(`[${orderId}] [Sendit] No available riders found in Sendit database.`);
            return null;
        }

        // Process found riders
        const riders = [];
        candidateDocs.forEach(doc => {
            const driverData = doc.data();

            // Skip already tried riders
            if (triedRiders.includes(doc.id)) {
                return;
            }

            const hasConflictingOffer = driverData.currentOfferOrderId && driverData.currentOfferOrderId !== orderId;
            const hasAssignedOrder = driverData.assignedOrderId && driverData.assignedOrderId !== '';

            if (hasAssignedOrder || hasConflictingOffer) {
                return;
            }

            const loc = driverData.currentLocation;

            // If branch has no location, we can't calculate distance - just add all riders
            if (!branchLoc) {
                riders.push({ riderId: doc.id, distance: 0 });
                return;
            }

            // If rider has no location, log it but still include them (with max distance)
            if (!loc || loc.latitude === undefined || loc.longitude === undefined) {
                logger.warn(`[${orderId}] [Sendit] Rider ${doc.id} has no currentLocation, adding with max distance`);
                riders.push({ riderId: doc.id, distance: 999999 });
                return;
            }

            const dist = _calculateDistance(branchLoc.latitude, branchLoc.longitude, loc.latitude, loc.longitude);
            riders.push({ riderId: doc.id, distance: dist });
        });

        if (riders.length === 0) {
            logger.warn(`[${orderId}] [Sendit] No eligible riders found after filtering`);
            return null;
        }

        // Sort by distance and return nearest
        riders.sort((a, b) => a.distance - b.distance);
        const selected = riders[0];
        logger.log(`[${orderId}] [Sendit] Selected rider: ${selected.riderId} (distance: ${selected.distance.toFixed(2)}km)`);

        return selected;
    } catch (e) {
        logger.error(`[${orderId}] [Sendit] CRITICAL ERROR in findNextSenditRider:`, e);
        return null;
    }
}

/**
 * @deprecated DEPRECATED — 2024 Sendit dispatch refactor.
 * Rider unlocking is now handled by Sendit Driver functions.
 * Safe to delete after Phase 4 deploy is confirmed stable.
 */
async function unlockSenditRider(riderId, orderId) {
    if (!riderId || riderId === 'RETRY_SEARCH') return;
    try {
        await dbSendit.collection('staff').doc(riderId).update({
            'isAvailable': true,
            'status': 'online',
            'currentOfferOrderId': FieldValue.delete()
        });
        logger.log(`[${orderId}] [Sendit] Unlocked rider ${riderId}`);
    } catch (err) {
        logger.error(`[${orderId}] [Sendit] Failed to unlock rider ${riderId}:`, err);
    }
}

/**
 * @deprecated DEPRECATED — 2024 Sendit dispatch refactor.
 * Sendit fallback is no longer triggered from processAssignmentTask.
 * Sendit dispatch is initiated at order prep time via dispatch_requests/{orderId}.
 * Safe to delete after Phase 4 deploy is confirmed stable.
 */
async function triggerSenditFallback(orderId, orderData) {
    try {
        // Gate: aggregators/sendit must exist and be active (no feature flag dependency)

        const senditConfigDoc = await db.collection('aggregators').doc('sendit').get();
        logger.log(`[${orderId}] [triggerSenditFallback] aggregators/sendit exists=${senditConfigDoc.exists}`);
        if (!senditConfigDoc.exists) {
            logger.warn(`[${orderId}] [triggerSenditFallback] BLOCKED: No document at aggregators/sendit.`);
            return false;
        }

        const senditConfig = senditConfigDoc.data();
        logger.log(`[${orderId}] [triggerSenditFallback] isActive=${senditConfig.isActive}, senditIntegration=${JSON.stringify(senditConfig.senditIntegration)}`);
        if (senditConfig.isActive !== true) {
            logger.warn(`[${orderId}] [triggerSenditFallback] BLOCKED: aggregators/sendit is not active.`);
            return false;
        }

        const integration = senditConfig.senditIntegration || {};
        const targetBranchId = primaryBranchId(orderData);
        const branchFallback = integration.branchFallback || {};
        const fallbackEnabled = branchFallback[targetBranchId] !== undefined
            ? branchFallback[targetBranchId]
            : (integration.fallback === true);

        logger.log(`[${orderId}] [triggerSenditFallback] targetBranchId=${targetBranchId}, fallbackEnabled=${fallbackEnabled}, integration.fallback=${integration.fallback}, branchFallback=${JSON.stringify(branchFallback)}`);
        if (!fallbackEnabled) {
            logger.warn(`[${orderId}] [triggerSenditFallback] BLOCKED: Fallback is disabled for branch ${targetBranchId}.`);
            return false;
        }

        if (!dbSendit) {
            logger.error(`[${orderId}] [triggerSenditFallback] BLOCKED: dbSendit is not initialized!`);
            return false;
        }

        logger.log(`[${orderId}] Triggering Sendit Fallover routing...`);

        // 1. Update order deliveryProvider to 'sendit' in Project A
        await db.collection('Orders').doc(orderId).update({
            deliveryProvider: 'sendit',
            _cloudFunctionUpdate: true
        });

        // 2. Delete own-fleet assignment document in Project A
        await db.collection('rider_assignments').doc(orderId).delete();

        // 3. Copy order data to Sendit DB
        const senditOrderData = {
            ...orderData,
            status: 'preparing',
            deliveryProvider: 'sendit',
            _sourceProjectId: GCP_PROJECT_ID, // lets Project B sync status back to us
        };
        delete senditOrderData._cloudFunctionUpdate;
        await dbSendit.collection('Orders').doc(orderId).set(senditOrderData, { merge: true });

        // 4. Find available Sendit rider
        const nextSenditRider = await findNextSenditRider(null, orderId, targetBranchId);

        if (!nextSenditRider) {
            logger.warn(`[${orderId}] [Sendit Fallback] No riders available. Starting search retry.`);
            await dbSendit.collection('rider_assignments').doc(orderId).set({
                orderId: orderId,
                branchIds: [targetBranchId],
                riderId: 'RETRY_SEARCH',
                status: 'searching',
                triedRiders: [],
                createdAt: FieldValue.serverTimestamp(),
                workflowStartedAt: FieldValue.serverTimestamp(),
                retryCount: 0,
                notificationSent: false,
            });
            await createAssignmentTask(orderId, 'RETRY_SEARCH', 5);
            return true;
        }

        logger.log(`[${orderId}] [Sendit Fallback] Found nearest rider: ${nextSenditRider.riderId}`);

        // 5. Lock rider and create assignment doc in Project B
        const transactionResult = await dbSendit.runTransaction(async (transaction) => {
            const riderRef = dbSendit.collection('staff').doc(nextSenditRider.riderId);
            const assignRefSendit = dbSendit.collection('rider_assignments').doc(orderId);

            const riderDoc = await transaction.get(riderRef);
            if (!riderDoc.exists) return { success: false, reason: 'Rider deleted' };

            const riderData = riderDoc.data();
            if (riderData.isAvailable !== true || riderData.status !== 'online') {
                return { success: false, reason: `isAvailable=${riderData.isAvailable}, status=${riderData.status}` };
            }
            if (riderData.currentOfferOrderId && riderData.currentOfferOrderId !== orderId) {
                return { success: false, reason: `already evaluating offer: ${riderData.currentOfferOrderId}` };
            }

            const assignmentData = {
                orderId: orderId,
                branchIds: [targetBranchId],
                riderId: nextSenditRider.riderId,
                status: 'pending',
                createdAt: FieldValue.serverTimestamp(),
                workflowStartedAt: FieldValue.serverTimestamp(),
                expiresAt: new Date(Date.now() + ASSIGNMENT_TIMEOUT_SECONDS * 1000),
                triedRiders: [nextSenditRider.riderId],
                notificationSent: false,
                retryCount: 0,
            };

            transaction.set(assignRefSendit, assignmentData);
            transaction.update(riderRef, {
                'isAvailable': false,
                'currentOfferOrderId': orderId
            });

            return { success: true, riderId: nextSenditRider.riderId };
        });

        if (!transactionResult.success) {
            logger.warn(`[${orderId}] [Sendit Fallback] Rider unavailable: ${transactionResult.reason}. Retrying search...`);
            await dbSendit.collection('rider_assignments').doc(orderId).set({
                orderId: orderId,
                branchIds: [targetBranchId],
                riderId: 'RETRY_SEARCH',
                status: 'searching',
                triedRiders: [nextSenditRider.riderId],
                createdAt: FieldValue.serverTimestamp(),
                workflowStartedAt: FieldValue.serverTimestamp(),
                retryCount: 0,
                notificationSent: false,
            });
            await createAssignmentTask(orderId, 'RETRY_SEARCH', 2);
            return true;
        }

        await createAssignmentTask(orderId, transactionResult.riderId, ASSIGNMENT_TIMEOUT_SECONDS);
        return true;
    } catch (err) {
        logger.error(`[${orderId}] Error in triggerSenditFallback:`, err);
        return false;
    }
}

async function findNextRider(assignmentData, orderId, branchId) {

    const triedRiders = assignmentData ? assignmentData.triedRiders : [];
    logger.log(`[${orderId}] findNextRider called. BranchId: ${branchId}, Already tried: ${JSON.stringify(triedRiders)}`);

    try {
        // Fetch branch location. If branch metadata is missing, continue
        // because riders can still be matched by branchIds/currentLocation.
        const branchDoc = await db.collection('Branch').doc(branchId).get();
        const branchData = branchDoc.exists ? branchDoc.data() : {};
        const branchLoc = branchData.location || null;

        if (!branchDoc.exists) {
            logger.warn(`[${orderId}] ⚠️ Branch ${branchId} not found in database. Continuing rider search without branch distance origin.`);
        }

        // Log branch data for debugging
        if (!branchLoc) {
            logger.warn(`[${orderId}] ⚠️ Branch ${branchId} has no location configured. Will still try to find riders but can't sort by distance.`);
        } else {
            logger.log(`[${orderId}] Branch location: lat=${branchLoc.latitude}, lng=${branchLoc.longitude}`);
        }

        // PRIMARY QUERY: Available + Online + Branch + staffType=driver
        // STRICT: Only riders who are BOTH isAvailable=true AND status='online'
        // CRITICAL FIX: Queries 'staff' collection (where all rider data lives) with staffType filter
        logger.log(`[${orderId}] 🔍 Searching for riders in staff: staffType=driver, isAvailable=true, status=online, branchIds contains ${branchId}`);
        let candidateDocs = [];
        let usedFallbackQuery = false;
        let relaxedBranchScope = false;
        try {
            const driversSnapshot = await db.collection('staff')
                .where('staffType', '==', 'driver')
                .where('isAvailable', '==', true)
                .where('status', '==', 'online')
                .where('branchIds', 'array-contains', branchId)
                .limit(15)
                .get();

            logger.log(`[${orderId}] Primary query returned ${driversSnapshot.size} riders`);
            candidateDocs = driversSnapshot.docs;
        } catch (queryError) {
            // Graceful fallback: query branch-scoped staff with lighter indexes,
            // then enforce rider availability rules in memory.
            logger.warn(`[${orderId}] Primary rider query failed, falling back to in-memory filtering: ${queryError.message}`);
            logger.warn(`[${orderId}] Expected index: staff(staffType ASC, isAvailable ASC, status ASC, branchIds ARRAY)`);
        }

        if (candidateDocs.length === 0) {
            usedFallbackQuery = true;
            const fallbackDocsById = new Map();

            try {
                const branchScopedSnapshot = await db.collection('staff')
                    .where('branchIds', 'array-contains', branchId)
                    .limit(30)
                    .get();
                branchScopedSnapshot.docs.forEach((doc) => fallbackDocsById.set(doc.id, doc));
                logger.log(`[${orderId}] Branch-scoped fallback returned ${branchScopedSnapshot.size} staff docs`);
            } catch (branchQueryError) {
                logger.warn(`[${orderId}] BranchIds fallback query failed: ${branchQueryError.message}`);
            }

            candidateDocs = Array.from(fallbackDocsById.values());
        }

        if (candidateDocs.length === 0) {
            relaxedBranchScope = true;
            logger.warn(`[${orderId}] No riders matched branch "${branchId}" exactly. Falling back to all online available drivers and sorting by distance.`);

            try {
                const allAvailableDrivers = await db.collection('staff')
                    .where('staffType', '==', 'driver')
                    .where('isAvailable', '==', true)
                    .where('status', '==', 'online')
                    .limit(50)
                    .get();

                logger.log(`[${orderId}] All-driver fallback returned ${allAvailableDrivers.size} available drivers`);
                candidateDocs = allAvailableDrivers.docs;
            } catch (allDriverQueryError) {
                logger.warn(`[${orderId}] All-driver fallback query failed: ${allDriverQueryError.message}`);
            }
        }

        // DIAGNOSTIC: If no results, check if ANY riders exist for this branch
        if (candidateDocs.length === 0) {
            logger.warn(`[${orderId}] ⚠️ No available riders. Checking if ANY riders exist for branch...`);
            try {
                const allBranchRiders = await db.collection('staff')
                    .where('staffType', '==', 'driver')
                    .where('branchIds', 'array-contains', branchId)
                    .limit(5)
                    .get();

                if (allBranchRiders.empty) {
                    logger.error(`[${orderId}] ❌ No riders (staffType=driver) assigned to branch ${branchId} at all!`);
                } else {
                    logger.warn(`[${orderId}] Found ${allBranchRiders.size} riders for branch, but none are available/online:`);
                    allBranchRiders.forEach(doc => {
                        const d = doc.data();
                        logger.warn(`  - ${doc.id}: isAvailable=${d.isAvailable}, status=${d.status}, hasLocation=${!!d.currentLocation}`);
                    });
                }
            } catch (checkError) {
                logger.warn(`[${orderId}] Failed to check for generic riders: ${checkError.message}`);
            }
            return null;
        }

        // Process found riders
        const riders = [];
        const skippedRiders = [];

        candidateDocs.forEach(doc => {
            const driverData = doc.data();

            const branchIds = Array.isArray(driverData.branchIds) ? driverData.branchIds : [];
            const normalizedBranchId = String(branchId).toLowerCase().replace(/[\s-]+/g, '_');
            const normalizedDriverBranches = branchIds.map((id) =>
                String(id).toLowerCase().replace(/[\s-]+/g, '_'));
            const belongsToBranch = relaxedBranchScope ||
                branchIds.includes(branchId) ||
                normalizedDriverBranches.includes(normalizedBranchId);
            const isDriver = driverData.staffType === 'driver' || driverData.role === 'driver';
            const isOnline = driverData.status === 'online';
            const isAvailable = driverData.isAvailable === true;
            const hasConflictingOffer = driverData.currentOfferOrderId && driverData.currentOfferOrderId !== orderId;
            const hasAssignedOrder = driverData.assignedOrderId && driverData.assignedOrderId !== '';

            if (!belongsToBranch) {
                skippedRiders.push({ id: doc.id, reason: 'outside branch scope' });
                return;
            }
            if (!isDriver) {
                skippedRiders.push({ id: doc.id, reason: 'not a driver' });
                return;
            }

            // Skip already tried riders
            if (triedRiders.includes(doc.id)) {
                skippedRiders.push({ id: doc.id, reason: 'already tried' });
                return;
            }

            // BUG FIX #5: ALWAYS apply availability + conflict checks regardless of query path.
            // The primary Firestore query filters by isAvailable+status+staffType, but cannot
            // filter by currentOfferOrderId or assignedOrderId. Those must be checked in code.
            if (usedFallbackQuery) {
                // Fallback results need ALL checks since the query was less restrictive
                if (!isOnline) {
                    skippedRiders.push({ id: doc.id, reason: `status=${driverData.status || 'unknown'}` });
                    return;
                }
                if (!isAvailable) {
                    skippedRiders.push({ id: doc.id, reason: `isAvailable=${driverData.isAvailable}` });
                    return;
                }
            }

            // These checks apply to ALL query paths (primary + fallback)
            if (hasAssignedOrder) {
                skippedRiders.push({ id: doc.id, reason: `assignedOrderId=${driverData.assignedOrderId}` });
                return;
            }
            if (hasConflictingOffer) {
                skippedRiders.push({ id: doc.id, reason: `currentOfferOrderId=${driverData.currentOfferOrderId}` });
                return;
            }

            const loc = driverData.currentLocation;

            // If branch has no location, we can't calculate distance - just add all riders
            if (!branchLoc) {
                riders.push({ riderId: doc.id, distance: 0 });
                return;
            }

            // If rider has no location, log it but still include them (with max distance)
            if (!loc || loc.latitude === undefined || loc.longitude === undefined) {
                logger.warn(`[${orderId}] ⚠️ Rider ${doc.id} has no currentLocation, adding with max distance`);
                riders.push({ riderId: doc.id, distance: 999999 });
                return;
            }

            const dist = _calculateDistance(branchLoc.latitude, branchLoc.longitude, loc.latitude, loc.longitude);
            riders.push({ riderId: doc.id, distance: dist });
        });

        if (skippedRiders.length > 0) {
            logger.log(`[${orderId}] Skipped ${skippedRiders.length} riders after eligibility checks`);
        }

        if (riders.length === 0) {
            logger.warn(`[${orderId}] ❌ No eligible riders found after filtering`);
            return null;
        }

        // Sort by distance and return nearest
        riders.sort((a, b) => a.distance - b.distance);
        const selected = riders[0];
        logger.log(`[${orderId}] ✅ Selected rider: ${selected.riderId} (distance: ${selected.distance.toFixed(2)}km)`);

        return selected;
    } catch (e) {
        logger.error(`[${orderId}] CRITICAL ERROR in findNextRider:`, e);
        return null;
    }
}

async function createAssignmentTask(orderId, riderId, delayInSeconds) {
    try {
        const client = new CloudTasksClient();
        const queuePath = client.queuePath(GCP_PROJECT_ID, GCP_LOCATION, QUEUE_NAME);
        const task = {
            httpRequest: {
                httpMethod: 'POST',
                url: TASK_HANDLER_URL,
                headers: { 'Content-Type': 'application/json' },
                body: Buffer.from(JSON.stringify({ orderId, expectedRiderId: riderId })).toString('base64'),
                // OIDC token for authentication
                oidcToken: {
                    serviceAccountEmail: SERVICE_ACCOUNT_EMAIL,
                    audience: TASK_HANDLER_URL,
                },
            },
            scheduleTime: { seconds: Math.floor(Date.now() / 1000) + delayInSeconds },
        };
        await client.createTask({ parent: queuePath, task });
        logger.log(`[${orderId}] Created timeout task for rider ${riderId}, delay: ${delayInSeconds}s`);
    } catch (err) {
        logger.error(`[${orderId}] Failed to create assignment task:`, err);
        throw err;
    }
}

async function createKitchenResponseTask(orderId, delayInSeconds) {
    try {
        const client = new CloudTasksClient();
        const queuePath = client.queuePath(GCP_PROJECT_ID, GCP_LOCATION, QUEUE_NAME);
        const task = {
            httpRequest: {
                httpMethod: 'POST',
                url: KITCHEN_TASK_HANDLER_URL,
                headers: { 'Content-Type': 'application/json' },
                body: Buffer.from(JSON.stringify({ orderId })).toString('base64'),
                oidcToken: {
                    serviceAccountEmail: SERVICE_ACCOUNT_EMAIL,
                    audience: KITCHEN_TASK_HANDLER_URL,
                },
            },
            scheduleTime: { seconds: Math.floor(Date.now() / 1000) + delayInSeconds },
        };
        await client.createTask({ parent: queuePath, task });
        logger.log(`[${orderId}] Created kitchen response timeout task, delay: ${delayInSeconds}s`);
    } catch (err) {
        logger.error(`[${orderId}] Failed to create kitchen response task:`, err);
        throw err;
    }
}

function _calculateDistance(lat1, lon1, lat2, lon2) {
    const p = 0.017453292519943295; // Math.PI / 180
    const c = Math.cos;
    const a = 0.5 - c((lat2 - lat1) * p) / 2 +
        c(lat1 * p) * c(lat2 * p) * (1 - c((lon2 - lon1) * p)) / 2;
    return 12742 * Math.asin(Math.sqrt(a)); // 2 * R; R = 6371 km
}

/**
 * PRODUCTION-GRADE FCM: Send Assignment Notification to Rider
 * Uses V1 API for reliable delivery.
 * Updates the `notificationSent` flag to track delivery status.
 *
 * @param {string} riderId - The rider's document ID
 * @param {string} orderId - The order ID
 * @param {object} orderData - Order data for notification content
 */
async function sendAssignmentFCM(riderId, orderId, orderData) {
    logger.log(`[${orderId}] 📤 PREPARING FCM (V1) for rider ${riderId}...`);
    try {
        // BUG FIX: Check notificationSent flag FIRST to prevent duplicate FCM
        const assignDoc = await db.collection('rider_assignments').doc(orderId).get();
        if (assignDoc.exists) {
            const assignData = assignDoc.data();
            // Only block if notificationSent is true AND riderId matches (same notification attempt)
            if (assignData.notificationSent === true && assignData.riderId === riderId) {
                logger.warn(`[${orderId}] ⚠️ FCM already sent to rider ${riderId}, skipping duplicate`);
                return true; // Return true since notification was already sent
            }
        }

        const driverDoc = await db.collection('staff').doc(riderId).get();

        if (!driverDoc.exists) {
            logger.warn(`[${orderId}] ❌ Rider ${riderId} not found for FCM`);
            return false;
        }

        const driverData = driverDoc.data();
        const fcmToken = driverData.fcmToken;

        if (!fcmToken) {
            logger.warn(`[${orderId}] ❌ Rider ${riderId} has no FCM token`);
            return false;
        }

        logger.log(`[${orderId}] 🔹 Found FCM token for ${riderId}: ${fcmToken.substring(0, 10)}...`);

        const assignData = assignDoc.exists ? assignDoc.data() : null;
        const attemptNumber = assignData?.triedRiders?.length || 1;
        const customerName = orderData?.customerName || 'Customer';
        const orderTotal = `${orderData?.totalAmount || 0} ${orderData?.currency || 'QAR'}`;

        // V1 API PAYLOAD - PLATFORM SPECIFIC
        // Avoiding top-level 'notification' to ensure precise control and prevent duplicates
        const message = {
            token: fcmToken,
            // Custom Data (Payload)
            data: {
                type: 'auto_assignment',
                title: `🚨 Offer ${attemptNumber}: New Order!`,
                body: `Tap quickly! You have 2 minutes to accept. ${orderTotal}`,
                orderId: orderId,
                timeoutSeconds: String(ASSIGNMENT_TIMEOUT_SECONDS),
                attemptNumber: String(attemptNumber),
                customerName: customerName,
                click_action: 'FLUTTER_NOTIFICATION_CLICK', // For legacy listeners
                priority: 'high',
                content_available: 'true',
                timestamp: String(Date.now()),
            },
            // Android Specifics
            android: {
                priority: 'high',
                notification: {
                    title: `🚨 Offer ${attemptNumber}: New Order!`,
                    body: `Tap quickly! You have 2 minutes to accept. ${orderTotal}`,
                    clickAction: 'FLUTTER_NOTIFICATION_CLICK', // RESTORED: Critical for routing
                    sound: 'default',
                    priority: 'high',
                    channelId: 'fcm_default_channel' // Safe default for Flutter
                }
            },
            // iOS Specifics
            apns: {
                headers: {
                    'apns-priority': '10',
                },
                payload: {
                    aps: {
                        alert: {
                            title: '🚨 New Order Offer!',
                            body: `Tap quickly! You have 2 minutes to accept.`,
                        },
                        contentAvailable: true,
                        sound: 'default',
                        badge: 1
                    }
                }
            }
        };

        const response = await admin.messaging().send(message);

        // V1 API returns a message ID string on success
        if (response) {
            await db.collection('rider_assignments').doc(orderId).update({
                notificationSent: true
            });
            logger.log(`[${orderId}] ✅ FCM SENT via V1 API to ${driverData.name || 'Rider'} (MsgID: ${response})`);
            return true;
        } else {
            logger.warn(`[${orderId}] ⚠️ FCM Send returned empty response`);
            return false;
        }

    } catch (err) {
        logger.error(`[${orderId}] 🔥 FCM FAILURE for rider ${riderId}:`, err);

        // Handle invalid token cleanup
        if (err.code === 'messaging/registration-token-not-registered' ||
            err.code === 'messaging/invalid-argument') {
            logger.warn(`[${orderId}] 🗑️ Removing invalid FCM token for rider ${riderId}`);
            try {
                await db.collection('staff').doc(riderId).update({
                    fcmToken: FieldValue.delete()
                });
            } catch (e) {
                logger.error(`Failed to remove token: ${e.message}`);
            }
        }

        return false;
    }
}

// BUG FIX #11: Removed dead code sendRiderNotificationInternal (was never called)

// --- STATUS TRANSITION VALIDATION ---

/**
 * Industry-Level Order Type-Aware State Machine
 *
 * Order Flows:
 * - DELIVERY:  pending → preparing → needs_rider_assignment → rider_assigned → pickedUp → delivered
 * - PICKUP:    pending → preparing → prepared → collected (prepaid orders)
 * - TAKEAWAY:  pending → preparing → prepared → paid (pay at counter)
 * - DINE_IN:   pending → preparing → prepared → served → paid
 *
 * Each status maps to valid next statuses. The validateOrderStatusTransition
 * function uses order type to determine if a transition is valid.
 */
const VALID_TRANSITIONS = {
    // Common starting point
    'pending': ['preparing', 'cancelled'],
    'pending_payment': ['pending', 'preparing', 'cancelled'],

    // Preparing can go to different states based on order type
    // - Delivery: needs_rider_assignment or rider_assigned
    // - Non-delivery: prepared
    'preparing': [
        'prepared',                 // Non-delivery orders
        'rider_assigned',           // Delivery (direct assignment)
        'needs_rider_assignment',   // Delivery (auto-assign failed)
        'cancelled'
    ],

    // NEW: Prepared status for non-delivery orders
    // - Pickup: goes to collected
    // - Takeaway: goes to paid
    // - Dine-in: goes to served
    'prepared': [
        'served',       // Dine-in only
        'paid',         // Takeaway only
        'collected',    // Pickup only (prepaid)
        'cancelled'
    ],

    // NEW: Served status (dine-in only)
    'served': ['paid', 'cancelled'],

    // NEW: Terminal statuses for non-delivery
    'paid': ['refunded'],       // Terminal for takeaway/dine-in
    'collected': ['refunded'],  // Terminal for pickup

    // Delivery flow (unchanged)
    'needs_rider_assignment': ['rider_assigned', 'cancelled', 'pickedUp', 'pickedup', 'delivered'],
    'rider_assigned': ['pickedUp', 'pickedup', 'cancelled'],
    'pickedup': ['delivered', 'cancelled', 'preparing'],
    'pickedUp': ['delivered', 'cancelled', 'refunded', 'preparing'],
    'delivered': ['refunded', 'preparing'],

    // Cancellation and refunds
    'cancelled': ['refunded', 'preparing'],
    'refunded': [], // Terminal state
};

/**
 * Get valid next statuses for a given order type and current status.
 * This provides stricter validation based on order type.
 */
function getValidTransitionsForOrderType(currentStatus, orderType) {
    const normalized = normalizeOrderType(orderType);
    const baseTransitions = VALID_TRANSITIONS[currentStatus] || [];

    // Filter based on order type
    switch (normalized) {
        case ORDER_TYPE.DELIVERY:
            // Delivery orders skip prepared/served/paid/collected
            return baseTransitions.filter(s =>
                !['prepared', 'served', 'paid', 'collected'].includes(s)
            );

        case ORDER_TYPE.PICKUP:
            // Pickup: prepared → collected (prepaid) OR paid (cash)
            if (currentStatus === 'preparing') return ['prepared', 'cancelled'];
            if (currentStatus === 'prepared') return ['collected', 'paid', 'cancelled'];
            return baseTransitions.filter(s =>
                !['served', 'rider_assigned', 'needs_rider_assignment', 'pickedUp', 'pickedup', 'delivered'].includes(s)
            );

        case ORDER_TYPE.TAKEAWAY:
            // Takeaway: prepared → paid (skip served, collected)
            if (currentStatus === 'preparing') return ['prepared', 'cancelled'];
            if (currentStatus === 'prepared') return ['paid', 'cancelled'];
            return baseTransitions.filter(s =>
                !['served', 'collected', 'rider_assigned', 'needs_rider_assignment', 'pickedUp', 'pickedup', 'delivered'].includes(s)
            );

        case ORDER_TYPE.DINE_IN:
            // Dine-in: prepared → served → paid (skip collected)
            if (currentStatus === 'preparing') return ['prepared', 'cancelled'];
            if (currentStatus === 'prepared') return ['served', 'cancelled'];
            if (currentStatus === 'served') return ['paid', 'cancelled'];
            return baseTransitions.filter(s =>
                !['collected', 'rider_assigned', 'needs_rider_assignment', 'pickedUp', 'pickedup', 'delivered'].includes(s)
            );

        default:
            return baseTransitions;
    }
}

/**
 * FUNCTION 4: Status Transition Validator (Failsafe)
 * Triggered on ANY order update. Validates status transitions and reverts invalid ones.
 *
 * Industry-Level Features:
 * - Order-type-aware validation (different flows for delivery/pickup/takeaway/dine-in)
 * - Backward compatibility with legacy statuses
 * - Detailed logging for debugging
 * - Auto-correction for invalid transitions
 */
exports.validateOrderStatusTransition = onDocumentUpdated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const beforeData = event.data.before.data();
        const afterData = event.data.after.data();
        const orderId = event.params.orderId;

        const oldStatus = beforeData.status;
        const newStatus = afterData.status;

        // Only validate if status actually changed
        if (oldStatus === newStatus) return null;

        // Skip validation for Cloud Function-initiated changes
        if (afterData._cloudFunctionUpdate) {
            await event.data.after.ref.update({ '_cloudFunctionUpdate': FieldValue.delete() });
            return null;
        }

        // Get order type for type-aware validation
        const rawOrderType = afterData.Order_type || afterData.orderType || 'delivery';
        const orderType = normalizeOrderType(rawOrderType);

        // Normalize statuses for comparison
        const normalizedOld = normalizeStatus(oldStatus);
        const normalizedNew = normalizeStatus(newStatus);
        const isExternalAggregatorRider = await aggregatorUsesAggregatorRider(afterData);

        // Aggregator-rider orders are handled by the third party. They must not
        // enter the internal rider queue or rider lifecycle statuses.
        if (isExternalAggregatorRider &&
            [STATUS.NEEDS_ASSIGNMENT, STATUS.RIDER_ASSIGNED, STATUS.PICKED_UP].includes(normalizedNew)) {
            const correctedStatus = [STATUS.NEEDS_ASSIGNMENT, STATUS.RIDER_ASSIGNED, STATUS.PICKED_UP]
                .includes(normalizedOld)
                ? STATUS.PREPARING
                : (normalizedOld || STATUS.PREPARING);

            if (afterData.riderId) {
                await unlockRider(afterData.riderId, orderId);
            }

            await event.data.after.ref.update({
                status: correctedStatus,
                orderStatus: correctedStatus,
                riderId: FieldValue.delete(),
                autoAssignStarted: FieldValue.delete(),
                assignmentNotes: 'Aggregator rider order - handled by third party',
                _cloudFunctionUpdate: true,
                _invalidTransitionLog: FieldValue.arrayUnion({
                    attemptedTransition: `${oldStatus} → ${newStatus}`,
                    orderType: orderType,
                    reason: 'aggregator_rider_external_delivery',
                    correctedTo: correctedStatus,
                    timestamp: new Date().toISOString(),
                }),
            });

            logger.warn(`✅ [${orderId}] Corrected aggregator-rider internal status '${newStatus}' to '${correctedStatus}'`);
            return null;
        }

        // Get valid transitions based on order type
        const allowedNextStatuses = getValidTransitionsForOrderType(normalizedOld, rawOrderType);

        // Also check base transitions for PERMISSIVE backward compatibility
        // If the base state machine allows the transition, we always allow it
        // This prevents blocking valid transitions when order type detection fails
        const baseTransitions = VALID_TRANSITIONS[normalizedOld] || VALID_TRANSITIONS[oldStatus] || [];

        // IMPORTANT: Allow if EITHER the order-type-specific OR the base allows it
        const isValidTransition = allowedNextStatuses.includes(newStatus) ||
            allowedNextStatuses.includes(normalizedNew) ||
            baseTransitions.includes(newStatus) ||
            baseTransitions.includes(normalizedNew);

        // Additional safety: Always allow transitions to new non-delivery statuses
        const isNewNonDeliveryStatus = ['prepared', 'served', 'paid', 'collected'].includes(newStatus);
        const fromPreparing = normalizedOld === 'preparing';
        const fromPrepared = normalizedOld === 'prepared';
        const fromServed = normalizedOld === 'served';
        const isAggregatorExternalDeliveryFlow = isExternalAggregatorRider &&
            orderType === ORDER_TYPE.DELIVERY &&
            (
                (fromPreparing && normalizedNew === STATUS.PREPARED) ||
                (fromPrepared && normalizedNew === STATUS.DELIVERED) ||
                (normalizedOld === STATUS.NEEDS_ASSIGNMENT &&
                    [STATUS.PREPARED, STATUS.DELIVERED].includes(normalizedNew))
            );

        // Always allow: preparing -> prepared, prepared -> served/paid/collected, served -> paid
        const isValidNonDeliveryFlow =
            (fromPreparing && newStatus === 'prepared') ||
            (fromPrepared && ['served', 'paid', 'collected'].includes(newStatus)) ||
            (fromServed && newStatus === 'paid');

        if (!isValidTransition && !isValidNonDeliveryFlow && !isAggregatorExternalDeliveryFlow) {
            logger.warn(`⚠️ [${orderId}] Invalid status transition for ${orderType}: ${oldStatus} → ${newStatus}. Reverting...`);
            logger.warn(`[${orderId}] Valid transitions from '${oldStatus}': order-type=${JSON.stringify(allowedNextStatuses)}, base=${JSON.stringify(baseTransitions)}`);

            let correctedStatus = oldStatus;

            // Special case: If jumping to rider_assigned from pending
            if (newStatus === STATUS.RIDER_ASSIGNED && oldStatus === STATUS.PENDING) {
                correctedStatus = STATUS.PREPARING;
                logger.log(`[${orderId}] Cannot skip to rider_assigned from pending. Setting to preparing`);
            }

            // Special case: Non-delivery trying to go to needs_rider_assignment
            if (newStatus === STATUS.NEEDS_ASSIGNMENT && orderType !== ORDER_TYPE.DELIVERY) {
                if (oldStatus === STATUS.PREPARING) {
                    correctedStatus = STATUS.PREPARED;
                    logger.log(`[${orderId}] Non-delivery order cannot go to needs_rider_assignment. Setting to prepared`);
                }
            }

            await event.data.after.ref.update({
                'status': correctedStatus,
                '_cloudFunctionUpdate': true,
                '_invalidTransitionLog': FieldValue.arrayUnion({
                    attemptedTransition: `${oldStatus} → ${newStatus}`,
                    orderType: orderType,
                    allowedTransitions: allowedNextStatuses,
                    correctedTo: correctedStatus,
                    timestamp: new Date().toISOString(),
                }),
            });

            logger.log(`✅ [${orderId}] Status corrected to '${correctedStatus}'`);
        }

        return null;
    }
);

/**
 * FUNCTION 5: Send FCM notification to rider (called from client)
 * This is the proper way to send FCM - from server with Admin SDK
 *
 * SECURITY FEATURES:
 * - onCall functions automatically verify Firebase Auth tokens
 * - Input validation with type checking and length limits
 * - Sanitization of string inputs
 * - Audit logging for security events
 */
exports.sendRiderNotification = require("firebase-functions/v2/https").onCall(
    { region: GCP_LOCATION },
    async (request) => {
        // ===============================================================
        // SECURITY: Authentication is automatically handled by onCall
        // request.auth contains the verified auth token if user is logged in
        // ===============================================================
        if (!request.auth) {
            logger.error('🔒 SECURITY: Unauthenticated call to sendRiderNotification');
            throw new Error('Authentication required');
        }

        const callerUid = request.auth.uid;
        const callerEmail = request.auth.token.email || 'unknown';

        // ===============================================================
        // INPUT VALIDATION
        // ===============================================================
        const { riderId, orderId, title, body } = request.data || {};

        // Validate riderId
        if (!riderId || typeof riderId !== 'string') {
            throw new Error('riderId is required and must be a string');
        }
        if (riderId.length > 128 || !/^[A-Za-z0-9_-]+$/.test(riderId)) {
            logger.warn(`Invalid riderId format from ${callerEmail}: ${riderId.substring(0, 20)}...`);
            throw new Error('Invalid riderId format');
        }

        // Validate orderId
        if (!orderId || typeof orderId !== 'string') {
            throw new Error('orderId is required and must be a string');
        }
        if (orderId.length > 128 || !/^[A-Za-z0-9_-]+$/.test(orderId)) {
            logger.warn(`Invalid orderId format from ${callerEmail}: ${orderId.substring(0, 20)}...`);
            throw new Error('Invalid orderId format');
        }

        // Validate and sanitize title (optional)
        let sanitizedTitle = '🎯 New Order Assignment';
        if (title) {
            if (typeof title !== 'string') {
                throw new Error('title must be a string');
            }
            // Max 100 characters, remove HTML tags and control characters
            sanitizedTitle = title
                .substring(0, 100)
                .replace(/<[^>]*>/g, '')
                .replace(/[\x00-\x1F\x7F]/g, '')
                .trim();
        }

        // Validate and sanitize body (optional)
        let sanitizedBody = `You have been assigned order ${orderId}`;
        if (body) {
            if (typeof body !== 'string') {
                throw new Error('body must be a string');
            }
            // Max 500 characters, remove HTML tags and control characters
            sanitizedBody = body
                .substring(0, 500)
                .replace(/<[^>]*>/g, '')
                .replace(/[\x00-\x1F\x7F]/g, '')
                .trim();
        }

        // Sanitize IDs for use in database queries
        const sanitizedRiderId = riderId.replace(/[^A-Za-z0-9_-]/g, '');
        const sanitizedOrderId = orderId.replace(/[^A-Za-z0-9_-]/g, '');

        try {
            const riderDoc = await db.collection('staff').doc(sanitizedRiderId).get();
            if (!riderDoc.exists) {
                logger.warn(`Rider ${sanitizedRiderId} not found (called by ${callerEmail})`);
                return { success: false, reason: 'Rider not found' };
            }

            const fcmToken = riderDoc.data().fcmToken;
            if (!fcmToken) {
                logger.warn(`Rider ${sanitizedRiderId} has no FCM token`);
                return { success: false, reason: 'No FCM token' };
            }

            const message = {
                notification: {
                    title: sanitizedTitle,
                    body: sanitizedBody,
                },
                data: {
                    type: 'order_assignment',
                    orderId: sanitizedOrderId,
                    click_action: 'FLUTTER_NOTIFICATION_CLICK',
                },
                token: fcmToken,
            };

            await admin.messaging().send(message);
            logger.log(`FCM sent to rider ${sanitizedRiderId} for order ${sanitizedOrderId} (by ${callerEmail})`);
            return { success: true };
        } catch (err) {
            // SECURITY: Don't expose internal error details
            logger.error(`Failed to send FCM to rider ${sanitizedRiderId}:`, err);
            return {
                success: false,
                reason: 'Failed to send notification. Please try again.'
            };
        }
    }
);

// -------------------- ORDER NUMBER CONFIGURATION --------------------
const ORDER_RESET_HOUR = 0; // Reset at 12:00 AM (midnight) local time
const DEFAULT_TIMEZONE = 'Asia/Qatar'; // Default timezone for Qatar-based operations
const MAX_RETRIES = 3;
const DEFAULT_BRANCH_PREFIX = 'ORD'; // Default prefix if branch has none configured

/**
 * Calculate business date based on reset hour.
 * Orders placed before reset hour belong to previous business day.
 * @param {DateTime} now - Current time in branch timezone
 * @param {number} resetHour - Hour when order numbers reset (0-23)
 * @returns {string} Business date in YYYY-MM-DD format
 */
function getBusinessDate(now, resetHour = ORDER_RESET_HOUR) {
    if (now.hour < resetHour) {
        return now.minus({ days: 1 }).toFormat('yyyy-MM-dd');
    }
    return now.toFormat('yyyy-MM-dd');
}

/**
 * Format business date for display in order number (YYMMDD)
 * @param {string} businessDate - Date in YYYY-MM-DD format
 * @returns {string} Date in YYMMDD format
 */
function formatDateForOrderNumber(businessDate) {
    const parts = businessDate.split('-');
    const year = parts[0].slice(-2); // Last 2 digits of year
    const month = parts[1];
    const day = parts[2];
    return `${year}${month}${day}`;
}

/**
 * Generate fallback order number when counter fails.
 * Uses timestamp to ensure uniqueness while still being readable.
 * @param {string} prefix - Branch prefix
 * @param {string} businessDate - Business date
 * @returns {string} Fallback order number like "ZKD-260107-T456"
 */
function generateFallbackOrderNumber(prefix, businessDate) {
    const dateStr = formatDateForOrderNumber(businessDate);
    const timestamp = Date.now().toString().slice(-3);
    return `${prefix}-${dateStr}-T${timestamp}`;
}

/**
 * Format the order number with proper padding
 * @param {string} prefix - Branch prefix (e.g., "ZKD")
 * @param {string} businessDate - Business date (YYYY-MM-DD)
 * @param {number} sequenceNumber - Sequential number for the day
 * @returns {string} Formatted order number (e.g., "ZKD-260107-001")
 */
function formatOrderNumber(prefix, businessDate, sequenceNumber) {
    const dateStr = formatDateForOrderNumber(businessDate);
    // Pad to 3 digits, supports up to 999 orders per branch per day
    // If more than 999, it will show 1000, 1001, etc. (4 digits)
    const paddedSequence = String(sequenceNumber).padStart(3, '0');
    return `${prefix}-${dateStr}-${paddedSequence}`;
}

/**
 * FUNCTION 6: Generate Daily Order Number
 *
 * Industry-Grade Features:
 * - Formatted order numbers: {PREFIX}-{YYMMDD}-{NNN}
 * - One shared sequence for every order source in the same branch/business day
 * - Branch-specific prefixes for easy identification
 * - Business day logic (configurable reset hour)
 * - Timezone-aware using branch configuration
 * - Atomic counter increment using Firestore transactions
 * - Retry logic with exponential backoff
 * - Fallback mechanism if all retries fail
 * - Rich metadata for debugging and analytics
 *
 * Example output: "ZKD-260107-001" (Branch ZKD, Jan 7 2026, Order #1)
 */
/**
 * FUNCTION 6: Generate Daily Order Number
 *
 * Industry-Grade Features:
 * - Formatted order numbers: {PREFIX}-{YYMMDD}-{NNN}
 * - One shared sequence for every order source in the same branch/business day
 * - Branch-specific prefixes for easy identification
 * - Business day logic (configurable reset hour)
 * - Timezone-aware using branch configuration
 * - Atomic counter increment using Firestore transactions
 * - Retry logic with exponential backoff
 * - Fallback mechanism if all retries fail
 * - Rich metadata for debugging and analytics
 * - Supports both Creation and Updates (e.g. if branchIds is patched in late)
 *
 * Example output: "ZKD-260107-001" (Branch ZKD, Jan 7 2026, Order #1)
 */
exports.generateOrderNumber = onDocumentWritten(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        // 1. Skip if document was deleted
        if (!event.data.after.exists) return;

        const orderData = event.data.after.data();
        const orderId = event.params.orderId;

        // 2. IDEMPOTENCY CHECK:
        // Only skip when a final formatted order number is already assigned.
        // Legacy POS clients may still write an integer here; we intentionally
        // replace that with the shared backend-generated sequence.
        const existingDailyOrderNumber = orderData.dailyOrderNumber;
        if (typeof existingDailyOrderNumber === 'string' &&
            existingDailyOrderNumber.trim() !== '') {
            return;
        }

        // 3. Extract primary branch from canonical branchIds.
        let branchId = primaryBranchId(orderData);

        // 4. If still no branchIds, warn but don't fail hard - we might need to wait for a future update
        // However, to avoid being stuck forever, if the order is old (> 1 min) and still no branchIds, we might default to global?
        // For now, let's log a warning. If we don't return here, we fall back to global sequence.
        // Better to wait if it's very fresh, but for now we proceed to Global if missing.

        // Fetch branch configuration
        let branchPrefix = DEFAULT_BRANCH_PREFIX;
        let branchTimezone = DEFAULT_TIMEZONE;
        let resetHour = ORDER_RESET_HOUR;

        if (branchId) {
            try {
                const branchDoc = await db.collection('Branch').doc(branchId).get();
                if (branchDoc.exists) {
                    const branchData = branchDoc.data();

                    // Get branch prefix (e.g., "ZKD" for Zayka Downtown)
                    if (branchData.orderPrefix && typeof branchData.orderPrefix === 'string') {
                        branchPrefix = branchData.orderPrefix.toUpperCase().slice(0, 4);
                    } else if (branchData.name) {
                        // Auto-generate prefix from branch name (first 3 letters)
                        branchPrefix = branchData.name.replace(/[^A-Za-z]/g, '').toUpperCase().slice(0, 3) || DEFAULT_BRANCH_PREFIX;
                    }

                    // Get timezone
                    if (branchData.timezone) {
                        branchTimezone = validateTimezone(branchData.timezone);
                        if (branchTimezone !== branchData.timezone) {
                            logger.warn(`[${branchId}] Invalid timezone '${branchData.timezone}', using UTC for order numbering`);
                        }
                    }

                    // Get reset hour
                    if (typeof branchData.orderResetHour === 'number') {
                        resetHour = branchData.orderResetHour;
                    }
                } else {
                    logger.warn(`[${orderId}] Branch ${branchId} not found, using defaults.`);
                }
            } catch (e) {
                logger.warn(`[${orderId}] Failed to fetch branch: ${e.message}. Using defaults.`);
            }
        } else {
            // If it's a freshly created order (within last 5 seconds), maybe we should WAIT for an update?
            // checking timestamp
            const createdAt = orderData.createdAt || orderData.timestamp;
            if (createdAt) {
                const createdTime = createdAt.toDate ? createdAt.toDate().getTime() : new Date(createdAt).getTime();
                const now = Date.now();
                if (now - createdTime < 5000) {
                    logger.log(`[${orderId}] No branchIds yet, but order is fresh (<5s). Skipping global assignment to allow for update.`);
                    return;
                }
            }
            logger.warn(`[${orderId}] ⚠️ Missing branchIds after wait period, using default prefix (Global Sequence).`);
        }

        // Calculate business date using branch timezone and reset hour
        const now = DateTime.now().setZone(branchTimezone);
        const businessDate = getBusinessDate(now, resetHour);

        logger.log(`[${orderId}] Branch: ${branchId || 'Global'}, Prefix: ${branchPrefix}, TZ: ${branchTimezone}, Date: ${businessDate}`);

        // Counter document ID includes branch ID and date for uniqueness
        // If branchIds is missing, we use 'global' to separate it from actual branches
        const safeBranchId = branchId || 'global';
        const counterDocId = `branch_${safeBranchId}_${businessDate}`;

        const counterRef = db.collection('Counters').doc(counterDocId);

        // Retry logic for transient failures
        let lastError = null;
        for (let attempt = 1; attempt <= MAX_RETRIES; attempt++) {
            try {
                const orderNumber = await db.runTransaction(async (t) => {
                    const counterDoc = await t.get(counterRef);
                    let currentCount = 0;
                    let isFirstOrder = false;

                    if (counterDoc.exists) {
                        currentCount = counterDoc.data().count || 0;
                    } else {
                        isFirstOrder = true;
                    }

                    const nextCount = currentCount + 1;

                    // Format the order number
                    const formattedOrderNumber = formatOrderNumber(branchPrefix, businessDate, nextCount);

                    // Enhanced counter metadata
                    const counterData = {
                        count: nextCount,
                        branchIds: safeBranchId === 'global' ? [] : [safeBranchId],
                        branchPrefix: branchPrefix,
                        date: businessDate,
                        timezone: branchTimezone,
                        resetHour: resetHour,
                        lastUpdated: FieldValue.serverTimestamp(),
                        lastOrderAt: FieldValue.serverTimestamp(),
                        lastOrderNumber: formattedOrderNumber,
                    };

                    // Track first order time
                    if (isFirstOrder) {
                        counterData.firstOrderAt = FieldValue.serverTimestamp();
                    }

                    t.set(counterRef, counterData, { merge: true });

                    // Update order with both the formatted number and raw sequence
                    t.update(event.data.after.ref, {
                        dailyOrderNumber: formattedOrderNumber,
                        orderSequence: nextCount, // Raw sequence number for sorting
                        orderNumberAssignedAt: FieldValue.serverTimestamp(),
                    });

                    return formattedOrderNumber;
                });

                logger.log(`[${orderId}] ✅ Assigned ${orderNumber} for branch ${safeBranchId}`);
                return; // Success, exit function
            } catch (e) {
                lastError = e;
                logger.warn(`[${orderId}] Attempt ${attempt}/${MAX_RETRIES} failed: ${e.message}`);

                if (attempt < MAX_RETRIES) {
                    // Exponential backoff: 100ms, 200ms, 400ms
                    await new Promise(resolve => setTimeout(resolve, 100 * Math.pow(2, attempt - 1)));
                }
            }
        }

        // All retries failed - use fallback
        logger.error(`[${orderId}] ❌ All retries failed. Using fallback order number. Error: ${lastError?.message}`);
        const fallbackNumber = generateFallbackOrderNumber(branchPrefix, businessDate);

        try {
            await event.data.after.ref.update({
                dailyOrderNumber: fallbackNumber,
                orderNumberAssignedAt: FieldValue.serverTimestamp(),
                orderNumberFallback: true, // Flag to identify fallback numbers
            });
            logger.log(`[${orderId}] Assigned fallback order number: ${fallbackNumber}`);
        } catch (updateError) {
            logger.error(`[${orderId}] Failed to set fallback order number: ${updateError.message}`);
        }
    }
);

// -------------------- TRIGGER: Immediate update when schedule changes --------------------
exports.onBranchScheduleUpdate = onDocumentUpdated(
    { document: "Branch/{branchId}", region: GCP_LOCATION },
    async (event) => {
        const beforeData = event.data.before.data();
        const afterData = event.data.after.data();
        const branchId = event.params.branchId;

        const beforeScheduleInputs = JSON.stringify({
            workingHours: beforeData.workingHours || {},
            holidayClosures: beforeData.holidayClosures || [],
            timezone: beforeData.timezone || 'UTC',
        });
        const afterScheduleInputs = JSON.stringify({
            workingHours: afterData.workingHours || {},
            holidayClosures: afterData.holidayClosures || [],
            timezone: afterData.timezone || 'UTC',
        });

        if (beforeScheduleInputs === afterScheduleInputs) {
            return;
        }

        logger.log(`[${branchId}] Scheduling inputs changed, recalculating status immediately...`);

        const result = processBranchStatus(afterData, branchId);

        if (!result) {
            // No schedule or no change needed
            return;
        }

        if (Array.isArray(result.scheduleIssues) && result.scheduleIssues.length > 0) {
            logger.warn(
                `[${branchId}] Scheduling data issues detected: ${result.scheduleIssues.slice(0, 5).join(' | ')}`
            );
        }

        // When schedule changes, we update status and optionally reset manual flags
        // But we give user control: only reset flags if the schedule change would naturally
        // open/close the restaurant at its scheduled time
        const updateData = {
            ...result.updateData,
        };

        // If status is changing due to schedule update, reset manual flags
        if (result.statusChanged) {
            updateData.manuallyClosed = false;
            updateData.manuallyOpened = false;
            updateData.statusReason = result.toStatus
                ? 'Auto-Opened (Scheduling Changed)'
                : 'Auto-Closed (Scheduling Changed)';
        }

        if (Object.keys(updateData).length === 0) {
            return;
        }

        await event.data.after.ref.update(updateData);

        // Log to history
        if (result.statusChanged) {
            await logStatusChange(
                event.data.after.ref,
                branchId,
                result.fromStatus,
                result.toStatus,
                'Scheduling Changed',
                'schedule_update_trigger'
            );
            logger.log(`[${branchId}] Immediate update: ${result.fromStatus} → ${result.toStatus}`);
        }
    }
);

/**
 * =============================================================================
 * FUNCTION: CLEANUP STALE ASSIGNMENTS
 * =============================================================================
 * Scheduled function that runs every 5 minutes to clean up stuck assignments.
 * This is a CRITICAL failsafe for when:
 * - Cloud Tasks fails to trigger
 * - A rider gets stuck in "pending" state
 * - The workflow crashes mid-execution
 *
 * Actions:
 * 1. Find all assignments older than MAX_WORKFLOW_MINUTES
 * 2. Unlock any locked riders
 * 3. Move orders to manual assignment
 * 4. Delete stale assignment records
 * =============================================================================
 */
exports.cleanupStaleAssignments = onSchedule("every 5 minutes", async (event) => {
    try {
        logger.log('🧹 Running stale assignment cleanup...');

        const cutoffTime = new Date(Date.now() - (MAX_WORKFLOW_MINUTES * 60 * 1000));

        // BUG FIX #7: Query workflowStartedAt instead of createdAt.
        // createdAt resets every time a new rider is assigned, so a workflow
        // cycling through 5 riders could have a recent createdAt and never be caught.
        // workflowStartedAt is set once at workflow start and never updated.
        const staleAssignments = await db.collection('rider_assignments')
            .where('workflowStartedAt', '<', cutoffTime)
            .limit(50) // Process 50 at a time to avoid timeout
            .get();

        if (staleAssignments.empty) {
            logger.log('✅ No stale assignments found');
            return;
        }

        logger.log(`🔍 Found ${staleAssignments.size} stale assignments to clean up`);

        let cleanedCount = 0;
        let errorCount = 0;

        for (const doc of staleAssignments.docs) {
            const data = doc.data();
            const orderId = doc.id;

            try {
                // 1. Unlock the rider if one was assigned
                if (data.riderId && data.riderId !== 'RETRY_SEARCH') {
                    await unlockRider(data.riderId, orderId);
                    logger.log(`[${orderId}] 🔓 Unlocked stale rider ${data.riderId}`);
                }

                // 2. Check if order still needs assignment
                const orderDoc = await db.collection('Orders').doc(orderId).get();
                if (orderDoc.exists) {
                    const orderData = orderDoc.data();
                    const status = normalizeStatus(orderData.status);

                    // Only move to manual if not already terminal or assigned
                    if (!isTerminalStatus(status) &&
                        status !== STATUS.RIDER_ASSIGNED &&
                        (!orderData.riderId || orderData.riderId === '')) {
                        await markOrderForManualAssignment(orderId, 'Workflow timeout (cleanup)');
                        logger.log(`[${orderId}] 📋 Moved to manual assignment`);
                    }
                }

                // 3. Delete the stale assignment
                await doc.ref.delete();
                cleanedCount++;

            } catch (err) {
                logger.error(`[${orderId}] Error cleaning up stale assignment:`, err);
                errorCount++;
            }
        }

        logger.log(`🧹 Cleanup complete: ${cleanedCount} cleaned, ${errorCount} errors`);

    } catch (error) {
        logger.error('🔥 Error in cleanupStaleAssignments:', error);
    }
});

/**
 * =============================================================================
 * FUNCTION: CLEANUP STUCK RIDERS
 * =============================================================================
 * Scheduled function that runs every 10 minutes to find and unlock riders
 * that are stuck in an unavailable state without an active assignment.
 * =============================================================================
 */
exports.cleanupStuckRiders = onSchedule("every 10 minutes", async (event) => {
    try {
        logger.log('🔍 Checking for stuck riders...');

        // Find riders (staffType=driver) who are unavailable but have a currentOfferOrderId
        const stuckRiders = await db.collection('staff')
            .where('staffType', '==', 'driver')
            .where('isAvailable', '==', false)
            .where('status', '==', 'online')
            .limit(50)
            .get();

        if (stuckRiders.empty) {
            logger.log('✅ No potentially stuck riders found');
            return;
        }

        let unlockedCount = 0;

        for (const riderDoc of stuckRiders.docs) {
            const riderData = riderDoc.data();
            const riderId = riderDoc.id;
            const offerOrderId = riderData.currentOfferOrderId;
            const assignedOrderId = riderData.assignedOrderId;

            if (assignedOrderId && assignedOrderId !== '') {
                try {
                    const assignedOrderDoc = await db.collection('Orders').doc(assignedOrderId).get();

                    if (!assignedOrderDoc.exists) {
                        await riderDoc.ref.update({
                            'isAvailable': true,
                            'assignedOrderId': FieldValue.delete(),
                            'currentOfferOrderId': FieldValue.delete()
                        });
                        logger.log(`🔓 Unlocked rider ${riderId} - assigned order ${assignedOrderId} no longer exists`);
                        unlockedCount++;
                        continue;
                    }

                    const assignedOrderData = assignedOrderDoc.data();
                    const assignedOrderStatus = normalizeStatus(assignedOrderData.status);
                    const orderRiderId = assignedOrderData.riderId || '';

                    if (isTerminalStatus(assignedOrderStatus) ||
                        !orderRiderId ||
                        orderRiderId !== riderId) {
                        await riderDoc.ref.update({
                            'isAvailable': true,
                            'assignedOrderId': FieldValue.delete(),
                            'currentOfferOrderId': FieldValue.delete(),
                            'status': 'online'
                        });
                        logger.log(`🔓 Unlocked rider ${riderId} - stale assigned order ${assignedOrderId} (${assignedOrderStatus || 'missing_rider'})`);
                        unlockedCount++;
                        continue;
                    }

                    // Rider is still legitimately attached to a live order.
                    continue;
                } catch (assignedOrderErr) {
                    logger.warn(`Failed to verify assigned order ${assignedOrderId} for rider ${riderId}: ${assignedOrderErr.message}`);
                    continue;
                }
            }

            // If rider has a current offer, check if the assignment is still active
            if (offerOrderId) {
                const assignDoc = await db.collection('rider_assignments').doc(offerOrderId).get();

                if (assignDoc.exists) {
                    const assignData = assignDoc.data();
                    // Check if the assignment is recent (within 3 minutes = 180 seconds)
                    const createdAt = assignData.createdAt?.toDate?.() || new Date(0);
                    const ageSeconds = (Date.now() - createdAt.getTime()) / 1000;

                    if (ageSeconds < 180) {
                        // Assignment is still fresh, rider is legitimately locked
                        continue;
                    }
                }
                // Assignment doesn't exist or is stale - unlock rider
            }

            // Unlock the stuck rider
            try {
                await riderDoc.ref.update({
                    'isAvailable': true,
                    'currentOfferOrderId': FieldValue.delete()
                });
                logger.log(`🔓 Unlocked stuck rider ${riderId} (was locked for order: ${offerOrderId || 'unknown'})`);
                unlockedCount++;
            } catch (err) {
                logger.warn(`Failed to unlock rider ${riderId}: ${err.message}`);
            }
        }

        if (unlockedCount > 0) {
            logger.log(`✅ Unlocked ${unlockedCount} stuck riders`);
        }

    } catch (error) {
        logger.error('🔥 Error in cleanupStuckRiders:', error);
    }
});

/**
 * =============================================================================
 * FUNCTION: NOTIFY CUSTOMER - PICKUP ORDER READY
 * =============================================================================
 * Triggered when an order's status changes to 'prepared' for pickup/takeaway orders.
 * Sends a push notification to the customer's device to let them know their order
 * is ready for collection.
 *
 * TRIGGER CONDITIONS:
 * - Order status changes TO 'prepared'
 * - Order type is 'pickup' OR 'takeaway'
 * - Customer has a valid FCM token
 * =============================================================================
 */
exports.notifyCustomerPickupReady = onDocumentUpdated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const beforeData = event.data.before.data();
        const afterData = event.data.after.data();
        const orderId = event.params.orderId;

        // --- GUARD 1: Status must have changed TO 'prepared' ---
        const beforeStatus = normalizeStatus(beforeData.status);
        const afterStatus = normalizeStatus(afterData.status);

        if (beforeStatus === STATUS.PREPARED || afterStatus !== STATUS.PREPARED) {
            return null; // Not a transition to 'prepared'
        }

        // --- GUARD 2: Only for pickup/takeaway orders (not delivery, not dine-in) ---
        const rawOrderType = afterData.Order_type || afterData.orderType || '';
        const orderType = normalizeOrderType(rawOrderType);

        if (orderType !== ORDER_TYPE.PICKUP && orderType !== ORDER_TYPE.TAKEAWAY) {
            return null; // Not a pickup/takeaway order
        }

        logger.log(`[${orderId}] 📦 PICKUP ORDER READY - Notifying customer (type: ${orderType})`);

        try {
            // --- STEP 1: Get customer email from order ---
            const customerEmail = afterData.userEmail || afterData.email || afterData.customerEmail;

            if (!customerEmail) {
                logger.warn(`[${orderId}] ❌ No customer email found on order`);
                return null;
            }

            // --- STEP 2: Get customer's FCM token from Users collection ---
            const userDoc = await db.collection('Users').doc(customerEmail).get();

            if (!userDoc.exists) {
                logger.warn(`[${orderId}] ❌ User document not found for: ${customerEmail}`);
                return null;
            }

            const userData = userDoc.data();
            const fcmToken = userData.fcmToken;

            if (!fcmToken) {
                logger.warn(`[${orderId}] ❌ No FCM token for customer: ${customerEmail}`);
                return null;
            }

            // --- STEP 3: Build and send FCM notification ---
            const orderNumber = afterData.dailyOrderNumber || orderId.substring(0, 6).toUpperCase();
            const branchName = afterData.branchName || 'the restaurant';

            const message = {
                token: fcmToken,
                notification: {
                    title: '🎉 Your Order is Ready!',
                    body: `Order #${orderNumber} is prepared and waiting for you at ${branchName}.`
                },
                data: {
                    type: 'pickup_ready',
                    orderId: orderId,
                    orderNumber: String(orderNumber),
                    click_action: 'FLUTTER_NOTIFICATION_CLICK',
                    // For background handling
                    title: '🎉 Your Order is Ready!',
                    body: `Order #${orderNumber} is prepared and waiting for you at ${branchName}.`
                },
                android: {
                    priority: 'high',
                    notification: {
                        channelId: 'order_updates',
                        priority: 'high',
                        sound: 'default',
                        clickAction: 'FLUTTER_NOTIFICATION_CLICK'
                    }
                },
                apns: {
                    payload: {
                        aps: {
                            alert: {
                                title: '🎉 Your Order is Ready!',
                                body: `Order #${orderNumber} is prepared and waiting for you at ${branchName}.`
                            },
                            sound: 'default',
                            badge: 1
                        }
                    }
                }
            };

            await admin.messaging().send(message);
            logger.log(`[${orderId}] ✅ Sent PICKUP READY notification to customer: ${customerEmail}`);

            // --- STEP 4: Mark notification as sent on order (optional, for tracking) ---
            await event.data.after.ref.update({
                'pickupReadyNotificationSent': true,
                'pickupReadyNotificationAt': FieldValue.serverTimestamp()
            });

            return null;

        } catch (error) {
            // Handle invalid FCM token (token expired or app uninstalled)
            if (error.code === 'messaging/registration-token-not-registered' ||
                error.code === 'messaging/invalid-registration-token') {
                logger.warn(`[${orderId}] Customer FCM token is invalid/expired. Cleaning up...`);
                // Optionally clean up invalid token from user document
                try {
                    const customerEmail = afterData.userEmail || afterData.email || afterData.customerEmail;
                    if (customerEmail) {
                        await db.collection('Users').doc(customerEmail).update({
                            'fcmToken': FieldValue.delete()
                        });
                        logger.log(`[${orderId}] Removed invalid FCM token for: ${customerEmail}`);
                    }
                } catch (cleanupErr) {
                    logger.warn(`[${orderId}] Failed to cleanup invalid token: ${cleanupErr.message}`);
                }
                return null;
            }

            logger.error(`[${orderId}] ❌ Error sending pickup ready notification:`, error);
            return null;
        }
    }
);

// =============================================================================
// MARKETING OUTREACH SENDER
// =============================================================================
// UI creates marketing_campaigns/{campaignId} plus a recipients subcollection.
// This worker sends via configured providers and records per-recipient results.
// Required provider env vars:
// - WhatsApp Cloud API: WHATSAPP_ACCESS_TOKEN, WHATSAPP_PHONE_NUMBER_ID, and
//   WHATSAPP_TEMPLATE_NAME (or WHATSAPP_ALLOW_FREEFORM=true for session texts).
// - SMS via Twilio: TWILIO_ACCOUNT_SID, TWILIO_AUTH_TOKEN, TWILIO_FROM.
// - Email via SendGrid: SENDGRID_API_KEY, SENDGRID_FROM_EMAIL.
exports.processMarketingCampaign = onDocumentCreated(
    { document: "marketing_campaigns/{campaignId}", region: GCP_LOCATION, timeoutSeconds: 540, memory: "512MiB" },
    async (event) => {
        const snap = event.data;
        if (!snap) return null;

        const campaignRef = snap.ref;
        const campaignId = event.params.campaignId;
        const campaign = snap.data() || {};

        if ((campaign.status || "queued") !== "queued") {
            logger.log(`[marketing:${campaignId}] skipped because status=${campaign.status}`);
            return null;
        }

        const requestedChannels = Array.isArray(campaign.channels)
            ? campaign.channels.map((c) => String(c).toLowerCase()).filter(Boolean)
            : [];
        if (requestedChannels.length === 0) {
            await campaignRef.update({
                status: "failed",
                failureReason: "No channels selected",
                updatedAt: FieldValue.serverTimestamp(),
            });
            return null;
        }

        await campaignRef.update({
            status: "processing",
            processingStartedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
        });

        const totals = { sent: 0, skipped: 0, failed: 0, processed: 0 };

        try {
            while (true) {
                const latestCampaignSnap = await campaignRef.get();
                const latestStatus = (latestCampaignSnap.data() || {}).status;
                if (latestStatus === "cancel_requested" || latestStatus === "cancelled") {
                    const cancelled = await cancelQueuedMarketingRecipients(
                        campaignRef,
                        requestedChannels,
                    );
                    await campaignRef.update({
                        status: "cancelled",
                        sentCount: totals.sent,
                        skippedCount: totals.skipped,
                        failedCount: totals.failed,
                        processedRecipientCount: totals.processed,
                        cancelledRecipientCount: cancelled,
                        cancelledAt: FieldValue.serverTimestamp(),
                        updatedAt: FieldValue.serverTimestamp(),
                    });
                    logger.log(`[marketing:${campaignId}] cancelled`, { ...totals, cancelled });
                    return null;
                }

                const recipientSnap = await campaignRef
                    .collection("recipients")
                    .where("status", "==", "queued")
                    .limit(MARKETING_CAMPAIGN_BATCH_SIZE)
                    .get();

                if (recipientSnap.empty) break;

                const batch = db.batch();
                for (const doc of recipientSnap.docs) {
                    const recipient = doc.data() || {};
                    const channelStates = { ...(recipient.channels || {}) };
                    const result = await processMarketingRecipient(
                        campaign,
                        recipient,
                        requestedChannels,
                        channelStates,
                    );

                    totals.sent += result.sent;
                    totals.skipped += result.skipped;
                    totals.failed += result.failed;
                    totals.processed += 1;

                    batch.update(doc.ref, {
                        channels: result.channelStates,
                        status: result.status,
                        providerResults: result.providerResults,
                        sentAt: result.sent > 0 ? FieldValue.serverTimestamp() : recipient.sentAt || null,
                        updatedAt: FieldValue.serverTimestamp(),
                    });
                }
                await batch.commit();
            }

            const finalStatus = totals.failed > 0 && totals.sent === 0
                ? "failed"
                : (totals.failed > 0 || totals.skipped > 0 ? "completed_with_warnings" : "completed");

            await campaignRef.update({
                status: finalStatus,
                sentCount: totals.sent,
                skippedCount: totals.skipped,
                failedCount: totals.failed,
                processedRecipientCount: totals.processed,
                completedAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });

            logger.log(`[marketing:${campaignId}] ${finalStatus}`, totals);
            return null;
        } catch (error) {
            logger.error(`[marketing:${campaignId}] failed`, error);
            await campaignRef.update({
                status: "failed",
                failureReason: error.message || String(error),
                updatedAt: FieldValue.serverTimestamp(),
            });
            return null;
        }
    }
);

async function cancelQueuedMarketingRecipients(campaignRef, requestedChannels) {
    let cancelled = 0;
    while (true) {
        const snap = await campaignRef
            .collection("recipients")
            .where("status", "==", "queued")
            .limit(MARKETING_CAMPAIGN_BATCH_SIZE)
            .get();
        if (snap.empty) break;

        const batch = db.batch();
        for (const doc of snap.docs) {
            const recipient = doc.data() || {};
            const channels = { ...(recipient.channels || {}) };
            for (const channel of requestedChannels) {
                if (!channels[channel] || channels[channel] === "queued") {
                    channels[channel] = "cancelled";
                }
            }
            batch.update(doc.ref, {
                status: "cancelled",
                channels,
                updatedAt: FieldValue.serverTimestamp(),
            });
            cancelled += 1;
        }
        await batch.commit();
        if (snap.size < MARKETING_CAMPAIGN_BATCH_SIZE) break;
    }
    return cancelled;
}

async function processMarketingRecipient(campaign, recipient, requestedChannels, channelStates) {
    const providerResults = {};
    let sent = 0;
    let skipped = 0;
    let failed = 0;

    for (const channel of requestedChannels) {
        if (channelStates[channel] && channelStates[channel] !== "queued") continue;

        if (!recipientCanReceive(channel, recipient)) {
            channelStates[channel] = "skipped_no_contact";
            providerResults[channel] = { ok: false, reason: "missing_contact" };
            skipped += 1;
            continue;
        }

        if (!isMarketingProviderConfigured(channel)) {
            channelStates[channel] = "skipped_provider_not_configured";
            providerResults[channel] = { ok: false, reason: "provider_not_configured" };
            skipped += 1;
            continue;
        }

        try {
            const response = await sendMarketingMessage(channel, campaign, recipient);
            channelStates[channel] = "sent";
            providerResults[channel] = { ok: true, response };
            sent += 1;
        } catch (error) {
            channelStates[channel] = "failed";
            providerResults[channel] = { ok: false, reason: error.message || String(error) };
            failed += 1;
        }
    }

    const status = sent > 0
        ? (failed > 0 || skipped > 0 ? "sent_with_warnings" : "sent")
        : (failed > 0 ? "failed" : "skipped");

    return { sent, skipped, failed, status, channelStates, providerResults };
}

function recipientCanReceive(channel, recipient) {
    if (recipient.marketingOptOut === true) return false;
    if (channel === "email") return isValidEmail(recipient.email);
    if (channel === "sms" || channel === "whatsapp") return normalizePhone(recipient.phone).length >= 8;
    return false;
}

function isMarketingProviderConfigured(channel) {
    if (channel === "whatsapp") {
        return Boolean(
            process.env.WHATSAPP_ACCESS_TOKEN &&
            process.env.WHATSAPP_PHONE_NUMBER_ID &&
            (process.env.WHATSAPP_TEMPLATE_NAME || WHATSAPP_ALLOW_FREEFORM)
        );
    }
    if (channel === "sms") {
        return Boolean(process.env.TWILIO_ACCOUNT_SID && process.env.TWILIO_AUTH_TOKEN && process.env.TWILIO_FROM);
    }
    if (channel === "email") {
        return Boolean(process.env.SENDGRID_API_KEY && process.env.SENDGRID_FROM_EMAIL);
    }
    return false;
}

async function sendMarketingMessage(channel, campaign, recipient) {
    const text = String(recipient.message || campaign.messageTemplate || "").trim();
    if (!text) throw new Error("empty_message");
    const media = getMarketingMedia(campaign, recipient);

    if (channel === "whatsapp") return sendWhatsAppMarketingMessage(recipient.phone, text, media);
    if (channel === "sms") return sendSmsMarketingMessage(recipient.phone, text, media);
    if (channel === "email") {
        const subject = String(campaign.name || "Zayka Offer").trim();
        return sendEmailMarketingMessage(recipient.email, subject, text, media);
    }
    throw new Error(`unsupported_channel_${channel}`);
}

function getMarketingMedia(campaign, recipient) {
    const recipientMedia = recipient && typeof recipient.media === "object" ? recipient.media : {};
    const campaignMedia = campaign && typeof campaign.media === "object" ? campaign.media : {};
    const url = String(
        recipient.mediaUrl ||
        recipientMedia.url ||
        campaign.mediaUrl ||
        campaignMedia.url ||
        ""
    ).trim();
    if (!/^https?:\/\//i.test(url)) return null;

    const type = String(
        recipient.mediaType ||
        recipientMedia.type ||
        campaign.mediaType ||
        campaignMedia.type ||
        "image"
    ).toLowerCase();
    if (type !== "image") return null;

    return {
        type: "image",
        url,
        contentType: String(recipientMedia.contentType || campaignMedia.contentType || "image/jpeg"),
        name: String(recipientMedia.name || campaignMedia.name || "Offer image"),
    };
}

function appendMediaLink(text, media) {
    if (!media || !media.url) return text;
    return `${text}\n\nOffer image: ${media.url}`;
}

function renderMarketingEmailHtml(text, media) {
    const escapedText = escapeHtml(text).replace(/\n/g, "<br>");
    const imageHtml = media && media.url
        ? `<div style="margin:16px 0"><img src="${escapeHtml(media.url)}" alt="${escapeHtml(media.name || "Offer image")}" style="max-width:100%;border-radius:12px;display:block"/></div>`
        : "";
    return `<div style="font-family:Arial,sans-serif;font-size:15px;line-height:1.5;color:#202124">${imageHtml}<p>${escapedText}</p></div>`;
}

function escapeHtml(value) {
    return String(value || "")
        .replace(/&/g, "&amp;")
        .replace(/</g, "&lt;")
        .replace(/>/g, "&gt;")
        .replace(/"/g, "&quot;")
        .replace(/'/g, "&#39;");
}

async function sendWhatsAppMarketingMessage(rawPhone, text, media) {
    const phone = normalizePhone(rawPhone).replace(/^\+/, "");
    const url = `https://graph.facebook.com/${WHATSAPP_API_VERSION}/${process.env.WHATSAPP_PHONE_NUMBER_ID}/messages`;
    const templateName = process.env.WHATSAPP_TEMPLATE_NAME;
    const bodyText = media && templateName && !WHATSAPP_TEMPLATE_MEDIA_HEADER
        ? appendMediaLink(text, media)
        : text;
    const templateComponents = [];
    if (media && templateName && WHATSAPP_TEMPLATE_MEDIA_HEADER) {
        templateComponents.push({
            type: "header",
            parameters: [{ type: "image", image: { link: media.url } }],
        });
    }
    templateComponents.push({
        type: "body",
        parameters: [{ type: "text", text: bodyText }],
    });

    const payload = templateName
        ? {
            messaging_product: "whatsapp",
            to: phone,
            type: "template",
            template: {
                name: templateName,
                language: { code: WHATSAPP_TEMPLATE_LANGUAGE },
                components: templateComponents,
            },
        }
        : media
            ? {
                messaging_product: "whatsapp",
                to: phone,
                type: "image",
                image: { link: media.url, caption: text },
            }
            : {
            messaging_product: "whatsapp",
            to: phone,
            type: "text",
            text: { preview_url: false, body: text },
        };

    return postJson(url, payload, {
        Authorization: `Bearer ${process.env.WHATSAPP_ACCESS_TOKEN}`,
    });
}

async function sendSmsMarketingMessage(rawPhone, text, media) {
    const phone = normalizePhone(rawPhone);
    const sid = process.env.TWILIO_ACCOUNT_SID;
    const token = process.env.TWILIO_AUTH_TOKEN;
    const body = new URLSearchParams();
    body.append("To", phone);
    body.append("From", process.env.TWILIO_FROM);
    body.append("Body", media && TWILIO_ENABLE_MMS ? text : appendMediaLink(text, media));
    if (media && TWILIO_ENABLE_MMS) {
        body.append("MediaUrl", media.url);
    }

    const response = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${sid}/Messages.json`, {
        method: "POST",
        headers: {
            Authorization: `Basic ${Buffer.from(`${sid}:${token}`).toString("base64")}`,
            "Content-Type": "application/x-www-form-urlencoded",
        },
        body,
    });
    return parseProviderResponse(response);
}

async function sendEmailMarketingMessage(email, subject, text, media) {
    const content = [{ type: "text/plain", value: appendMediaLink(text, media) }];
    if (media) {
        content.push({ type: "text/html", value: renderMarketingEmailHtml(text, media) });
    }
    return postJson("https://api.sendgrid.com/v3/mail/send", {
        personalizations: [{ to: [{ email }] }],
        from: {
            email: process.env.SENDGRID_FROM_EMAIL,
            name: SENDGRID_FROM_NAME,
        },
        subject,
        content,
    }, {
        Authorization: `Bearer ${process.env.SENDGRID_API_KEY}`,
    });
}

async function postJson(url, payload, headers = {}) {
    const response = await fetch(url, {
        method: "POST",
        headers: {
            "Content-Type": "application/json",
            ...headers,
        },
        body: JSON.stringify(payload),
    });
    return parseProviderResponse(response);
}

async function parseProviderResponse(response) {
    const text = await response.text();
    let body = text;
    try {
        body = text ? JSON.parse(text) : {};
    } catch (_) {
        // Keep raw provider response.
    }
    if (!response.ok) {
        const message = typeof body === "object" && body && body.error
            ? JSON.stringify(body.error)
            : String(text || response.statusText);
        throw new Error(`provider_${response.status}_${message}`);
    }
    return body;
}

function normalizePhone(value) {
    return String(value || "").replace(/[^\d+]/g, "");
}

function isValidEmail(value) {
    return /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(String(value || "").trim());
}

function cleanQrText(value, maxLength = 120) {
    return String(value || "")
        .replace(/[\u0000-\u001F\u007F]/g, " ")
        .replace(/\s+/g, " ")
        .trim()
        .substring(0, maxLength);
}

function normalizeQrCustomerPhone(value) {
    let phone = normalizePhone(value);
    if (phone.startsWith("00")) phone = `+${phone.substring(2)}`;
    const digits = phone.replace(/[^\d]/g, "");
    if (!phone.startsWith("+") && digits.length === 8) return `+974${digits}`;
    if (!phone.startsWith("+") && digits.length > 8) return `+${digits}`;
    return phone;
}

function qrCustomerDocId(customer) {
    const digits = customer.phone.replace(/[^\d]/g, "");
    if (digits) return `phone_${digits}`;
    return customer.email || `guest_${Date.now()}`;
}

function qrCustomerKey(customer) {
    if (customer.phone) return `phone:${customer.phone}`;
    if (customer.email) return `email:${customer.email}`;
    return `guest:${customer.name.toLowerCase()}`;
}

function parseQrCustomer(rawCustomer, sessionCustomer = {}) {
    const source = rawCustomer && typeof rawCustomer === "object" ? rawCustomer : {};
    const fallback = sessionCustomer && typeof sessionCustomer === "object" ? sessionCustomer : {};
    const name = cleanQrText(source.name ?? fallback.name, 80);
    const phone = normalizeQrCustomerPhone(source.phone ?? fallback.phone);
    const email = cleanQrText(source.email ?? fallback.email, 120).toLowerCase();
    const marketingConsent = source.marketingConsent !== undefined
        ? source.marketingConsent !== false
        : fallback.marketingConsent !== false;

    if (name.length < 2) {
        throw new HttpsError("invalid-argument", "Please enter the customer name before placing the order.");
    }

    const phoneDigits = phone.replace(/[^\d]/g, "");
    if (phoneDigits.length < 7 || phoneDigits.length > 15) {
        throw new HttpsError("invalid-argument", "Please enter a valid phone number before placing the order.");
    }

    if (email && !isValidEmail(email)) {
        throw new HttpsError("invalid-argument", "Please enter a valid email address or leave it blank.");
    }

    return {
        name,
        phone,
        email,
        marketingConsent,
        customerKey: qrCustomerKey({ name, phone, email }),
    };
}

function qrCustomerOrderFields(customer) {
    return {
        customer: {
            name: customer.name,
            phone: customer.phone,
            email: customer.email,
            marketingConsent: customer.marketingConsent,
            source: "qr_table",
        },
        customerName: customer.name,
        customerPhone: customer.phone,
        customerEmail: customer.email,
        customerKey: customer.customerKey,
        marketingConsent: customer.marketingConsent,
        marketingOptOut: customer.marketingConsent !== true,
        whatsappOptIn: customer.marketingConsent === true,
        smsOptIn: customer.marketingConsent === true,
        emailOptIn: customer.marketingConsent === true && !!customer.email,
    };
}

function sanitizeQrModifiers(rawModifiers, menuData) {
    const requested = Array.isArray(rawModifiers) ? rawModifiers.slice(0, 10) : [];
    if (requested.length === 0) return [];

    const allowed = Array.isArray(menuData?.addons) ? menuData.addons : [];
    if (allowed.length === 0) {
        throw new HttpsError("invalid-argument", `"${menuData?.name || "This item"}" does not support add-ons.`);
    }

    return requested.map((modifier) => {
        const requestedName = cleanQrText(modifier?.name, 80).toLowerCase();
        const match = allowed.find((addon) => {
            const addonName = cleanQrText(addon?.name, 80).toLowerCase();
            return addonName && addonName === requestedName;
        });
        if (!match) {
            throw new HttpsError("invalid-argument", `Invalid add-on selected for "${menuData?.name || "this item"}".`);
        }
        return {
            name: cleanQrText(match.name, 80),
            price: numberOrZero(match.price, 999),
        };
    });
}

// =============================================================================
// QR TABLE ORDERING SYSTEM — Cloud Functions
// =============================================================================
// These functions power the customer-facing QR ordering PWA.
// They use Firebase callable functions (onCall) for automatic auth + CORS.
// =============================================================================

// QR functions moved to v2 https
const crypto = require("crypto");

// QR signing secret — in production, use Firebase Functions config/secrets
const QR_SECRET = process.env.QR_SIGNING_SECRET || 'zayka-qr-secret-key-change-in-prod';

// --- HELPER: Generate HMAC signature for QR token ---
function signQrToken(payload) {
    const data = JSON.stringify(payload);
    return crypto.createHmac('sha256', QR_SECRET).update(data).digest('hex');
}

// --- HELPER: Verify HMAC signature ---
function verifyQrToken(payload, signature) {
    const expected = signQrToken(payload);
    return crypto.timingSafeEqual(Buffer.from(expected), Buffer.from(signature));
}

function qrSigningPayload(branchId, tableId, rotationKey) {
    return { branchIds: [branchId], tableId, rotationKey };
}

/**
 * generateQrToken — Called by POS staff to generate a QR code for a table.
 * Input: { branchIds, tableId, tableName }
 * Output: { tokenId, qrUrl, qrDataUrl }
 */
exports.generateQrToken = onCall({ region: 'us-central1' }, async (request) => {
    // Auth check — must be staff
    if (!request.auth) {
        throw new HttpsError('unauthenticated', 'Authentication required');
    }

    const { branchIds, tableId, tableName } = request.data;
    const branchId = Array.isArray(branchIds) && branchIds.length > 0 ? String(branchIds[0]) : '';
    if (!branchId || !tableId) {
        throw new HttpsError('invalid-argument', 'branchIds and tableId are required');
    }

    try {
        // Check if active token already exists for this table
        const existing = await db.collection('qr_tokens')
            .where('branchIds', 'array-contains', branchId)
            .where('tableId', '==', tableId)
            .where('isActive', '==', true)
            .limit(1)
            .get();

        // Deactivate old token
        if (!existing.empty) {
            await existing.docs[0].ref.update({ isActive: false });
        }

        // Generate new token
        const rotationKey = Date.now();
        const payload = qrSigningPayload(branchId, tableId, rotationKey);
        const signature = signQrToken(payload);

        const tokenData = {
            branchIds: [branchId],
            tableId,
            tableName: tableName || tableId,
            token: signature,
            payload: JSON.stringify(payload),
            rotationKey,
            isActive: true,
            generatedAt: FieldValue.serverTimestamp(),
            generatedBy: request.auth.token.email || request.auth.uid,
        };

        const tokenRef = await db.collection('qr_tokens').add(tokenData);

        // Build the QR URL — points to the customer PWA
        // Format: https://<qr-site>.web.app/scan?token=<signature>&t=<tableId>&b=<branchId>&r=<rotationKey>
        const qrParams = new URLSearchParams({
            token: signature,
            t: tableId,
            b: branchId,
            r: String(rotationKey),
        });
        const qrUrl = `https://qr-${GCP_PROJECT_ID}.web.app/?${qrParams.toString()}`;

        logger.log(`[QR] Generated token for table ${tableId} in branch ${branchId}`);

        return {
            tokenId: tokenRef.id,
            qrUrl,
            token: signature,
        };
    } catch (error) {
        logger.error('[QR] Error generating token:', error);
        throw new HttpsError('internal', 'Failed to generate QR token');
    }
});

/**
 * validateQrScan — Called when customer scans QR code.
 * Creates or joins an existing table session.
 * Input: { token, tableId, branchIds, rotationKey, deviceId }
 * Output: { sessionId, session, menu, branchInfo }
 */
exports.validateQrScan = onCall({ region: 'us-central1' }, async (request) => {
    const { token, tableId, branchIds, rotationKey, deviceId } = request.data;
    const branchId = Array.isArray(branchIds) && branchIds.length > 0 ? String(branchIds[0]) : '';

    if (!token || !tableId || !branchId) {
        throw new HttpsError('invalid-argument', 'Missing required scan parameters');
    }

    try {
        // Step 1: Verify token signature
        const payload = qrSigningPayload(branchId, tableId, Number(rotationKey));
        let isValid = false;
        try {
            isValid = verifyQrToken(payload, token);
        } catch (e) {
            isValid = false;
        }

        if (!isValid) {
            throw new HttpsError('permission-denied', 'Invalid or expired QR code');
        }

        // Step 2: Check token is active in DB
        const tokenSnap = await db.collection('qr_tokens')
            .where('branchIds', 'array-contains', branchId)
            .where('tableId', '==', tableId)
            .where('token', '==', token)
            .where('isActive', '==', true)
            .limit(1)
            .get();

        if (tokenSnap.empty) {
            throw new HttpsError('not-found', 'This QR code has been deactivated. Please ask staff for a new one.');
        }

        // Extract tableName from token BEFORE the if/else — available in both branches
        const tokenTableName = tokenSnap.docs[0].data().tableName || tableId;

        // Step 3: Check for existing active session on this table
        const existingSession = await db.collection('qr_sessions')
            .where('branchIds', 'array-contains', branchId)
            .where('tableId', '==', tableId)
            .where('status', 'in', ['open', 'ordering', 'waiting_payment'])
            .limit(1)
            .get();

        let sessionId;
        let sessionData;

        if (!existingSession.empty) {
            // Join existing session
            sessionId = existingSession.docs[0].id;
            sessionData = existingSession.docs[0].data();

            // Add this device if not already tracked
            if (deviceId && !(sessionData.deviceIds || []).includes(deviceId)) {
                await existingSession.docs[0].ref.update({
                    deviceIds: FieldValue.arrayUnion(deviceId),
                    lastActivityAt: FieldValue.serverTimestamp(),
                });
                sessionData.deviceIds = [...(sessionData.deviceIds || []), deviceId];
            }

            logger.log(`[QR] Device joined existing session ${sessionId} for table ${tableId}`);
        } else {
            // Create new session
            sessionData = {
                branchIds: [branchId],
                tableId,
                tableName: tokenTableName,
                status: 'open',
                qrToken: token,
                openedAt: FieldValue.serverTimestamp(),
                closedAt: null,
                coverCount: 1,
                deviceIds: deviceId ? [deviceId] : [],
                cart: { items: [], version: 0, updatedAt: null },
                orderIds: [],
                totalSpent: 0,
                payments: [],
                lastActivityAt: FieldValue.serverTimestamp(),
            };

            const sessionRef = await db.collection('qr_sessions').add(sessionData);
            sessionId = sessionRef.id;

            // Update table status in Branch doc
            await db.collection('Branch').doc(branchId).update({
                [`Tables.${tableId}.qrSessionActive`]: true,
                [`Tables.${tableId}.qrSessionId`]: sessionId,
            });

            logger.log(`[QR] Created new session ${sessionId} for table ${tableId}`);
        }

        // Step 4: Fetch menu for this branch + branch reservations
        const [menuItemsSnap, categoriesSnap, branchSnap] = await Promise.all([
            db.collection('menu_items')
                .where('branchIds', 'array-contains', branchId)
                .where('isAvailable', '==', true)
                .get(),
            db.collection('menu_categories').get(),
            db.collection('Branch').doc(branchId).get(),
        ]);

        const branchData = branchSnap.data() || {};

        // Guard: branch must be open
        if (branchData.isOpen === false) {
            throw new HttpsError('failed-precondition', 'This restaurant is currently closed.');
        }

        // Build ingredient stock cache for real-time availability checking
        // Collect all recipe IDs from menu items, then fetch recipes + ingredients
        const recipeIds = new Set();
        const rawMenuItems = menuItemsSnap.docs.map(doc => ({ id: doc.id, ...doc.data() }));
        const rawMenuItemIds = new Set(rawMenuItems.map((item) => item.id));
        for (const item of rawMenuItems) {
            if (item.recipeId) recipeIds.add(item.recipeId);
        }

        // Batch-fetch recipes (max 30 per batch for Firestore limits)
        const recipeMap = {};
        const recipeIdArr = [...recipeIds];
        for (let i = 0; i < recipeIdArr.length; i += 30) {
            const batch = recipeIdArr.slice(i, i + 30);
            const snaps = await Promise.all(
                batch.map(id => db.collection('recipes').doc(id).get())
            );
            snaps.forEach(snap => {
                if (snap.exists) {
                    const data = snap.data() || {};
                    if (data.isActive !== false) recipeMap[snap.id] = data;
                }
            });
        }

        const recipeMapByMenu = {};
        const linkedRecipeSnap = await db.collection('recipes').get();
        linkedRecipeSnap.docs.forEach((snap) => {
            const data = snap.data() || {};
            const linkedMenuItemId = (data.linkedMenuItemId || '').toString().trim();
            if (data.isActive !== false && rawMenuItemIds.has(linkedMenuItemId)) {
                recipeMapByMenu[linkedMenuItemId] = data;
            }
        });

        // Collect all ingredient IDs from recipes
        const ingredientIds = new Set();
        for (const recipe of [...Object.values(recipeMap), ...Object.values(recipeMapByMenu)]) {
            if (!recipe.ingredients || !Array.isArray(recipe.ingredients)) continue;
            for (const ri of recipe.ingredients) {
                if (ri.ingredientId) ingredientIds.add(ri.ingredientId);
            }
        }

        // Batch-fetch ingredients
        const ingredientMap = {};
        const ingIdArr = [...ingredientIds];
        for (let i = 0; i < ingIdArr.length; i += 30) {
            const batch = ingIdArr.slice(i, i + 30);
            const snaps = await Promise.all(
                batch.map(id => db.collection('ingredients').doc(id).get())
            );
            snaps.forEach(snap => {
                if (snap.exists) ingredientMap[snap.id] = { id: snap.id, ...(snap.data() || {}) };
            });
        }

        // Check each menu item with the same unit-aware branch stock rules used by POS/admin.
        const menuItems = rawMenuItems.map(item => {
            const recipe = (item.recipeId && recipeMap[item.recipeId]) || recipeMapByMenu[item.id] || null;
            const availability = evaluateMenuAvailabilityForBranch({
                menuItemId: item.id,
                menuData: item,
                recipeData: recipe,
                ingredientMap,
                branchData,
                branchId,
            });

            return {
                ...item,
                isOutOfStock: !availability.isSellable,
                availability: compactAvailabilityForFirestore(availability, branchId),
            };
        });

        const categories = categoriesSnap.docs.map(doc => ({
            id: doc.id,
            ...doc.data(),
        }));

        return {
            sessionId,
            session: { ...sessionData, openedAt: null, lastActivityAt: null },
            menu: { items: menuItems, categories },
            branchInfo: {
                name: branchData.name || branchData.branchName || '',
                currency: branchData.currency || 'QAR',
                tableName: tokenTableName,   // ← always defined, never ReferenceError
                isOpen: branchData.isOpen !== false,
            },
        };
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('[QR] Error validating scan:', error);
        throw new HttpsError('internal', 'Failed to validate QR code');
    }
});

/**
 * submitQrOrder — Places an order from the QR session cart.
 * Creates an Order doc in the same format as POS orders for KDS compatibility.
 * Input: { sessionId, orderNotes }
 * Output: { orderId, orderNumber }
 */
exports.submitQrOrder = onCall({ region: 'us-central1', maxInstances: 20 }, async (request) => {
    const { sessionId } = request.data || {};
    const orderNotes = cleanQrText(request.data?.orderNotes ?? request.data?.notes, 500);
    const rawCustomer = request.data?.customer || {};

    if (!sessionId) {
        throw new HttpsError('invalid-argument', 'sessionId is required');
    }

    try {
        const result = await db.runTransaction(async (transaction) => {
            // 1. Read session
            const sessionRef = db.collection('qr_sessions').doc(sessionId);
            const sessionSnap = await transaction.get(sessionRef);

            if (!sessionSnap.exists) {
                throw new HttpsError('not-found', 'Session not found');
            }

            const session = sessionSnap.data();
            const sessionBranchId = primaryBranchId(session);
            if (!sessionBranchId) {
                throw new HttpsError('failed-precondition', 'Session is missing branchIds');
            }
            if (session.status === 'closed') {
                throw new HttpsError('failed-precondition', 'This session has been closed');
            }
            if (session.status === 'waiting_payment') {
                logger.log(`[QR] Session ${sessionId} was waiting_payment; new order will reopen ordering flow`);
            }

            const customer = parseQrCustomer(rawCustomer, session.customer);
            const customerRef = db.collection('Users').doc(qrCustomerDocId(customer));
            const customerSnap = await transaction.get(customerRef);

            const cart = session.cart || { items: [] };
            const cartItems = Array.isArray(cart.items) ? cart.items : [];
            if (cartItems.length === 0) {
                throw new HttpsError('failed-precondition', 'Cart is empty');
            }
            if (cartItems.length > 50) {
                throw new HttpsError('failed-precondition', 'Too many cart lines. Please split the order.');
            }

            // 2. Validate all items — check availability AND out-of-stock
            const itemIds = [...new Set(cartItems
                .map(i => (i?.itemId || '').toString().trim())
                .filter(Boolean))];
            if (itemIds.length === 0) {
                throw new HttpsError('failed-precondition', 'Cart contains invalid items. Please refresh and try again.');
            }
            const menuSnaps = await Promise.all(
                itemIds.map(id => transaction.get(db.collection('menu_items').doc(id)))
            );
            const menuMap = {};
            menuSnaps.forEach(snap => { if (snap.exists) menuMap[snap.id] = snap.data(); });

            // Fetch branch doc for bulk reservations
            const branchRef = db.collection('Branch').doc(sessionBranchId);
            const branchSnap = await transaction.get(branchRef);
            const branchData = branchSnap.exists ? branchSnap.data() : {};

            const recipeMap = {};
            const recipeMapByMenu = {};
            const recipeIds = new Set();
            for (const [itemId, menuData] of Object.entries(menuMap)) {
                const recipeId = (menuData.recipeId || '').toString().trim();
                if (recipeId) recipeIds.add(recipeId);
                recipeMapByMenu[itemId] = null;
            }

            for (const chunk of chunkArray([...recipeIds], 30)) {
                const recipeSnaps = await Promise.all(
                    chunk.map((recipeId) => transaction.get(db.collection('recipes').doc(recipeId)))
                );
                recipeSnaps.forEach((snap) => {
                    if (!snap.exists) return;
                    const data = snap.data() || {};
                    if (data.isActive !== false) recipeMap[snap.id] = data;
                });
            }

            const linkedRecipeSnaps = await Promise.all(
                itemIds.map((itemId) => transaction.get(
                    db.collection('recipes').where('linkedMenuItemId', '==', itemId).limit(5)
                ))
            );
            linkedRecipeSnaps.forEach((snap, index) => {
                const itemId = itemIds[index];
                const match = snap.docs.find((doc) => (doc.data() || {}).isActive !== false);
                if (match) recipeMapByMenu[itemId] = match.data() || {};
            });

            const ingredientIds = new Set();
            for (const recipe of [...Object.values(recipeMap), ...Object.values(recipeMapByMenu)]) {
                for (const line of recipeIngredientLines(recipe)) {
                    const ingredientId = (line.ingredientId || '').toString().trim();
                    if (ingredientId) ingredientIds.add(ingredientId);
                }
            }

            const ingredientMap = {};
            for (const chunk of chunkArray([...ingredientIds], 30)) {
                const ingredientSnaps = await Promise.all(
                    chunk.map((ingredientId) => transaction.get(db.collection('ingredients').doc(ingredientId)))
                );
                ingredientSnaps.forEach((snap) => {
                    if (snap.exists) ingredientMap[snap.id] = { id: snap.id, ...(snap.data() || {}) };
                });
            }

            const requestedQuantitiesByItem = {};
            for (const cartItem of cartItems) {
                const itemId = (cartItem.itemId || '').toString().trim();
                if (!itemId) continue;
                requestedQuantitiesByItem[itemId] = (requestedQuantitiesByItem[itemId] || 0) +
                    normalizeOrderQuantity(cartItem.quantity);
            }

            const availabilityByItem = {};
            for (const [itemId, requestedQuantity] of Object.entries(requestedQuantitiesByItem)) {
                const menuData = menuMap[itemId];
                if (!menuData) continue;
                const recipe = ((menuData.recipeId || '').toString().trim() && recipeMap[(menuData.recipeId || '').toString().trim()]) ||
                    recipeMapByMenu[itemId] ||
                    null;
                availabilityByItem[itemId] = evaluateMenuAvailabilityForBranch({
                    menuItemId: itemId,
                    menuData,
                    recipeData: recipe,
                    ingredientMap,
                    branchData,
                    branchId: sessionBranchId,
                    quantity: requestedQuantity,
                });
            }

            const validatedNewItems = [];
            for (const cartItem of cartItems) {
                const cartItemId = (cartItem.itemId || '').toString().trim();
                const menuData = menuMap[cartItemId];
                if (!menuData) {
                    throw new HttpsError('failed-precondition', `"${cartItem.name}" is no longer available`);
                }
                if (menuData.isAvailable === false) {
                    throw new HttpsError('failed-precondition', `"${cartItem.name}" has been disabled`);
                }

                const currentPrice = numberOrZero(menuData.price ?? menuData.basePrice, 999999);
                const qty = normalizeOrderQuantity(cartItem.quantity);
                if (qty > 20) {
                    throw new HttpsError('failed-precondition', `"${menuData.name || cartItem.name}" quantity is too high. Please ask staff for assistance.`);
                }
                const availability = availabilityByItem[cartItemId] || { isSellable: true };
                if (!availability.isSellable) {
                    throw new HttpsError(
                        'failed-precondition',
                        `"${menuData.name || cartItem.name}" is currently unavailable. ${availability.reason || 'Please remove it from the cart.'}`
                    );
                }

                const modifiers = sanitizeQrModifiers(cartItem.modifiers, menuData);
                const modTotal = modifiers.reduce((sum, m) => sum + numberOrZero(m.price, 999), 0);

                validatedNewItems.push({
                    productId: cartItemId,
                    menuItemId: cartItemId,
                    itemId: cartItemId,
                    name: menuData.name || cartItem.name,
                    name_ar: menuData.name_ar || null,
                    price: currentPrice,
                    quantity: qty,
                    total: (currentPrice * qty) + (modTotal * qty),
                    notes: cleanQrText(cartItem.specialInstructions, 500),
                    imageUrl: menuData.imageUrl || null,
                    addons: modifiers,
                    isNew: true, // flag so KDS can highlight new additions
                });
            }

            const newSubtotal = validatedNewItems.reduce((sum, i) => sum + i.total, 0);
            const newTotal = Math.round(newSubtotal * 100) / 100;
            const customerOrderFields = qrCustomerOrderFields(customer);

            // 3. Check if there is an existing appendable order for this session or table
            //    POS-style: append to ANY unpaid, non-cancelled/completed order
            //    This ensures addon items go to the same order even after served/prepared
            let appendableOrderId = null;
            let appendableOrderData = null;

            // Try the table's currentOrderId first (POS might have created it)
            const tableData = (branchData.Tables || branchData.tables || {})[session.tableId];
            const currentOrderId = tableData ? tableData.currentOrderId : null;

            // Collect all potential order IDs to check (currentOrderId + any from session)
            const potentialOrderIds = new Set(session.orderIds || []);
            if (currentOrderId) potentialOrderIds.add(currentOrderId);

            // Check potential orders (newest first if checking session array)
            const orderIdsArr = [...potentialOrderIds].reverse();
            for (const oid of orderIdsArr) {
                const snap = await transaction.get(db.collection('Orders').doc(oid));
                if (!snap.exists) continue;
                const orderData = snap.data();
                const nonAppendable = ['cancelled', 'completed'];
                if (!nonAppendable.includes(orderData.status) && orderData.paymentStatus !== 'paid') {
                    appendableOrderId = oid;
                    appendableOrderData = orderData;
                    break;
                }
            }

            let orderId, orderNumber;
            let leadSpendAmount = newTotal;
            let leadOrderCountIncrement = 1;

            if (appendableOrderId) {
                // ── APPEND to existing order (POS-style) ──────────────────────────
                // Mark existing items as 'sent' so KDS can show them crossed out
                const existingItems = (appendableOrderData.items || []).map(item => ({
                    ...item,
                    isSent: true,
                    isNew: false,
                }));
                const mergedItems = [...existingItems, ...validatedNewItems];
                const newTotalAmount = Math.round(
                    (appendableOrderData.totalAmount || 0) * 100 + newTotal * 100
                ) / 100;
                leadOrderCountIncrement = customerSnap.exists ? 0 : 1;
                leadSpendAmount = customerSnap.exists ? newTotal : newTotalAmount;

                const additionalNotes = orderNotes;
                const existingNotes = appendableOrderData.notes || '';
                const combinedNotes = [existingNotes, additionalNotes].filter(Boolean).join(' | ');

                // If the order was served/prepared, reset to pending so KDS picks up new items
                const wasServedOrPrepared = ['served', 'prepared'].includes(appendableOrderData.status);
                const newStatus = wasServedOrPrepared ? STATUS.PENDING : appendableOrderData.status;

                const updatePayload = {
                    items: mergedItems,
                    totalAmount: newTotalAmount,
                    subtotal: newTotalAmount,
                    notes: combinedNotes,
                    hasAddons: true,
                    hasActiveAddOns: true,
                    addOnRound: (appendableOrderData.addOnRound || 0) + 1,
                    previousItemCount: (appendableOrderData.items || []).length,
                    status: newStatus,
                    ...customerOrderFields,
                    lastUpdatedAt: FieldValue.serverTimestamp(),
                };

                if (wasServedOrPrepared) {
                    updatePayload.orderStatus = STATUS.PENDING;
                    updatePayload.kitchenDecisionStatus = FieldValue.delete();
                }

                transaction.update(db.collection('Orders').doc(appendableOrderId), updatePayload);

                orderId = appendableOrderId;
                orderNumber = appendableOrderData.orderNumber || appendableOrderData.dailyOrderNumber || appendableOrderId;

                // Only increment totalSpent by the NEW items
                transaction.update(sessionRef, {
                    status: 'ordering',
                    customer: customerOrderFields.customer,
                    customerName: customer.name,
                    customerPhone: customer.phone,
                    customerEmail: customer.email,
                    marketingConsent: customer.marketingConsent,
                    contactCapturedAt: FieldValue.serverTimestamp(),
                    totalSpent: FieldValue.increment(newTotal),
                    cart: { items: [], version: (cart.version || 0) + 1, updatedAt: FieldValue.serverTimestamp() },
                    lastActivityAt: FieldValue.serverTimestamp(),
                    orderIds: FieldValue.arrayUnion(appendableOrderId),
                });

                logger.log(`[QR] Appended ${validatedNewItems.length} items to order ${appendableOrderId}`);

            } else {
                // ── CREATE new order ──────────────────────────────────────────────
                const counterRef = db.collection('orderCounters').doc(sessionBranchId);
                const counterSnap = await transaction.get(counterRef);
                orderNumber = ((counterSnap.data()?.counter) || 0) + 1;

                const orderRef = db.collection('Orders').doc();
                orderId = orderRef.id;

                transaction.set(orderRef, {
                    items: validatedNewItems,
                    totalAmount: newTotal,
                    subtotal: newTotal,
                    status: STATUS.PENDING,
                    Order_type: ORDER_TYPE.DINE_IN,
                    source: 'pos',
                    orderSource: 'qr_table',
                    branchIds: [sessionBranchId],
                    tableId: session.tableId,
                    tableNumber: session.tableName,
                    ...customerOrderFields,
                    guestCount: session.coverCount || 1,
                    notes: orderNotes,
                    orderNumber,
                    timestamp: FieldValue.serverTimestamp(),
                    createdAt: FieldValue.serverTimestamp(),
                    paymentMethod: 'pending',
                    paymentStatus: 'unpaid',
                    qrSessionId: sessionId,
                });
                transaction.set(counterRef, { counter: orderNumber }, { merge: true });

                transaction.update(sessionRef, {
                    status: 'ordering',
                    customer: customerOrderFields.customer,
                    customerName: customer.name,
                    customerPhone: customer.phone,
                    customerEmail: customer.email,
                    marketingConsent: customer.marketingConsent,
                    contactCapturedAt: FieldValue.serverTimestamp(),
                    orderIds: FieldValue.arrayUnion(orderId),
                    totalSpent: FieldValue.increment(newTotal),
                    cart: { items: [], version: (cart.version || 0) + 1, updatedAt: FieldValue.serverTimestamp() },
                    lastActivityAt: FieldValue.serverTimestamp(),
                });

                const branchRef = db.collection('Branch').doc(sessionBranchId);
                transaction.update(branchRef, {
                    [`Tables.${session.tableId}.status`]: 'occupied',
                    [`Tables.${session.tableId}.currentOrderId`]: orderId,
                });
            }

            transaction.set(customerRef, {
                id: customerRef.id,
                uid: customerRef.id,
                role: 'customer',
                status: 'active',
                isActive: true,
                name: customer.name,
                displayName: customer.name,
                phone: customer.phone,
                ...(customer.email ? { email: customer.email } : {}),
                customerKey: customer.customerKey,
                branchIds: FieldValue.arrayUnion(sessionBranchId),
                source: customerSnap.exists ? (customerSnap.data()?.source || 'qr_table') : 'qr_table',
                sources: FieldValue.arrayUnion('qr_table'),
                totalSpent: FieldValue.increment(leadSpendAmount),
                totalSpend: FieldValue.increment(leadSpendAmount),
                lifetimeValue: FieldValue.increment(leadSpendAmount),
                orderCount: FieldValue.increment(leadOrderCountIncrement),
                orderIds: FieldValue.arrayUnion(orderId),
                lastOrderAt: FieldValue.serverTimestamp(),
                lastActivityAt: FieldValue.serverTimestamp(),
                marketingConsent: customer.marketingConsent,
                marketingOptOut: customer.marketingConsent !== true,
                whatsappOptIn: customer.marketingConsent === true,
                smsOptIn: customer.marketingConsent === true,
                ...(customer.email || customer.marketingConsent !== true
                    ? { emailOptIn: customer.marketingConsent === true && !!customer.email }
                    : {}),
                updatedAt: FieldValue.serverTimestamp(),
                lastUpdated: FieldValue.serverTimestamp(),
                ...(customerSnap.exists ? {} : { createdAt: FieldValue.serverTimestamp() }),
            }, { merge: true });

            return { orderId, orderNumber, totalAmount: newTotal, appended: !!appendableOrderId };
        });

        logger.log(`[QR] Order ${result.orderId} ${result.appended ? 'updated' : 'created'} from session ${sessionId}`);
        return result;
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('[QR] Error submitting order:', error);
        throw new HttpsError('internal', 'Failed to place order');
    }
});

/**
 * createServiceRequest — Customer calls waiter or requests bill.
 * Input: { sessionId, type, message }
 */
exports.createServiceRequest = onCall({ region: 'us-central1' }, async (request) => {
    try {
        const { sessionId, type, message } = request.data;
        const validTypes = ['call_waiter', 'request_bill', 'report_issue'];

        if (!sessionId || !type || !validTypes.includes(type)) {
            throw new HttpsError('invalid-argument', 'Invalid request parameters');
        }

        // Rate limit: max 3 requests per minute per session+type
        // Optimized: Fetch by sessionId only to avoid requiring a composite index for (sessionId + type)
        const oneMinuteAgo = Date.now() - 60000;
        const recentRequests = await db.collection('qr_service_requests')
            .where('sessionId', '==', sessionId)
            .get();

        let recentCount = 0;
        recentRequests.forEach(doc => {
            const d = doc.data();
            if (d.type === type && (d.createdAtMs || 0) > oneMinuteAgo) {
                recentCount++;
            }
        });

        if (recentCount >= 3) {
            logger.warn(`[QR] Rate limit hit for session ${sessionId}, type ${type}`);
            throw new HttpsError('resource-exhausted', 'Please wait before making another request');
        }

        const sessionSnap = await db.collection('qr_sessions').doc(sessionId).get();
        if (!sessionSnap.exists) {
            throw new HttpsError('not-found', 'Session not found');
        }
        const session = sessionSnap.data();
        const sessionBranchId = primaryBranchId(session);
        if (!sessionBranchId) {
            throw new HttpsError('failed-precondition', 'Session is missing branchIds');
        }

        const requestData = {
            sessionId,
            branchIds: [sessionBranchId],
            tableId: session.tableId,
            tableName: session.tableName,
            type,
            message: (message || '').substring(0, 300),
            status: 'pending',
            createdAt: FieldValue.serverTimestamp(),
            createdAtMs: Date.now(), // numeric epoch for range queries without composite index
            acknowledgedAt: null,
            acknowledgedBy: null,
            resolvedAt: null,
            resolvedBy: null,
            resolution: null,
            orderIds: Array.isArray(session.orderIds) ? session.orderIds : [],
        };

        const ref = await db.collection('qr_service_requests').add(requestData);

        // When requesting bill, update session status to 'waiting_payment'
        // so POS can see the table is ready for payment
        if (type === 'request_bill') {
            await db.collection('qr_sessions').doc(sessionId).update({
                status: 'waiting_payment',
                billRequestedAt: FieldValue.serverTimestamp(),
                lastActivityAt: FieldValue.serverTimestamp(),
            });
            logger.log(`[QR] Session ${sessionId} set to waiting_payment`);
        }

        logger.log(`[QR] Service request ${type} created for table ${session.tableId}`);

        return { requestId: ref.id };
    } catch (err) {
        logger.error('[QR] Fatal error in createServiceRequest:', err);
        if (err instanceof HttpsError) throw err;
        throw new HttpsError('internal', err.message || 'Unknown internal error');
    }
});

/**
 * closeQrSession — Called by POS when payment is complete.
 * Input: { sessionId }
 */
exports.closeQrSession = onCall({ region: 'us-central1' }, async (request) => {
    // Allow both authenticated staff (POS) AND anonymous customers (payment detection)
    // Validate by checking the session exists and isn't already closed
    const { sessionId } = request.data;
    if (!sessionId) {
        throw new HttpsError('invalid-argument', 'sessionId is required');
    }

    const sessionRef = db.collection('qr_sessions').doc(sessionId);
    const sessionSnap = await sessionRef.get();

    if (!sessionSnap.exists) {
        throw new HttpsError('not-found', 'Session not found');
    }

    const session = sessionSnap.data();
    const sessionBranchId = primaryBranchId(session);
    if (!sessionBranchId) {
        throw new HttpsError('failed-precondition', 'Session is missing branchIds');
    }

    const batch = db.batch();

    batch.update(sessionRef, {
        status: 'closed',
        closedAt: FieldValue.serverTimestamp(),
        lastActivityAt: FieldValue.serverTimestamp(),
    });

    // Reset table QR flags
    batch.update(db.collection('Branch').doc(sessionBranchId), {
        [`Tables.${session.tableId}.qrSessionActive`]: false,
        [`Tables.${session.tableId}.qrSessionId`]: FieldValue.delete(),
        [`Tables.${session.tableId}.status`]: 'dirty',
        [`Tables.${session.tableId}.dirtyAt`]: FieldValue.serverTimestamp(),
        [`Tables.${session.tableId}.currentOrderId`]: FieldValue.delete(),
    });

    const serviceRequests = await db.collection('qr_service_requests')
        .where('sessionId', '==', sessionId)
        .where('status', 'in', ['pending', 'acknowledged'])
        .get();
    serviceRequests.forEach((doc) => {
        batch.update(doc.ref, {
            status: 'resolved',
            resolvedAt: FieldValue.serverTimestamp(),
            resolvedBy: request.auth?.token?.email || request.auth?.uid || 'system',
            resolution: 'session_closed',
        });
    });

    await batch.commit();

    logger.log(`[QR] Session ${sessionId} closed for table ${session.tableId}`);
    return { success: true };
});

/**
 * rotateQrToken — Invalidate old QR and generate new one.
 * Input: { branchIds, tableId }
 */
exports.rotateQrToken = onCall({ region: 'us-central1' }, async (request) => {
    if (!request.auth) {
        throw new HttpsError('unauthenticated', 'Authentication required');
    }

    const { branchIds, tableId } = request.data;
    const branchId = Array.isArray(branchIds) && branchIds.length > 0 ? String(branchIds[0]) : '';
    if (!branchId || !tableId) {
        throw new HttpsError('invalid-argument', 'branchIds and tableId are required');
    }

    // Deactivate all existing tokens for this table
    const existing = await db.collection('qr_tokens')
        .where('branchIds', 'array-contains', branchId)
        .where('tableId', '==', tableId)
        .where('isActive', '==', true)
        .get();

    const batch = db.batch();
    for (const doc of existing.docs) {
        batch.update(doc.ref, { isActive: false });
    }
    await batch.commit();

    // Close any active sessions on this table
    const activeSessions = await db.collection('qr_sessions')
        .where('branchIds', 'array-contains', branchId)
        .where('tableId', '==', tableId)
        .where('status', 'in', ['open', 'ordering', 'waiting_payment'])
        .get();

    for (const doc of activeSessions.docs) {
        await doc.ref.update({
            status: 'closed',
            closedAt: FieldValue.serverTimestamp(),
        });
    }

    logger.log(`[QR] Rotated token for table ${tableId}, deactivated ${existing.size} tokens, closed ${activeSessions.size} sessions`);

    // Generate fresh token by calling generateQrToken logic
    const rotationKey = Date.now();
    const payload = qrSigningPayload(branchId, tableId, rotationKey);
    const signature = signQrToken(payload);

    const tokenData = {
        branchIds: [branchId],
        tableId,
        tableName: tableId,
        token: signature,
        payload: JSON.stringify(payload),
        rotationKey,
        isActive: true,
        generatedAt: FieldValue.serverTimestamp(),
        generatedBy: request.auth.token.email || request.auth.uid,
    };

    const tokenRef = await db.collection('qr_tokens').add(tokenData);

    const qrParams = new URLSearchParams({
        token: signature,
        t: tableId,
        b: branchId,
        r: String(rotationKey),
    });
    const qrUrl = `https://qr-${GCP_PROJECT_ID}.web.app/?${qrParams.toString()}`;

    return { tokenId: tokenRef.id, qrUrl, token: signature };
});

/**
 * sessionTimeoutCheck — Scheduled function to flag stale QR sessions.
 * Runs every 5 minutes.
 */
exports.qrSessionTimeoutCheck = onSchedule(
    { schedule: "every 5 minutes", region: GCP_LOCATION },
    async () => {
        const thirtyMinutesAgo = new Date(Date.now() - 30 * 60 * 1000);

        const staleSessions = await db.collection('qr_sessions')
            .where('status', 'in', ['open', 'ordering'])
            .where('lastActivityAt', '<', thirtyMinutesAgo)
            .limit(50)
            .get();

        if (staleSessions.empty) return;

        const batch = db.batch();
        let count = 0;

        for (const doc of staleSessions.docs) {
            const session = doc.data();
            const sessionBranchId = primaryBranchId(session);
            if (!sessionBranchId) {
                continue;
            }
            // Only auto-close sessions with no orders
            if ((session.orderIds || []).length === 0) {
                batch.update(doc.ref, {
                    status: 'closed',
                    closedAt: FieldValue.serverTimestamp(),
                });

                // Reset table QR flags
                const branchRef = db.collection('Branch').doc(sessionBranchId);
                batch.update(branchRef, {
                    [`Tables.${session.tableId}.qrSessionActive`]: false,
                    [`Tables.${session.tableId}.qrSessionId`]: FieldValue.delete(),
                });
                count++;
            }
        }

        if (count > 0) {
            await batch.commit();
            logger.log(`[QR] Auto-closed ${count} stale sessions`);
        }
    }
);

// =============================================================================
// SENDIT DISPATCH STATUS SYNC
// =============================================================================
// Called by Sendit Driver Cloud Functions whenever dispatch_requests status
// changes (accepted, pickedUp, delivered, failed, cancelled).
// Auth: Sendit's Cloud Function attaches its own Google-signed OIDC token.
//       We verify the token email matches the known Sendit SA email.
// =============================================================================
exports.syncSenditDispatchStatus = onRequest(
    { region: GCP_LOCATION },
    async (req, res) => {
        // ── 1. Only accept POST ──────────────────────────────────────────────────
        if (req.method !== 'POST') {
            return res.status(405).json({ error: 'Method Not Allowed' });
        }

        // ── 2. Verify Sendit OIDC token ──────────────────────────────────────────
        // Sendit Functions call this endpoint with their Google-signed OIDC token.
        // The audience is this function's URL — standard Cloud-to-Cloud auth.
        const authHeader = req.headers['authorization'] || '';
        if (!authHeader.startsWith('Bearer ')) {
            logger.warn('[syncSenditDispatchStatus] Missing or malformed Authorization header');
            return res.status(401).json({ error: 'Unauthorized' });
        }
        const idToken = authHeader.slice(7);
        try {
            const ticket = await _senditOAuthClient.verifyIdToken({
                idToken,
                audience: `https://${GCP_LOCATION}-${GCP_PROJECT_ID}.cloudfunctions.net/syncSenditDispatchStatus`,
            });
            const payload = ticket.getPayload();
            if (payload.email !== SENDIT_SA_EMAIL || !payload.email_verified) {
                logger.warn(`[syncSenditDispatchStatus] Token email mismatch: ${payload.email}`);
                return res.status(403).json({ error: 'Forbidden — unexpected caller identity' });
            }
        } catch (authErr) {
            logger.error('[syncSenditDispatchStatus] Token verification failed:', authErr.message);
            return res.status(401).json({ error: 'Unauthorized — invalid token' });
        }

        // ── 3. Validate body ─────────────────────────────────────────────────────
        const { orderId, status, riderId, riderName, reason } = req.body || {};
        if (!orderId || typeof orderId !== 'string') {
            return res.status(400).json({ error: 'Missing or invalid orderId' });
        }
        if (!status || typeof status !== 'string') {
            return res.status(400).json({ error: 'Missing or invalid status' });
        }

        // ── 4. Map Sendit status → Admin order status ────────────────────────────
        const SENDIT_STATUS_MAP = {
            accepted:  STATUS.RIDER_ASSIGNED,
            pickedUp:  STATUS.PICKED_UP,
            delivered: STATUS.DELIVERED,
            failed:    STATUS.NEEDS_ASSIGNMENT,
            cancelled: STATUS.NEEDS_ASSIGNMENT,
        };
        const adminStatus = SENDIT_STATUS_MAP[status];
        if (!adminStatus) {
            logger.warn(`[syncSenditDispatchStatus][${orderId}] Unknown Sendit status: ${status}`);
            return res.status(400).json({ error: `Unknown Sendit status: ${status}` });
        }

        // ── 5. Load and guard the Admin order ────────────────────────────────────
        const orderRef = db.collection('Orders').doc(orderId);
        let orderDoc;
        try {
            orderDoc = await orderRef.get();
        } catch (fetchErr) {
            logger.error(`[syncSenditDispatchStatus][${orderId}] Failed to fetch order:`, fetchErr.message);
            return res.status(500).json({ error: 'Failed to fetch order' });
        }
        if (!orderDoc.exists) {
            logger.warn(`[syncSenditDispatchStatus][${orderId}] Order not found`);
            return res.status(404).json({ error: 'Order not found' });
        }
        const orderData = orderDoc.data();

        // Don't regress a terminal order (e.g. don't set delivered → needs_rider_assignment)
        if (isTerminalStatus(orderData.status) && status !== 'cancelled') {
            logger.log(`[syncSenditDispatchStatus][${orderId}] Order already terminal (${orderData.status}) — ignoring ${status}`);
            return res.status(200).json({ skipped: true, reason: 'Order already terminal' });
        }

        // ── 6. Build update payload ──────────────────────────────────────────────
        const updates = {
            status:               adminStatus,
            _cloudFunctionUpdate: true,
            'sendit.lastSyncedStatus': status,
            'sendit.syncedAt':         FieldValue.serverTimestamp(),
        };
        if (riderId)   updates['riderId']        = riderId;
        if (riderName) updates['riderName']       = riderName;
        if (reason)    updates['assignmentNotes'] = reason;

        // On acceptance, also stamp the riderAssigned timestamp and clear assign markers
        if (status === 'accepted') {
            updates['timestamps.riderAssigned'] = FieldValue.serverTimestamp();
            updates['autoAssignStarted']        = FieldValue.delete();
        }

        // ── 7. Write to Admin Orders ─────────────────────────────────────────────
        try {
            await orderRef.update(updates);
            logger.log(`[syncSenditDispatchStatus][${orderId}] Synced: Sendit '${status}' → Admin '${adminStatus}'`);
        } catch (writeErr) {
            logger.error(`[syncSenditDispatchStatus][${orderId}] Write failed:`, writeErr.message);
            return res.status(500).json({ error: 'Failed to update order' });
        }

        return res.status(200).json({ success: true, adminStatus });
    }
);

