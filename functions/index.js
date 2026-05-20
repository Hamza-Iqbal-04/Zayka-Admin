const { onDocumentUpdated, onDocumentCreated, onDocumentWritten } = require("firebase-functions/v2/firestore");
const { onRequest, onCall, HttpsError } = require("firebase-functions/v2/https");
const { onSchedule } = require("firebase-functions/v2/scheduler"); // <--- V2 Scheduler
const { setGlobalOptions } = require("firebase-functions/v2"); // <--- Import Global Options
const { defineSecret } = require("firebase-functions/params");
const { getFirestore, FieldValue, GeoPoint, Timestamp } = require("firebase-admin/firestore");
const { CloudTasksClient } = require("@google-cloud/tasks");
const { OAuth2Client } = require("google-auth-library");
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

// --- GLOBAL OPTIONS (Fix for regional Cloud Run CPU quota during deployments) ---
// Use the gen1 fractional CPU profile for 2nd gen functions so this project can
// deploy safely inside the current regional Cloud Run CPU quota.
setGlobalOptions({ maxInstances: 2, cpu: "gcf_gen1" });

admin.initializeApp();
const db = admin.firestore();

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
const MYFATOORAH_API_KEY_SECRET = defineSecret("MYFATOORAH_API_KEY");
const MYFATOORAH_BASE_URL_SECRET = defineSecret("MYFATOORAH_BASE_URL");
const MYFATOORAH_SECRET_OPTIONS = [
    MYFATOORAH_API_KEY_SECRET,
    MYFATOORAH_BASE_URL_SECRET,
];
const taskAuthClient = new OAuth2Client();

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
    if (isRafeeqEmulatorTestRequest(request)) {
        return rafeeqEmulatorTestStaff();
    }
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
    const legacyBranchId = data?.branchId ?? data?.branch_id;
    if (legacyBranchId !== undefined && legacyBranchId !== null && legacyBranchId.toString().trim()) {
        ids.push(legacyBranchId.toString().trim());
    }
    return [...new Set(ids)];
}

function primaryBranchId(data) {
    return orderBranchIds(data)[0] || '';
}

const MENU_AVAILABILITY_VERSION = 1;
const MENU_AVAILABILITY_SOURCE = 'backend_recipe_stock_v1';
const LOW_STOCK_NOTIFICATION_SOURCE = 'backend_ingredient_low_stock_v1';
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
    resetAudienceState = false,
}) {
    const cleanBranchIds = normalizeIdList(branchIds);
    const cleanDedupeKey = (dedupeKey || `${type}:${entityType}:${entityId}:${cleanBranchIds.join(',')}`).toString();
    const nowMs = Date.now();
    const payload = {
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
        handledAt: null,
        handledBy: '',
        handledByName: '',
        handledAction: '',
    };
    if (resetAudienceState === true) {
        payload.readBy = [];
        payload.dismissedBy = [];
    }
    return payload;
}

function queueAppNotification(batch, notification) {
    const payload = appNotificationPayload(notification);
    const ref = db.collection(APP_NOTIFICATIONS_COLLECTION)
        .doc(safeNotificationDocId(payload.dedupeKey));
    batch.set(ref, payload, { merge: true });
}

function queueAppNotificationHandled(batch, dedupeKey, {
    handledBy = 'system',
    handledByName = '',
    handledAction = 'handled',
} = {}) {
    if (!dedupeKey) return false;
    const ref = db.collection(APP_NOTIFICATIONS_COLLECTION)
        .doc(safeNotificationDocId(dedupeKey));
    batch.set(ref, {
        status: 'handled',
        handledAt: FieldValue.serverTimestamp(),
        handledBy: (handledBy || 'system').toString(),
        handledByName: (handledByName || handledBy || 'system').toString(),
        handledAction: (handledAction || 'handled').toString(),
    }, { merge: true });
    return true;
}

function queueAppNotificationRefHandled(batch, ref, {
    handledBy = 'system',
    handledByName = '',
    handledAction = 'handled',
} = {}) {
    if (!ref) return false;
    batch.set(ref, {
        status: 'handled',
        handledAt: FieldValue.serverTimestamp(),
        handledBy: (handledBy || 'system').toString(),
        handledByName: (handledByName || handledBy || 'system').toString(),
        handledAction: (handledAction || 'handled').toString(),
    }, { merge: true });
    return true;
}

async function writeAppNotification(notification) {
    const batch = db.batch();
    queueAppNotification(batch, notification);
    await batch.commit();
}

async function markAppNotificationHandled(dedupeKey, {
    handledBy = 'system',
    handledByName = '',
    handledAction = 'handled',
} = {}) {
    if (!dedupeKey) return;
    const ref = db.collection(APP_NOTIFICATIONS_COLLECTION)
        .doc(safeNotificationDocId(dedupeKey));
    const snap = await ref.get();
    if (!snap.exists) return;
    await ref.set({
        status: 'handled',
        handledAt: FieldValue.serverTimestamp(),
        handledBy: (handledBy || 'system').toString(),
        handledByName: (handledByName || handledBy || 'system').toString(),
        handledAction: (handledAction || 'handled').toString(),
    }, { merge: true });
}

function firstNonEmpty(...values) {
    for (const value of values) {
        const clean = value === undefined || value === null ? '' : value.toString().trim();
        if (clean) return clean;
    }
    return '';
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
        return safeStockNumber(
            value.quantity ??
            value.stock ??
            value.value ??
            value.available ??
            value.threshold ??
            value.min ??
            value.minStock ??
            value.reorderLevel
        );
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

function timestampMillis(value) {
    if (!value) return null;
    if (typeof value === 'number') return Number.isFinite(value) ? value : null;
    if (value instanceof Date) return value.getTime();
    if (typeof value.toDate === 'function') {
        const parsed = value.toDate();
        return parsed instanceof Date && !Number.isNaN(parsed.getTime()) ? parsed.getTime() : null;
    }
    if (typeof value === 'object') {
        if (typeof value._seconds === 'number') {
            return (value._seconds * 1000) + Math.floor((value._nanoseconds || 0) / 1000000);
        }
        if (typeof value.seconds === 'number') {
            return (value.seconds * 1000) + Math.floor((value.nanoseconds || 0) / 1000000);
        }
    }
    if (typeof value === 'string') {
        const parsed = Date.parse(value);
        return Number.isNaN(parsed) ? null : parsed;
    }
    return null;
}

function branchExpiryBatchRows(data, branchId) {
    const rawMap = data?.branchExpiryBatches || {};
    const rawRows = Array.isArray(rawMap?.[branchId]) ? rawMap[branchId] : [];
    const rows = rawRows
        .filter((entry) => entry && typeof entry === 'object')
        .map((entry, index) => ({
            ...entry,
            batchId: (entry.batchId || `legacy_${branchId}_${index}`).toString(),
            quantity: safeStockNumber(entry.quantity),
        }))
        .filter((entry) => entry.quantity > 0);
    const onHand = branchStockOnHand(data, branchId);
    const batchTotal = rows.reduce((sum, entry) => sum + safeStockNumber(entry.quantity), 0);
    if (onHand > batchTotal + 0.0001) {
        const useLegacyIngredientExpiry = rawRows.length === 0;
        const expiryMs = useLegacyIngredientExpiry ? timestampMillis(data?.expiryDate) : null;
        rows.push({
            batchId: `legacy_unbatched_${branchId}`,
            quantity: onHand - batchTotal,
            expiryDate: useLegacyIngredientExpiry ? data?.expiryDate || null : null,
            status: expiryMs ? 'active' : 'unknown_expiry',
            warning: expiryMs ? null : 'Legacy perishable stock has no batch expiry date.',
        });
    }
    return rows;
}

function branchUsableStock(data, branchId) {
    if (data?.isPerishable !== true) return branchStockOnHand(data, branchId);
    const nowMs = Date.now();
    return branchExpiryBatchRows(data, branchId).reduce((sum, batch) => {
        const expiryMs = timestampMillis(batch.expiryDate || batch.expiryAt);
        const status = (batch.status || '').toString();
        if (!expiryMs || status === 'unknown_expiry') return sum;
        if (expiryMs < nowMs || status === 'expired') return sum;
        return sum + safeStockNumber(batch.quantity);
    }, 0);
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
        return safeStockNumber(
            data?.minStockThreshold ??
            data?.minThreshold ??
            data?.reorderLevel ??
            data?.reorderPoint ??
            data?.minimumStock
        );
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

        const onHand = branchUsableStock(ingredient, branchId);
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

function ingredientDisplayName(data, ingredientId = '') {
    return firstNonEmpty(
        data?.name,
        data?.itemName,
        data?.ingredientName,
        ingredientId,
        'Ingredient'
    );
}

function ingredientLowStockDedupeKey(ingredientId, branchId) {
    return `ingredient_low_stock:${ingredientId}:${branchId}`;
}

function ingredientLowStockNotificationRef(ingredientId, branchId) {
    return db.collection(APP_NOTIFICATIONS_COLLECTION)
        .doc(safeNotificationDocId(ingredientLowStockDedupeKey(ingredientId, branchId)));
}

function ingredientNotificationBranchIds(data) {
    if (!data) return [];
    const branchSet = new Set(normalizeIdList(data.branchIds));
    const mapFields = [
        'branchStocks',
        'branchMinThresholds',
        'branchReservedStocks',
        'branchExpiryBatches',
        'branchParLevels',
    ];
    for (const field of mapFields) {
        const map = data[field];
        if (map && typeof map === 'object' && !Array.isArray(map)) {
            Object.keys(map)
                .map((id) => (id || '').toString().trim())
                .filter(Boolean)
                .forEach((id) => branchSet.add(id));
        }
    }
    return [...branchSet].sort();
}

function evaluateIngredientLowStockForBranch(ingredientId, data, branchDataMap, branchId) {
    const threshold = branchMinThreshold(data, branchId);
    const unit = (data?.unit || '').toString().trim();
    const branchData = branchDataMap?.[branchId] || {};

    if (!data || data.isActive === false) {
        return { shouldAlert: false, reason: 'inactive_or_deleted', threshold, unit };
    }
    const explicitBranches = normalizeIdList(data.branchIds);
    if (explicitBranches.length > 0 && data.isGlobal !== true && !explicitBranches.includes(branchId)) {
        return { shouldAlert: false, reason: 'branch_not_assigned', threshold, unit };
    }
    if (!isIngredientUsableForBranch({ id: ingredientId, ...data }, branchId)) {
        return { shouldAlert: false, reason: 'branch_not_assigned', threshold, unit };
    }
    if (!(threshold > 0)) {
        return { shouldAlert: false, reason: 'invalid_threshold', threshold, unit };
    }

    const usable = branchUsableStock(data, branchId);
    const reserved = branchStockReserved({ id: ingredientId, ...data }, branchId, branchData);
    const available = Math.max(0, usable - reserved);
    const onHand = branchStockOnHand(data, branchId);
    const isLow = available > 0 && available <= threshold;

    return {
        shouldAlert: isLow,
        reason: available <= 0 ? 'out_of_stock' : isLow ? 'low_stock' : 'restored',
        onHand,
        usable,
        reserved,
        available,
        threshold,
        unit,
    };
}

function queueIngredientLowStockNotification(batch, {
    ingredientId,
    ingredientData,
    branchId,
    branchDataMap,
    status,
    source,
    resetAudienceState = false,
}) {
    const ingredientName = ingredientDisplayName(ingredientData, ingredientId);
    const branchName = branchDisplayName(branchDataMap, branchId);
    const unit = status.unit || ingredientData?.unit || '';
    const available = roundMoney(status.available || 0);
    const threshold = roundMoney(status.threshold || 0);
    queueAppNotification(batch, {
        branchIds: [branchId],
        type: 'ingredient_low_stock',
        category: 'inventory',
        severity: 'warning',
        title: `${ingredientName} is low on stock`,
        body: `${ingredientName} at ${branchName} has ${available} ${unit} available. Minimum threshold is ${threshold} ${unit}.`,
        entityType: 'ingredient',
        entityId: ingredientId,
        routeKey: 'inventory',
        targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
        targetPermissions: ['canManageInventory', 'canManageIngredients'],
        dedupeKey: ingredientLowStockDedupeKey(ingredientId, branchId),
        resetAudienceState,
        metadata: {
            source,
            ingredientId,
            ingredientName,
            branchId,
            branchName,
            unit,
            onHand: roundMoney(status.onHand || 0),
            usable: roundMoney(status.usable || 0),
            available,
            reserved: roundMoney(status.reserved || 0),
            threshold,
        },
    });
}

async function syncIngredientLowStockNotifications(ingredientId, beforeData, afterData, {
    source = LOW_STOCK_NOTIFICATION_SOURCE,
} = {}) {
    let branchIds = [...new Set([
        ...ingredientNotificationBranchIds(beforeData),
        ...ingredientNotificationBranchIds(afterData),
    ])].filter(Boolean).sort();
    if (branchIds.length === 0 && (beforeData?.isGlobal === true || afterData?.isGlobal === true)) {
        branchIds = await allBranchIdsForAvailability();
    }
    if (branchIds.length === 0) return { scanned: 0, alerted: 0, handled: 0 };

    const branchDataMap = await fetchBranchDataMap(branchIds);
    let batch = db.batch();
    let writes = 0;
    let alerted = 0;
    let handled = 0;

    const commitIfNeeded = async (force = false) => {
        if (writes === 0) return;
        if (!force && writes < 420) return;
        await batch.commit();
        batch = db.batch();
        writes = 0;
    };

    for (const branchId of branchIds) {
        try {
            const status = evaluateIngredientLowStockForBranch(
                ingredientId,
                afterData,
                branchDataMap,
                branchId
            );
            const beforeStatus = evaluateIngredientLowStockForBranch(
                ingredientId,
                beforeData,
                branchDataMap,
                branchId
            );
            if (status.shouldAlert) {
                queueIngredientLowStockNotification(batch, {
                    ingredientId,
                    ingredientData: afterData,
                    branchId,
                    branchDataMap,
                    status,
                    source,
                    resetAudienceState: !beforeStatus.shouldAlert,
                });
                alerted++;
                writes++;
            } else {
                if (beforeStatus.shouldAlert || (beforeData && !afterData)) {
                    if (queueAppNotificationHandled(batch, ingredientLowStockDedupeKey(ingredientId, branchId), {
                        handledBy: 'system',
                        handledByName: 'system',
                        handledAction: status.reason || 'low_stock_resolved',
                    })) {
                        handled++;
                        writes++;
                    }
                }
            }
            await commitIfNeeded();
        } catch (error) {
            logger.warn('[LowStock] Failed branch evaluation', {
                ingredientId,
                branchId,
                message: error?.message || String(error),
            });
        }
    }

    await commitIfNeeded(true);
    return { scanned: branchIds.length, alerted, handled };
}

function ingredientIdsFromBranchReservationData(...records) {
    const ids = new Set();
    records.forEach((data) => {
        const reservations = data?.bulkIngredientReservations || {};
        if (!reservations || typeof reservations !== 'object' || Array.isArray(reservations)) return;
        Object.keys(reservations)
            .map((id) => (id || '').toString().trim())
            .filter(Boolean)
            .forEach((id) => ids.add(id));
    });
    return [...ids].sort();
}

async function syncLowStockForReservationChange(branchId, beforeData, afterData, { source = 'branch_reservation_write' } = {}) {
    const ingredientIds = ingredientIdsFromBranchReservationData(beforeData, afterData);
    const result = { scanned: ingredientIds.length, alerted: 0, handled: 0, errors: [] };
    const cleanBranchId = (branchId || '').toString().trim();
    if (!cleanBranchId) return result;
    for (const ingredientId of ingredientIds) {
        try {
            const ingredientSnap = await db.collection('ingredients').doc(ingredientId).get();
            const ingredientData = ingredientSnap.exists ? ingredientSnap.data() || {} : null;
            const beforeStatus = evaluateIngredientLowStockForBranch(
                ingredientId,
                ingredientData,
                { [cleanBranchId]: beforeData || {} },
                cleanBranchId
            );
            const afterStatus = evaluateIngredientLowStockForBranch(
                ingredientId,
                ingredientData,
                { [cleanBranchId]: afterData || {} },
                cleanBranchId
            );
            const batch = db.batch();
            if (afterStatus.shouldAlert) {
                queueIngredientLowStockNotification(batch, {
                    ingredientId,
                    ingredientData,
                    branchId: cleanBranchId,
                    branchDataMap: { [cleanBranchId]: afterData || {} },
                    status: afterStatus,
                    source,
                    resetAudienceState: !beforeStatus.shouldAlert,
                });
                await batch.commit();
                result.alerted += 1;
            } else if (beforeStatus.shouldAlert) {
                queueAppNotificationHandled(batch, ingredientLowStockDedupeKey(ingredientId, cleanBranchId), {
                    handledBy: 'system',
                    handledByName: 'system',
                    handledAction: afterStatus.reason || 'low_stock_resolved',
                });
                await batch.commit();
                result.handled += 1;
            }
        } catch (error) {
            const message = error?.message || String(error);
            result.errors.push({ ingredientId, message });
            logger.warn('[LowStock] Failed reservation low-stock sync', { ingredientId, message });
        }
    }
    return result;
}

async function sweepIngredientLowStockNotifications() {
    const result = {
        ingredientsScanned: 0,
        activeNotificationsScanned: 0,
        alerted: 0,
        handled: 0,
        errors: [],
    };
    const branchDataCache = {};
    const fetchCachedBranchDataMap = async (branchIds) => {
        const cleanBranchIds = normalizeIdList(branchIds);
        const missingBranchIds = cleanBranchIds.filter((id) => {
            return !Object.prototype.hasOwnProperty.call(branchDataCache, id);
        });
        if (missingBranchIds.length > 0) {
            Object.assign(branchDataCache, await fetchBranchDataMap(missingBranchIds));
        }
        return cleanBranchIds.reduce((map, id) => {
            map[id] = branchDataCache[id] || {};
            return map;
        }, {});
    };

    let batch = db.batch();
    let writes = 0;
    const commitIfNeeded = async (force = false) => {
        if (writes === 0) return;
        if (!force && writes < 420) return;
        await batch.commit();
        batch = db.batch();
        writes = 0;
    };

    const ingredientsSnap = await db.collection('ingredients').get();
    result.ingredientsScanned = ingredientsSnap.size;
    for (const ingredientDoc of ingredientsSnap.docs) {
        const ingredientId = ingredientDoc.id;
        const ingredientData = ingredientDoc.data() || {};
        if (ingredientData.isActive === false) continue;
        let branchIds = ingredientNotificationBranchIds(ingredientData);
        if (branchIds.length === 0 && ingredientData.isGlobal === true) {
            branchIds = await allBranchIdsForAvailability();
        }
        if (branchIds.length === 0) continue;
        const branchDataMap = await fetchCachedBranchDataMap(branchIds);

        for (const branchId of branchIds) {
            try {
                const status = evaluateIngredientLowStockForBranch(
                    ingredientId,
                    ingredientData,
                    branchDataMap,
                    branchId
                );
                if (!status.shouldAlert) continue;

                const notificationRef = ingredientLowStockNotificationRef(ingredientId, branchId);
                const notificationSnap = await notificationRef.get();
                const notificationData = notificationSnap.exists ? notificationSnap.data() || {} : {};
                if (notificationSnap.exists && (notificationData.status || 'active') === 'active') {
                    continue;
                }

                queueIngredientLowStockNotification(batch, {
                    ingredientId,
                    ingredientData,
                    branchId,
                    branchDataMap,
                    status,
                    source: 'scheduled_sweep',
                    resetAudienceState: true,
                });
                result.alerted += 1;
                writes += 1;
                await commitIfNeeded();
            } catch (error) {
                const message = error?.message || String(error);
                result.errors.push({ ingredientId, branchId, message });
                logger.warn('[LowStock] Sweep ingredient evaluation failed', { ingredientId, branchId, message });
            }
        }
    }

    const notificationSnap = await db.collection(APP_NOTIFICATIONS_COLLECTION)
        .where('type', '==', 'ingredient_low_stock')
        .limit(1000)
        .get();
    const activeDocs = notificationSnap.docs.filter((doc) => {
        const data = doc.data() || {};
        return (data.status || 'active') === 'active';
    });
    result.activeNotificationsScanned = activeDocs.length;

    for (const notificationDoc of activeDocs) {
        const notificationData = notificationDoc.data() || {};
        const metadata = notificationData.metadata && typeof notificationData.metadata === 'object'
            ? notificationData.metadata
            : {};
        const ingredientId = firstNonEmpty(metadata.ingredientId, notificationData.entityId);
        const branchId = firstNonEmpty(metadata.branchId, normalizeIdList(notificationData.branchIds)[0]);
        try {
            if (!ingredientId || !branchId) {
                queueAppNotificationRefHandled(batch, notificationDoc.ref, {
                    handledBy: 'system',
                    handledByName: 'system',
                    handledAction: 'malformed_low_stock_notification',
                });
                result.handled += 1;
                writes += 1;
                await commitIfNeeded();
                continue;
            }

            const ingredientSnap = await db.collection('ingredients').doc(ingredientId).get();
            const ingredientData = ingredientSnap.exists ? ingredientSnap.data() || {} : null;
            const branchDataMap = await fetchCachedBranchDataMap([branchId]);
            const status = evaluateIngredientLowStockForBranch(
                ingredientId,
                ingredientData,
                branchDataMap,
                branchId
            );
            if (!status.shouldAlert) {
                queueAppNotificationRefHandled(batch, notificationDoc.ref, {
                    handledBy: 'system',
                    handledByName: 'system',
                    handledAction: status.reason || 'low_stock_resolved',
                });
                result.handled += 1;
                writes += 1;
                await commitIfNeeded();
            }
        } catch (error) {
            const message = error?.message || String(error);
            result.errors.push({ notificationId: notificationDoc.id, ingredientId, branchId, message });
            logger.warn('[LowStock] Sweep active notification validation failed', {
                notificationId: notificationDoc.id,
                ingredientId,
                branchId,
                message,
            });
        }
    }

    await commitIfNeeded(true);
    return result;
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
        isPerishable: source.isPerishable === true,
        branchIds: normalizeIdList(source.branchIds),
        branchStocks: source.branchStocks || {},
        branchReservedStocks: source.branchReservedStocks || {},
        branchExpiryBatches: source.branchExpiryBatches || {},
        branchMinThresholds: source.branchMinThresholds || {},
        branchParLevels: source.branchParLevels || {},
        currentStock: safeStockNumber(source.currentStock),
        minStockThreshold: safeStockNumber(source.minStockThreshold),
        minThreshold: safeStockNumber(source.minThreshold),
        reorderLevel: safeStockNumber(source.reorderLevel),
        reorderPoint: safeStockNumber(source.reorderPoint),
        minimumStock: safeStockNumber(source.minimumStock),
        expiryDateMs: timestampMillis(source.expiryDate),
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

        const [menuIds, lowStockResult] = await Promise.all([
            menuItemIdsUsingIngredient(event.params.ingredientId),
            syncIngredientLowStockNotifications(
                event.params.ingredientId,
                beforeData,
                afterData,
                { source: 'ingredient_write' }
            ),
        ]);
        const result = await recomputeMenuItems(menuIds);
        logger.log('[MenuAvailability] ingredient sync complete', {
            ingredientId: event.params.ingredientId,
            lowStock: lowStockResult,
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

        const [menuIds, lowStockResult] = await Promise.all([
            menuItemIdsForBranch(event.params.branchId),
            syncLowStockForReservationChange(event.params.branchId, beforeData, afterData, { source: 'branch_reservation_write' }),
        ]);
        const result = await recomputeMenuItems(menuIds);
        logger.log('[MenuAvailability] branch reservation sync complete', {
            branchId: event.params.branchId,
            lowStock: lowStockResult,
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

exports.ingredientLowStockNotificationSweep = onSchedule(
    { region: GCP_LOCATION, schedule: 'every 15 minutes', timeZone: 'Asia/Qatar', timeoutSeconds: 540, memory: '1GiB' },
    async () => {
        const result = await sweepIngredientLowStockNotifications();
        logger.log('[LowStock] scheduled notification sweep complete', result);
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

function rafeeqExternalOrderIdForStorage(value) {
    if (typeof value === "number" && Number.isFinite(value)) return value;
    const clean = cleanRafeeqString(value);
    if (/^\d+$/.test(clean)) {
        const numeric = Number(clean);
        if (Number.isSafeInteger(numeric)) return numeric;
    }
    return clean;
}

function rafeeqExternalOrderIdForApi(value) {
    return cleanRafeeqString(value);
}

function rafeeqExternalOrderIdQueryValues(value) {
    const clean = rafeeqExternalOrderIdForApi(value);
    const values = [];
    if (clean) values.push(clean);
    if (/^\d+$/.test(clean)) {
        const numeric = Number(clean);
        if (Number.isSafeInteger(numeric)) values.push(numeric);
    }
    return [...new Set(values)];
}

function isRafeeqEmulatorTestRequest(request) {
    if (process.env.FUNCTIONS_EMULATOR !== "true") return false;
    const expected = cleanRafeeqString(process.env.ZAYKA_EMULATOR_TEST_KEY);
    if (!expected) return false;
    const headers = request?.rawRequest?.headers || {};
    const actual = cleanRafeeqString(
        headers["x-zayka-emulator-test-key"] ||
        headers["X-Zayka-Emulator-Test-Key"]
    );
    return actual === expected;
}

function rafeeqEmulatorTestStaff() {
    return {
        id: "emulator-rafeeq-test-admin",
        ref: null,
        data: {
            email: "emulator-rafeeq-test-admin@local.test",
            name: "Rafeeq Emulator Test Admin",
            role: "super_admin",
            branchIds: [],
            permissions: {
                orders: true,
                pos: true,
                kds: true,
            },
        },
    };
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
    if (isRafeeqEmulatorTestRequest(request)) {
        return "emulator:rafeeq-test-admin";
    }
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
    if (isRafeeqEmulatorTestRequest(request)) {
        return rafeeqEmulatorTestStaff();
    }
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
        const id = rafeeqExternalOrderIdForStorage(candidate);
        if (cleanRafeeqString(id)) return id;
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

        const orderIdCandidates = rafeeqExternalOrderIdQueryValues(externalOrderId);
        let matchedOrderDoc = null;
        for (const candidate of orderIdCandidates) {
            const snapshot = await db.collection("Orders")
                .where("externalDelivery.provider", "==", "rafeeq")
                .where("externalDelivery.externalOrderId", "==", candidate)
                .limit(1)
                .get();
            if (!snapshot.empty) {
                matchedOrderDoc = snapshot.docs[0];
                break;
            }
        }
        if (!matchedOrderDoc) {
            logger.warn(`[Rafeeq] Webhook order not found for external id ${externalOrderId}`);
            res.status(202).json({ ok: true, ignored: "order_not_found" });
            return;
        }

        const orderRef = matchedOrderDoc.ref;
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

async function validateTaskAuth(req, res, handlerName) {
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

    const expectedAudience = handlerName === 'processKitchenResponseTask'
        ? KITCHEN_TASK_HANDLER_URL
        : TASK_HANDLER_URL;

    try {
        const ticket = await taskAuthClient.verifyIdToken({
            idToken: token,
            audience: expectedAudience,
        });
        const payload = ticket.getPayload() || {};
        const issuer = payload.iss;
        const email = (payload.email || '').toString();
        const issuerOk = issuer === 'https://accounts.google.com' || issuer === 'accounts.google.com';
        if (!issuerOk) {
            throw new Error(`Unexpected issuer: ${issuer || 'missing'}`);
        }
        if (email !== SERVICE_ACCOUNT_EMAIL) {
            throw new Error('Unexpected service account');
        }
        if (payload.email_verified === false) {
            throw new Error('Service account email is not verified');
        }
        logger.log(`✅ ${handlerName} request authenticated via verified Cloud Tasks OIDC token`);
        return true;
    } catch (error) {
        logger.error(`🔒 SECURITY: OIDC verification failed for ${handlerName}`, {
            message: error?.message || String(error),
            expectedAudience,
            expectedServiceAccount: SERVICE_ACCOUNT_EMAIL,
            ip: req.ip || req.headers['x-forwarded-for'],
            userAgent: req.headers['user-agent'],
        });
        res.status(401).json({
            error: 'Unauthorized',
            message: 'Invalid task authentication token'
        });
        return false;
    }
}

function posPaymentMoney(value) {
    const n = typeof value === 'number' ? value : Number(value);
    return Number.isFinite(n) ? Math.round(n * 100) / 100 : 0;
}

function posPaymentNormalizeStage(raw) {
    const value = (raw || '').toString().trim();
    const lower = value.toLowerCase();
    if (lower === 'paid' || lower === 'collected' || lower === 'delivered' || lower === 'completed') return 'completed';
    if (lower === 'cancelled' || lower === 'canceled' || lower === 'refunded') return 'cancelled';
    if (['pending', 'preparing', 'prepared', 'served'].includes(lower)) return lower;
    return 'pending';
}

function posPaymentOrderType(data) {
    const raw = (data?.Order_type || data?.orderType || data?.type || '').toString().trim().toLowerCase();
    if (raw === 'dinein' || raw === 'dine-in') return 'dine_in';
    if (raw === 'take_away' || raw === 'take-away') return 'takeaway';
    return raw || 'takeaway';
}

function posPaymentStageFromOrder(data) {
    return posPaymentNormalizeStage(data?.orderStatus || data?.status);
}

function posPaymentIsCaptured(data) {
    const status = (data?.paymentStatus || '').toString().trim().toLowerCase();
    return status === 'paid' || data?.isPaid === true;
}

function posPaymentTerminalStatus(orderType) {
    if (orderType === 'pickup') return 'collected';
    if (orderType === 'delivery') return 'delivered';
    return 'paid';
}

function posPaymentShouldFinalize(data) {
    const stage = posPaymentStageFromOrder(data);
    if (stage === 'completed' || stage === 'cancelled') return false;
    const orderType = posPaymentOrderType(data);
    if (orderType === 'dine_in') return stage === 'served' || stage === 'pending';
    if (orderType === 'takeaway' || orderType === 'pickup') return stage === 'prepared';
    return false;
}

function posPaymentTableId(data) {
    return firstNonEmpty(data?.tableId);
}

function posPaymentWillOccupyTableAfterPayment(data, willFinalize) {
    if (willFinalize || posPaymentOrderType(data) !== 'dine_in') return false;
    if (data?.forceCleared === true || data?.tableForceCleared === true) return false;
    const stage = posPaymentStageFromOrder(data);
    if (stage === 'completed' || stage === 'cancelled' || stage === 'served') return false;
    return Boolean(posPaymentTableId(data));
}

function posPaymentTableRootKey(branchData) {
    if (branchData && Object.prototype.hasOwnProperty.call(branchData, 'Tables')) return 'Tables';
    if (branchData && Object.prototype.hasOwnProperty.call(branchData, 'tables')) return 'tables';
    return 'Tables';
}

function posPaymentPaidAmount(data) {
    for (const key of ['paidAmount', 'amountPaid', 'collectedAmount', 'receivedAmount', 'paymentAppliedAmount']) {
        const amount = posPaymentMoney(data?.[key]);
        if (amount > 0) return amount;
    }
    const payments = Array.isArray(data?.payments) ? data.payments : [];
    return posPaymentMoney(payments.reduce((sum, payment) => sum + posPaymentMoney(payment?.appliedAmount || payment?.amount), 0));
}

function posPaymentOrderBranchIds(data) {
    const ids = normalizeIdList(data?.branchIds);
    if (ids.length) return ids;
    return normalizeIdList(data?.branchId);
}

function posPaymentAssertStaffCanAccess(staff, branchIds) {
    const staffData = staff?.data || {};
    if (!staff || staffData.isActive === false) {
        throw new HttpsError('permission-denied', 'Active staff profile is required.');
    }
    if (!branchIds.length) {
        throw new HttpsError('failed-precondition', 'Order is missing branch scope.');
    }
    const role = normalizeStaffRole(staffData.role);
    if (['dev_admin', 'super_admin', 'superadmin'].includes(role)) return;
    const assigned = normalizeIdList(staffData.branchIds);
    if (!branchIds.every((branchId) => assigned.includes(branchId))) {
        throw new HttpsError('permission-denied', 'You can only finalize payments for assigned branches.');
    }
}

function posPaymentItemId(item) {
    return firstNonEmpty(item?.menuItemId, item?.productId, item?.itemId, item?.id);
}

function posPaymentDocPrice(data) {
    for (const key of ['price', 'sellingPrice', 'basePrice', 'regularPrice']) {
        const price = posPaymentMoney(data?.[key]);
        if (price > 0) return price;
    }
    return 0;
}

async function posPaymentTrustedLinePrice(transaction, item, strictMenuPrice = false) {
    const id = posPaymentItemId(item);
    if (id && !id.includes('/') && id.length <= 180) {
        const snap = await transaction.get(db.collection('menu_items').doc(id));
        if (snap.exists) {
            const trusted = posPaymentDocPrice(snap.data() || {});
            if (trusted > 0) return trusted;
        }
    }
    if (strictMenuPrice) {
        throw new HttpsError(
            'failed-precondition',
            'A menu item on this order is no longer available. Refresh POS and add the item again.',
        );
    }
    return posPaymentMoney(item?.price);
}

async function posPaymentTrustedOrderTotal(transaction, data) {
    const rawItems = Array.isArray(data?.items)
        ? data.items
        : Array.isArray(data?.orderItems)
            ? data.orderItems
            : [];
    const source = firstNonEmpty(data?.source, data?.orderSource).toLowerCase();
    const strictMenuPrice = data?.posOrder === true || source === 'pos';
    if (!rawItems.length) {
        if (strictMenuPrice) {
            throw new HttpsError('failed-precondition', 'POS order has no billable items.');
        }
        return posPaymentMoney(data?.totalAmount || data?.grandTotal || data?.netTotal || data?.total || data?.amount);
    }
    let subtotal = 0;
    for (const item of rawItems) {
        if (!item || typeof item !== 'object') continue;
        const qty = Math.max(posPaymentMoney(item.quantity || 1), 0);
        const price = await posPaymentTrustedLinePrice(transaction, item, strictMenuPrice);
        const addonTotal = Array.isArray(item.addons)
            ? item.addons.reduce((sum, addon) => sum + posPaymentMoney(addon?.price), 0) * qty
            : 0;
        const itemDiscountPercent = Math.max(0, Math.min(100, posPaymentMoney(item.discountPercent)));
        subtotal += (price * qty) - ((price * qty) * itemDiscountPercent / 100) + addonTotal;
    }
    subtotal = posPaymentMoney(subtotal);
    const orderDiscountPercent = Math.max(0, Math.min(100, posPaymentMoney(data?.discountPercent)));
    const discount = orderDiscountPercent > 0
        ? posPaymentMoney(subtotal * orderDiscountPercent / 100)
        : posPaymentMoney(data?.discount);
    return posPaymentMoney(Math.max(0, subtotal - discount));
}

function posPaymentSourceParts(payment) {
    const source = payment && typeof payment === 'object' ? payment : {};
    const parts = Array.isArray(source.payments) && source.payments.length ? source.payments : [source];
    return parts.map((part) => {
        const method = firstNonEmpty(part?.method, source.method, 'cash').toLowerCase();
        const amount = posPaymentMoney(part?.amount);
        const change = posPaymentMoney(part?.change);
        const appliedAmount = posPaymentMoney(part?.appliedAmount || Math.max(0, amount - change));
        return {
            method,
            label: firstNonEmpty(part?.label, source.label),
            amount,
            change,
            appliedAmount,
        };
    }).filter((part) => part.appliedAmount > 0 || part.amount > 0);
}

function posPaymentAllocate(payment, dueAmounts) {
    const dues = dueAmounts.map((amount) => posPaymentMoney(amount));
    const totalDue = posPaymentMoney(dues.reduce((sum, amount) => sum + amount, 0));
    const parts = posPaymentSourceParts(payment);
    const clientApplied = posPaymentMoney(parts.reduce((sum, part) => sum + part.appliedAmount, 0));
    if (Math.abs(clientApplied - totalDue) > 0.02) {
        throw new HttpsError('failed-precondition', 'Collected amount does not match the server-calculated bill total.');
    }
    if (dues.length === 1) {
        const source = payment && typeof payment === 'object' ? payment : {};
        return [[{
            method: firstNonEmpty(source.method, parts[0]?.method, 'cash').toLowerCase(),
            label: firstNonEmpty(source.label),
            amount: posPaymentMoney(source.amount || parts.reduce((sum, part) => sum + part.amount, 0)),
            change: posPaymentMoney(source.change),
            appliedAmount: totalDue,
        }]];
    }
    const allocations = dues.map(() => []);
    const remaining = [...dues];
    let orderIndex = 0;
    for (const part of parts) {
        let available = part.appliedAmount;
        while (available > 0.001 && orderIndex < remaining.length) {
            if (remaining[orderIndex] <= 0.001) {
                orderIndex += 1;
                continue;
            }
            const slice = posPaymentMoney(Math.min(available, remaining[orderIndex]));
            allocations[orderIndex].push({
                method: part.method,
                label: part.label,
                amount: slice,
                change: 0,
                appliedAmount: slice,
            });
            remaining[orderIndex] = posPaymentMoney(remaining[orderIndex] - slice);
            available = posPaymentMoney(available - slice);
        }
    }
    return allocations;
}

function posPaymentWriteFields(paymentParts, sourcePayment = {}, recordedAt = Timestamp.now()) {
    const methods = [...new Set(paymentParts.map((part) => part.method).filter(Boolean))];
    const appliedAmount = posPaymentMoney(paymentParts.reduce((sum, part) => sum + posPaymentMoney(part.appliedAmount), 0));
    const amount = posPaymentMoney(paymentParts.reduce((sum, part) => sum + posPaymentMoney(part.amount), 0));
    const change = posPaymentMoney(paymentParts.reduce((sum, part) => sum + posPaymentMoney(part.change), 0));
    const isSplit = (sourcePayment?.method || '').toString().toLowerCase() === 'split' || methods.length > 1 || paymentParts.length > 1;
    return {
        paymentMethod: isSplit ? 'split' : (methods[0] || 'cash'),
        paymentMethods: methods.length ? methods : ['cash'],
        paymentAmount: amount,
        paymentAppliedAmount: appliedAmount,
        paymentChange: change,
        payments: paymentParts.map((part) => ({
            method: part.method || 'cash',
            ...(part.label ? { label: part.label } : {}),
            amount: posPaymentMoney(part.amount),
            change: posPaymentMoney(part.change),
            appliedAmount: posPaymentMoney(part.appliedAmount),
            timestamp: recordedAt,
        })),
    };
}

function posSubmitCanUsePos(staffData) {
    if (!staffData || staffData.isActive === false) return false;
    const role = normalizeStaffRole(staffData.role);
    if (['dev_admin', 'super_admin', 'superadmin', 'admin', 'branch_admin', 'branchadmin', 'branch_manager', 'branchmanager', 'manager'].includes(role)) {
        return true;
    }
    return hasTruthyPermission(staffData, [
        'pos',
        'canManagePOS',
        'canUsePOS',
        'canCreateOrders',
        'canManageOrders',
    ]);
}

function posSubmitOrderType(raw) {
    const value = firstNonEmpty(raw, 'takeaway').toLowerCase().replace(/[\s-]+/g, '_');
    if (value === 'dinein' || value === 'dine_in') return 'dine_in';
    return 'takeaway';
}

function posSubmitCleanText(value, fallback = '', max = 500) {
    const clean = firstNonEmpty(value, fallback);
    return clean.length > max ? clean.substring(0, max) : clean;
}

function posSubmitQuantity(value) {
    const quantity = Math.floor(safeStockNumber(value));
    if (!Number.isFinite(quantity) || quantity <= 0 || quantity > 999) {
        throw new HttpsError('invalid-argument', 'Each POS item needs a valid quantity.');
    }
    return quantity;
}

function posSubmitLineId(item, menuItemId) {
    const existing = firstNonEmpty(item?.lineId, item?.itemLineId, item?.orderLineId, item?.cartLineId);
    if (existing) return existing.substring(0, 120);
    const safeId = menuItemId.replace(/[^A-Za-z0-9_-]+/g, '_').substring(0, 60) || 'item';
    return `pos_${safeId}_${Date.now()}_${Math.floor(Math.random() * 100000)}`;
}

function posSubmitAddonCatalog(menuData) {
    const buckets = [
        menuData?.addons,
        menuData?.addOns,
        menuData?.modifiers,
        menuData?.modifierGroups,
        menuData?.options,
    ].filter(Array.isArray);
    const rows = [];
    const visit = (entry) => {
        if (!entry || typeof entry !== 'object') return;
        if (Array.isArray(entry.items)) entry.items.forEach(visit);
        if (Array.isArray(entry.options)) entry.options.forEach(visit);
        if (Array.isArray(entry.addons)) entry.addons.forEach(visit);
        const name = firstNonEmpty(entry.name, entry.label, entry.title);
        if (name) rows.push({ name: name.toLowerCase(), price: posPaymentMoney(entry.price) });
    };
    buckets.flat().forEach(visit);
    return rows;
}

function posSubmitTrustedAddons(rawAddons, menuData) {
    const source = Array.isArray(rawAddons) ? rawAddons : [];
    const catalog = posSubmitAddonCatalog(menuData);
    return source
        .filter((addon) => addon && typeof addon === 'object')
        .slice(0, 30)
        .map((addon) => {
            const name = posSubmitCleanText(addon.name || addon.label || addon.title, 'Addon', 120);
            const trusted = catalog.find((row) => row.name === name.toLowerCase());
            const price = trusted ? trusted.price : posPaymentMoney(addon.price);
            return { name, price: Math.max(0, price) };
        })
        .filter((addon) => addon.name && addon.price >= 0);
}

async function posSubmitTrustedItems(transaction, rawItems, branchId) {
    if (!Array.isArray(rawItems) || rawItems.length === 0) {
        throw new HttpsError('invalid-argument', 'Add at least one item before submitting.');
    }
    if (rawItems.length > 100) {
        throw new HttpsError('invalid-argument', 'This order has too many line items. Split it into smaller orders.');
    }

    const trustedItems = [];
    for (const item of rawItems) {
        if (!item || typeof item !== 'object') {
            throw new HttpsError('invalid-argument', 'POS item data is invalid. Refresh POS and try again.');
        }
        const menuItemId = posPaymentItemId(item);
        if (!menuItemId || menuItemId.includes('/') || menuItemId.length > 180) {
            throw new HttpsError('failed-precondition', 'A menu item on this order is no longer available. Refresh POS and add it again.');
        }
        const menuSnap = await transaction.get(db.collection('menu_items').doc(menuItemId));
        if (!menuSnap.exists) {
            throw new HttpsError('failed-precondition', 'A menu item on this order is no longer available. Refresh POS and add it again.');
        }
        const menuData = menuSnap.data() || {};
        const availability = persistedAvailabilityStatus(menuData, branchId);
        const menuName = posSubmitCleanText(menuData.name || menuData.itemName || item.name, 'Menu item', 160);
        if (menuData.isActive === false || menuData.isAvailable === false || menuData.isDeleted === true || availability.isSellable === false) {
            throw new HttpsError('failed-precondition', `${menuName} is not available right now. Refresh POS and choose another item.`);
        }
        const assignedBranches = normalizeIdList(menuData.branchIds);
        if (assignedBranches.length && !assignedBranches.includes(branchId) && menuData.isGlobal !== true) {
            throw new HttpsError('failed-precondition', `${menuName} is not available for this branch.`);
        }
        const price = posPaymentDocPrice(menuData);
        if (price <= 0) {
            throw new HttpsError('failed-precondition', `${menuName} has no valid selling price. Update the menu item before selling it.`);
        }
        const quantity = posSubmitQuantity(item.quantity || 1);
        const discountPercent = Math.max(0, Math.min(100, posPaymentMoney(item.discountPercent)));
        const addons = posSubmitTrustedAddons(item.addons, menuData);
        const addonTotal = addons.reduce((sum, addon) => sum + posPaymentMoney(addon.price), 0);
        const lineBeforeDiscount = price * quantity;
        const lineDiscount = lineBeforeDiscount * discountPercent / 100;
        const total = posPaymentMoney(Math.max(0, lineBeforeDiscount - lineDiscount + (addonTotal * quantity)));
        trustedItems.push({
            productId: menuItemId,
            menuItemId,
            itemId: menuItemId,
            lineId: posSubmitLineId(item, menuItemId),
            name: menuName,
            ...(firstNonEmpty(menuData.name_ar, menuData.nameAr, item.name_ar) ? { name_ar: firstNonEmpty(menuData.name_ar, menuData.nameAr, item.name_ar) } : {}),
            price,
            quantity,
            total,
            ...(posSubmitCleanText(item.notes, '', 500) ? { notes: posSubmitCleanText(item.notes, '', 500) } : {}),
            ...(discountPercent > 0 ? { discountPercent } : {}),
            ...(firstNonEmpty(menuData.imageUrl, menuData.image, item.imageUrl) ? { imageUrl: firstNonEmpty(menuData.imageUrl, menuData.image, item.imageUrl) } : {}),
            ...(addons.length ? { addons } : {}),
            ...(item.isAddOn === true ? { isAddOn: true } : {}),
        });
    }
    return trustedItems;
}

function posSubmitTotals(items, orderDiscountPercent = 0) {
    const subtotal = posPaymentMoney(items.reduce((sum, item) => sum + posPaymentMoney(item.total), 0));
    const discountPercent = Math.max(0, Math.min(100, posPaymentMoney(orderDiscountPercent)));
    const discount = posPaymentMoney(subtotal * discountPercent / 100);
    const totalAmount = posPaymentMoney(Math.max(0, subtotal - discount));
    const itemCount = items.reduce((sum, item) => sum + posSubmitQuantity(item.quantity), 0);
    return { subtotal, discount, totalAmount, itemCount, discountPercent };
}

function posSubmitIsAppendableOrder(data) {
    if (!data || posPaymentIsCaptured(data)) return false;
    const stage = posPaymentStageFromOrder(data);
    return stage !== 'completed' && stage !== 'cancelled';
}

function posSubmitExistingItems(data) {
    return posKdsRawItems(data).map((item) => ({ ...item, isNew: false, isSent: item.isSent === true }));
}

function posSubmitKitchenDecisionForStage(stage) {
    return stage === 'pending' ? 'pending' : 'accepted';
}

async function posSubmitAssertEnabled(orderType) {
    if (await isAppFeatureExplicitlyDisabled('pos')) {
        throw new HttpsError('permission-denied', 'POS is not enabled for this tier.');
    }
    if (orderType === 'dine_in' && await isAppFeatureExplicitlyDisabled('pos', 'floor_management')) {
        throw new HttpsError('permission-denied', 'Dine-in floor management is not enabled for this tier.');
    }
}

exports.posSubmitOrder = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    try {
        if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
        const staff = await loadCallableStaffData(request.auth);
        if (!staff || !posSubmitCanUsePos(staff.data || {})) {
            throw new HttpsError('permission-denied', 'POS order permission is required.');
        }

        const branchId = firstNonEmpty(request.data?.branchId, normalizeIdList(request.data?.branchIds)[0]).trim();
        const orderType = posSubmitOrderType(request.data?.orderType);
        const tableId = posSubmitCleanText(request.data?.tableId, '', 120);
        const tableName = posSubmitCleanText(request.data?.tableName || request.data?.tableNumber, '', 120);
        const operationId = posSubmitCleanText(request.data?.operationId, '', 160);
        const registerSessionId = posSubmitCleanText(request.data?.registerSessionId, '', 180);
        const initialStatus = posPaymentNormalizeStage(request.data?.initialStatus) === 'preparing' ? 'preparing' : 'pending';
        const rawItems = Array.isArray(request.data?.items) ? request.data.items : [];
        const existingOrderIds = normalizeIdList(request.data?.existingOrderIds);
        if (!branchId) throw new HttpsError('invalid-argument', 'Select one branch before submitting POS orders.');
        if (orderType === 'dine_in' && !tableId) throw new HttpsError('invalid-argument', 'Select a table before submitting a dine-in order.');
        posPaymentAssertStaffCanAccess(staff, [branchId]);
        await posSubmitAssertEnabled(orderType);
        const cashRegisterRequired = !(await isAppFeatureExplicitlyDisabled('pos', 'cash_register'));

        const actor = posKdsActor(staff, request.auth);
        const result = await db.runTransaction(async (transaction) => {
            if (cashRegisterRequired) {
                if (!registerSessionId) {
                    throw new HttpsError('failed-precondition', 'Open the POS register before submitting orders.');
                }
                const registerSnap = await transaction.get(db.collection('pos_registers').doc(registerSessionId));
                if (!registerSnap.exists) {
                    throw new HttpsError('failed-precondition', 'The POS register session could not be found. Reopen the register and try again.');
                }
                const registerData = registerSnap.data() || {};
                const registerBranchIds = normalizeIdList(registerData.branchIds);
                if (!registerBranchIds.includes(branchId) || registerData.closedAt) {
                    throw new HttpsError('failed-precondition', 'The POS register is not open for this branch. Reopen the register and try again.');
                }
            }

            if (operationId) {
                const existingOpSnap = await transaction.get(
                    db.collection('Orders').where('orderOperationId', '==', operationId).limit(1),
                );
                if (!existingOpSnap.empty) {
                    const doc = existingOpSnap.docs[0];
                    return {
                        orderId: doc.id,
                        orderIds: [doc.id],
                        keepOpenOrderIds: posKdsIsActiveTableOccupying(doc.data() || {}) ? [doc.id] : [],
                        alreadyHandled: true,
                        created: false,
                        appended: false,
                        message: 'Order was already submitted.',
                    };
                }
            }

            const trustedItems = await posSubmitTrustedItems(transaction, rawItems, branchId);
            const branchRef = db.collection('Branch').doc(branchId);
            const branchSnap = orderType === 'dine_in' ? await transaction.get(branchRef) : null;
            if (orderType === 'dine_in' && !branchSnap?.exists) {
                throw new HttpsError('not-found', 'Branch table data could not be loaded. Refresh POS and try again.');
            }
            const branchData = branchSnap?.data() || {};
            const tableRootKey = posPaymentTableRootKey(branchData);
            const tables = branchData[tableRootKey] && typeof branchData[tableRootKey] === 'object' ? branchData[tableRootKey] : {};
            const tableData = tableId && tables[tableId] && typeof tables[tableId] === 'object' ? tables[tableId] : {};
            const currentOrderId = firstNonEmpty(tableData.currentOrderId);

            const candidates = new Map();
            const collectOrder = async (orderId) => {
                const clean = firstNonEmpty(orderId).trim();
                if (!clean || candidates.has(clean)) return;
                const snap = await transaction.get(db.collection('Orders').doc(clean));
                if (snap.exists) candidates.set(snap.id, snap);
            };
            for (const id of existingOrderIds) await collectOrder(id);
            if (orderType === 'dine_in') await collectOrder(currentOrderId);
            if (orderType === 'dine_in') {
                const tableOrderSnap = await transaction.get(
                    db.collection('Orders')
                        .where('branchIds', 'array-contains', branchId)
                        .where('tableId', '==', tableId)
                        .limit(50),
                );
                tableOrderSnap.docs.forEach((doc) => candidates.set(doc.id, doc));
            }

            let appendSnap = null;
            for (const snap of candidates.values()) {
                const data = snap.data() || {};
                const orderBranches = posPaymentOrderBranchIds(data);
                if (!orderBranches.includes(branchId)) continue;
                if (orderType === 'dine_in' && !posKdsMatchesTable(data, tableId, tableName)) continue;
                if (posSubmitIsAppendableOrder(data)) {
                    appendSnap = snap;
                    break;
                }
            }

            const now = FieldValue.serverTimestamp();
            const qatarNow = Timestamp.now();
            const orderDiscountPercent = posPaymentMoney(request.data?.discountPercent);
            const customerName = posSubmitCleanText(request.data?.customerName, 'Walk-in Customer', 100);
            const customerPhone = posSubmitCleanText(request.data?.customerPhone, '', 40);
            const notes = posSubmitCleanText(request.data?.notes, '', 500);
            const guestCount = Math.max(0, Math.floor(safeStockNumber(request.data?.guestCount || request.data?.numberOfGuests)));

            if (appendSnap) {
                const data = appendSnap.data() || {};
                const priorOperationIds = normalizeIdList(data.posOperationIds);
                if (operationId && (priorOperationIds.includes(operationId) || firstNonEmpty(data.lastOrderOperationId) === operationId)) {
                    return {
                        orderId: appendSnap.id,
                        orderIds: [appendSnap.id],
                        keepOpenOrderIds: orderType === 'dine_in' ? [appendSnap.id] : [],
                        alreadyHandled: true,
                        created: false,
                        appended: true,
                        totalAmount: posPaymentMoney(data.totalAmount),
                        message: 'Items were already added to this order.',
                    };
                }
                const previousItems = posSubmitExistingItems(data);
                const addOnRound = Math.max(0, Math.floor(safeStockNumber(data.addOnRound))) + 1;
                const previousItemCount = previousItems.length;
                const addOnItems = trustedItems.map((item) => ({ ...item, isAddOn: true, addOnRound, isNew: true }));
                const mergedItems = [...previousItems, ...addOnItems];
                const totals = posSubmitTotals(mergedItems, data.discountPercent ?? orderDiscountPercent);
                const update = {
                    items: mergedItems,
                    subtotal: totals.subtotal,
                    totalAmount: totals.totalAmount,
                    discount: totals.discount,
                    itemCount: totals.itemCount,
                    addOnRound,
                    previousItemCount,
                    hasActiveAddOns: true,
                    hasAddons: true,
                    kotPrinted: false,
                    status: 'preparing',
                    orderStatus: 'preparing',
                    isKdsDismissed: false,
                    ...(registerSessionId ? { registerSessionId } : {}),
                    lastUpdated: now,
                    'timestamps.preparing': now,
                    _cloudFunctionUpdate: true,
                    ...(operationId ? { lastOrderOperationId: operationId, posOperationIds: FieldValue.arrayUnion(operationId) } : {}),
                };
                if (notes) update.notes = [firstNonEmpty(data.notes), notes].filter(Boolean).join(' | ').substring(0, 500);
                transaction.update(appendSnap.ref, update);
                if (orderType === 'dine_in' && branchSnap?.exists) {
                    transaction.update(branchRef, {
                        [`${tableRootKey}.${tableId}.status`]: 'occupied',
                        [`${tableRootKey}.${tableId}.currentOrderId`]: appendSnap.id,
                        ...(!tableData.occupiedAt ? { [`${tableRootKey}.${tableId}.occupiedAt`]: now } : {}),
                    });
                }
                return {
                    orderId: appendSnap.id,
                    orderIds: [appendSnap.id],
                    keepOpenOrderIds: orderType === 'dine_in' ? [appendSnap.id] : [],
                    alreadyHandled: false,
                    created: false,
                    appended: true,
                    totalAmount: totals.totalAmount,
                    message: 'Items added to order.',
                };
            }

            const counterRef = db.collection('orderCounters').doc(branchId);
            const counterSnap = await transaction.get(counterRef);
            const orderNumber = Math.max(0, Math.floor(safeStockNumber(counterSnap.data()?.counter))) + 1;
            const orderRef = db.collection('Orders').doc();
            const totals = posSubmitTotals(trustedItems, orderDiscountPercent);
            const pendingAt = now;
            const orderData = {
                branchIds: [branchId],
                source: 'pos',
                orderOperationId: operationId || `pos_${branchId}_${Date.now()}_${orderRef.id}`,
                ...(operationId ? { posOperationIds: [operationId] } : {}),
                Order_type: orderType,
                orderType,
                status: initialStatus,
                orderStatus: initialStatus,
                paymentStatus: 'unpaid',
                items: trustedItems,
                customerName,
                ...(customerPhone ? { customerPhone } : {}),
                ...(orderType === 'dine_in' ? { tableId, tableName, tableNumber: tableName || tableId } : {}),
                ...(guestCount > 0 ? { guestCount, numberOfGuests: guestCount } : {}),
                subtotal: totals.subtotal,
                discount: totals.discount,
                discountPercent: totals.discountPercent,
                totalAmount: totals.totalAmount,
                itemCount: totals.itemCount,
                ...(notes ? { notes, specialInstructions: notes } : {}),
                timestamp: now,
                createdAt: now,
                createdBy: actor,
                createdByUid: request.auth.uid,
                kotPrinted: true,
                posOrder: true,
                orderNumber,
                [`timestamps.${initialStatus}`]: pendingAt,
                ...(initialStatus === 'pending' ? { pendingAt } : { preparingAt: pendingAt, acceptedAt: pendingAt }),
                autoAcceptDeadline: Timestamp.fromMillis(qatarNow.toMillis() + (KITCHEN_RESPONSE_TIMEOUT_SECONDS * 1000)),
                isAutoAccepted: false,
                kitchenDecisionStatus: posSubmitKitchenDecisionForStage(initialStatus),
                showPopupAlert: false,
                inventoryDeducted: false,
                inventoryRestored: false,
                ...(registerSessionId ? { registerSessionId } : {}),
                _cloudFunctionUpdate: true,
            };
            transaction.set(orderRef, orderData);
            transaction.set(counterRef, { counter: orderNumber }, { merge: true });
            if (orderType === 'dine_in' && branchSnap?.exists) {
                transaction.update(branchRef, {
                    [`${tableRootKey}.${tableId}.status`]: 'occupied',
                    [`${tableRootKey}.${tableId}.currentOrderId`]: orderRef.id,
                    ...(!tableData.occupiedAt ? { [`${tableRootKey}.${tableId}.occupiedAt`]: now } : {}),
                });
            }
            return {
                orderId: orderRef.id,
                orderIds: [orderRef.id],
                keepOpenOrderIds: orderType === 'dine_in' ? [orderRef.id] : [],
                alreadyHandled: false,
                created: true,
                appended: false,
                orderNumber,
                totalAmount: totals.totalAmount,
                message: 'Order submitted.',
            };
        });
        logger.log('posSubmitOrder completed', {
            orderId: result.orderId,
            branchId,
            orderType,
            created: result.created === true,
            appended: result.appended === true,
            alreadyHandled: result.alreadyHandled === true,
        });
        return result;
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('posSubmitOrder failed', {
            message: error?.message || String(error),
            stack: error?.stack,
            branchId: request.data?.branchId,
            orderType: request.data?.orderType,
        });
        throw new HttpsError('internal', 'Order could not be submitted. Refresh POS and try again.');
    }
});

async function myFatoorahRequest(path, payload) {
    const apiKey = process.env.MYFATOORAH_API_KEY || MYFATOORAH_API_KEY_SECRET.value();
    const baseUrl = (
        process.env.MYFATOORAH_BASE_URL ||
        MYFATOORAH_BASE_URL_SECRET.value() ||
        "https://api.myfatoorah.com"
    ).replace(/\/+$/, "");
    if (!apiKey || !baseUrl) {
        throw new HttpsError('failed-precondition', 'MyFatoorah is not configured.');
    }
    const response = await fetch(`${baseUrl}${path}`, {
        method: 'POST',
        headers: {
            'Content-Type': 'application/json',
            Authorization: `Bearer ${apiKey}`,
        },
        body: JSON.stringify(payload),
    });
    const body = await response.json().catch(() => ({}));
    if (!response.ok || body.IsSuccess === false) {
        throw new HttpsError('failed-precondition', body.Message || `MyFatoorah request failed (${response.status}).`);
    }
    return body.Data || body;
}

async function posPaymentVerifyProviderIfNeeded(payment, provider) {
    const method = (payment?.method || '').toString().toLowerCase();
    const providerPaymentId = firstNonEmpty(provider?.paymentId, provider?.invoiceId, payment?.providerPaymentId, payment?.invoiceId);
    const providerRequired = method === 'online' || method === 'myfatoorah' || provider?.provider === 'myfatoorah';
    if (providerRequired && !providerPaymentId) {
        throw new HttpsError('invalid-argument', 'Provider payment id is required for online payment finalization.');
    }
    const shouldVerify = providerRequired && providerPaymentId;
    if (!shouldVerify) return null;
    const keyType = firstNonEmpty(provider?.keyType, provider?.paymentId ? 'PaymentId' : 'InvoiceId');
    const status = await myFatoorahRequest('/v2/GetPaymentStatus', {
        Key: providerPaymentId,
        KeyType: keyType,
    });
    const invoiceStatus = (status.InvoiceStatus || '').toString().toLowerCase();
    if (invoiceStatus !== 'paid') {
        throw new HttpsError('failed-precondition', 'Payment provider has not confirmed this invoice as paid.');
    }
    return status;
}

exports.myFatoorahInitiatePayment = onCall({ region: GCP_LOCATION, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
    if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
    const staff = await loadCallableStaffData(request.auth);
    if (!staff || staff.data?.isActive === false) {
        throw new HttpsError('permission-denied', 'Active staff profile is required.');
    }
    const invoiceAmount = posPaymentMoney(request.data?.invoiceAmount);
    if (invoiceAmount <= 0) {
        throw new HttpsError('invalid-argument', 'A valid invoice amount is required.');
    }
    const data = await myFatoorahRequest('/v2/InitiatePayment', {
        InvoiceAmount: invoiceAmount,
        CurrencyIso: firstNonEmpty(request.data?.currencyIso, 'KWD'),
    });
    return { paymentMethods: data.PaymentMethods || [] };
});

exports.myFatoorahExecutePayment = onCall({ region: GCP_LOCATION, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
    if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
    const staff = await loadCallableStaffData(request.auth);
    if (!staff || staff.data?.isActive === false) {
        throw new HttpsError('permission-denied', 'Active staff profile is required.');
    }
    const orderIds = normalizeIdList(request.data?.orderIds || request.data?.customerReference);
    if (!orderIds.length) {
        throw new HttpsError('invalid-argument', 'Order id is required before executing payment.');
    }
    const paymentMethodId = Number(request.data?.paymentMethodId);
    if (!Number.isInteger(paymentMethodId) || paymentMethodId <= 0) {
        throw new HttpsError('invalid-argument', 'Valid payment method is required.');
    }
    const result = await db.runTransaction(async (transaction) => {
        const snaps = [];
        const allBranchIds = new Set();
        let serverTotal = 0;
        for (const orderId of orderIds) {
            const snap = await transaction.get(db.collection('Orders').doc(orderId));
            if (!snap.exists) throw new HttpsError('not-found', `Order ${orderId} was not found.`);
            const data = snap.data() || {};
            posPaymentOrderBranchIds(data).forEach((id) => allBranchIds.add(id));
            if (!posPaymentIsCaptured(data)) {
                const trustedTotal = await posPaymentTrustedOrderTotal(transaction, data);
                serverTotal += Math.max(0, trustedTotal - posPaymentPaidAmount(data));
            }
            snaps.push(snap);
        }
        posPaymentAssertStaffCanAccess(staff, [...allBranchIds]);
        return { serverTotal: posPaymentMoney(serverTotal), primaryOrderId: snaps[0]?.id };
    });
    if (result.serverTotal <= 0) {
        throw new HttpsError('failed-precondition', 'Nothing left to pay for this bill.');
    }
    const data = await myFatoorahRequest('/v2/ExecutePayment', {
        PaymentMethodId: paymentMethodId,
        InvoiceValue: result.serverTotal,
        DisplayCurrencyIso: firstNonEmpty(request.data?.displayCurrencyIso, 'KWD'),
        CustomerName: firstNonEmpty(request.data?.customerName, 'Customer'),
        CustomerEmail: firstNonEmpty(request.data?.customerEmail),
        CustomerMobile: firstNonEmpty(request.data?.customerMobile),
        CustomerReference: result.primaryOrderId,
        CallBackUrl: firstNonEmpty(request.data?.callbackUrl),
        ErrorUrl: firstNonEmpty(request.data?.errorUrl),
        Language: firstNonEmpty(request.data?.language, 'EN'),
    });
    return {
        paymentUrl: data.PaymentURL || data.paymentUrl || null,
        invoiceId: data.InvoiceId || data.InvoiceID || null,
        serverAmount: result.serverTotal,
    };
});

exports.myFatoorahGetPaymentStatus = onCall({ region: GCP_LOCATION, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
    if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
    const staff = await loadCallableStaffData(request.auth);
    if (!staff || staff.data?.isActive === false) {
        throw new HttpsError('permission-denied', 'Active staff profile is required.');
    }
    const paymentId = firstNonEmpty(request.data?.paymentId);
    if (!paymentId) throw new HttpsError('invalid-argument', 'Payment id is required.');
    const keyType = firstNonEmpty(request.data?.keyType, 'PaymentId');
    const data = await myFatoorahRequest('/v2/GetPaymentStatus', {
        Key: paymentId,
        KeyType: keyType,
    });
    return {
        invoiceStatus: data.InvoiceStatus || '',
        invoiceValue: data.InvoiceValue || null,
        invoiceId: data.InvoiceId || data.InvoiceID || null,
        raw: data,
    };
});

exports.posFinalizePayment = onCall({
    region: GCP_LOCATION,
    timeoutSeconds: 60,
    secrets: MYFATOORAH_SECRET_OPTIONS,
}, async (request) => {
    try {
        if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
        const staff = await loadCallableStaffData(request.auth);
        if (!staff || staff.data?.isActive === false) {
            throw new HttpsError('permission-denied', 'Active staff profile is required.');
        }
        const orderIds = normalizeIdList(request.data?.orderIds);
        if (!orderIds.length || orderIds.length > 20) {
            throw new HttpsError('invalid-argument', 'One to twenty order ids are required.');
        }
        const payment = request.data?.payment && typeof request.data.payment === 'object' ? request.data.payment : {};
        const keepOpenOrderIds = new Set(normalizeIdList(request.data?.keepOpenOrderIds));
        const providerStatus = await posPaymentVerifyProviderIfNeeded(payment, request.data?.provider || {});
        const paymentRecordedAt = Timestamp.now();
        const result = await db.runTransaction(async (transaction) => {
            const rows = [];
            const allBranchIds = new Set();
            const dueAmounts = [];
            for (const orderId of orderIds) {
                const ref = db.collection('Orders').doc(orderId);
                const snap = await transaction.get(ref);
                if (!snap.exists) throw new HttpsError('not-found', `Order ${orderId} was not found.`);
                const data = snap.data() || {};
                const branchIds = posPaymentOrderBranchIds(data);
                branchIds.forEach((id) => allBranchIds.add(id));
                if (posPaymentIsCaptured(data)) {
                    rows.push({ ref, id: orderId, data, branchIds, alreadyPaid: true, due: 0 });
                    continue;
                }
                const stage = posPaymentStageFromOrder(data);
                if (stage === 'cancelled') {
                    throw new HttpsError('failed-precondition', `Order ${orderId} is already closed.`);
                }
                const trustedTotal = await posPaymentTrustedOrderTotal(transaction, data);
                const due = posPaymentMoney(Math.max(0, trustedTotal - posPaymentPaidAmount(data)));
                if (due <= 0) throw new HttpsError('failed-precondition', `Order ${orderId} has no outstanding balance.`);
                rows.push({ ref, id: orderId, data, branchIds, alreadyPaid: false, due });
                dueAmounts.push(due);
            }
            posPaymentAssertStaffCanAccess(staff, [...allBranchIds]);
            const tableRepairs = [];
            for (const row of rows) {
                const willFinalize = !row.alreadyPaid &&
                    !keepOpenOrderIds.has(row.id) &&
                    posPaymentShouldFinalize(row.data);
                if (!posPaymentWillOccupyTableAfterPayment(row.data, willFinalize)) continue;
                const branchId = row.branchIds[0] || '';
                const tableId = posPaymentTableId(row.data);
                if (!branchId || !tableId) continue;
                tableRepairs.push({ branchId, tableId, orderId: row.id });
            }
            const branchSnaps = new Map();
            for (const branchId of [...new Set(tableRepairs.map((repair) => repair.branchId))]) {
                branchSnaps.set(branchId, await transaction.get(db.collection('Branch').doc(branchId)));
            }
            const writeTableRepairs = () => {
                const repairedTableIds = [];
                for (const repair of tableRepairs) {
                    const branchSnap = branchSnaps.get(repair.branchId);
                    if (!branchSnap?.exists) continue;
                    const branchData = branchSnap.data() || {};
                    const tableRootKey = posPaymentTableRootKey(branchData);
                    const tables = branchData[tableRootKey] && typeof branchData[tableRootKey] === 'object'
                        ? branchData[tableRootKey]
                        : {};
                    const tableData = tables[repair.tableId] && typeof tables[repair.tableId] === 'object'
                        ? tables[repair.tableId]
                        : {};
                    const update = {
                        [`${tableRootKey}.${repair.tableId}.status`]: 'occupied',
                        [`${tableRootKey}.${repair.tableId}.currentOrderId`]: repair.orderId,
                    };
                    if (!tableData.occupiedAt) {
                        update[`${tableRootKey}.${repair.tableId}.occupiedAt`] = FieldValue.serverTimestamp();
                    }
                    transaction.update(branchSnap.ref, update);
                    repairedTableIds.push(repair.tableId);
                }
                return repairedTableIds;
            };
            if (!dueAmounts.length) {
                const repairedTableIds = writeTableRepairs();
                return {
                    finalizedOrderIds: [],
                    alreadyPaidOrderIds: rows.filter((row) => row.alreadyPaid).map((row) => row.id),
                    tableIds: [],
                    repairedTableIds,
                    alreadyHandled: true,
                };
            }
            const allocations = posPaymentAllocate(payment, dueAmounts);
            let allocationIndex = 0;
            const finalizedOrderIds = [];
            const tableIds = new Set();
            for (const row of rows) {
                if (row.alreadyPaid) continue;
                const parts = allocations[allocationIndex++] || [];
                const orderType = posPaymentOrderType(row.data);
                const shouldFinalize = !keepOpenOrderIds.has(row.id) && posPaymentShouldFinalize(row.data);
                const update = {
                    ...posPaymentWriteFields(parts, payment, paymentRecordedAt),
                    isPaid: true,
                    paidAt: FieldValue.serverTimestamp(),
                    lastUpdated: FieldValue.serverTimestamp(),
                    paymentStatus: 'paid',
                    'timestamps.paid': FieldValue.serverTimestamp(),
                    paymentFinalizedBy: staff.id,
                    paymentFinalizedByUid: request.auth.uid,
                    paymentFinalizedAt: FieldValue.serverTimestamp(),
                    _cloudFunctionUpdate: true,
                    ...(providerStatus ? {
                        paymentProvider: 'myfatoorah',
                        paymentProviderStatus: providerStatus.InvoiceStatus || 'Paid',
                        paymentProviderInvoiceId: providerStatus.InvoiceId || providerStatus.InvoiceID || null,
                    } : {}),
                };
                if (shouldFinalize) {
                    const terminalStatus = posPaymentTerminalStatus(orderType);
                    update.status = terminalStatus;
                    update.orderStatus = 'completed';
                    update.completedAt = FieldValue.serverTimestamp();
                    if (terminalStatus === 'collected') {
                        update.collectedAt = FieldValue.serverTimestamp();
                        update['timestamps.collected'] = FieldValue.serverTimestamp();
                    }
                    if (orderType === 'dine_in' && row.data.tableId) {
                        tableIds.add(row.data.tableId.toString());
                    }
                }
                transaction.update(row.ref, update);
                finalizedOrderIds.push(row.id);
            }
            const repairedTableIds = writeTableRepairs();
            return {
                finalizedOrderIds,
                alreadyPaidOrderIds: rows.filter((row) => row.alreadyPaid).map((row) => row.id),
                tableIds: [...tableIds],
                repairedTableIds,
                alreadyHandled: finalizedOrderIds.length === 0,
            };
        });
        return result;
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('posFinalizePayment failed', {
            message: error?.message || String(error),
            stack: error?.stack,
        });
        throw new HttpsError(
            'internal',
            'Payment could not be finalized. Please retry from the active table or order.',
        );
    }
});

function posKdsActor(staff, auth) {
    const data = staff?.data || {};
    return firstNonEmpty(data.name, data.displayName, data.email, staff?.id, auth?.token?.email, auth?.uid, 'staff');
}

function posKdsCanApproveCancellation(staff) {
    const role = normalizeStaffRole(staff?.data?.role);
    return ['dev_admin', 'super_admin', 'superadmin', 'branch_admin', 'branchadmin', 'branch_manager', 'branchmanager', 'manager', 'admin'].includes(role);
}

function posKdsRawItems(data) {
    const raw = Array.isArray(data?.items) ? data.items : Array.isArray(data?.orderItems) ? data.orderItems : [];
    return raw.filter((item) => item && typeof item === 'object');
}

function posKdsItemLineId(item) {
    return firstNonEmpty(item?.lineId, item?.itemLineId, item?.orderLineId, item?.cartLineId);
}

function posKdsStatusHistory(status, actor, reason, source = 'kds') {
    return {
        status,
        timestamp: Timestamp.now(),
        by: actor,
        source,
        ...(reason ? { reason } : {}),
    };
}

function posKdsTableName(data) {
    return firstNonEmpty(data?.tableName, data?.tableNumber, data?.table);
}

function posKdsMatchesTable(data, tableId, tableName) {
    const candidates = [
        data?.tableId,
        data?.tableName,
        data?.tableNumber,
        data?.table,
    ].map((value) => firstNonEmpty(value).trim()).filter(Boolean);
    const id = firstNonEmpty(tableId).trim();
    const name = firstNonEmpty(tableName).trim();
    return Boolean((id && candidates.includes(id)) || (name && candidates.includes(name)));
}

function posKdsIsActiveTableOccupying(data) {
    if (posPaymentOrderType(data) !== 'dine_in') return false;
    if (data?.forceCleared === true || data?.tableForceCleared === true) return false;
    const stage = posPaymentStageFromOrder(data);
    if (stage === 'cancelled' || stage === 'completed') return false;
    if (stage === 'served') return !posPaymentIsCaptured(data);
    return ['pending', 'preparing', 'prepared'].includes(stage);
}

function posKdsTerminalPayload(data, status, actor) {
    const update = {
        status,
        orderStatus: 'completed',
        completedAt: FieldValue.serverTimestamp(),
        lastUpdated: FieldValue.serverTimestamp(),
        [`timestamps.${status}`]: FieldValue.serverTimestamp(),
        statusHistory: FieldValue.arrayUnion(posKdsStatusHistory(status, actor)),
        _cloudFunctionUpdate: true,
    };
    if (status === 'collected') update.collectedAt = FieldValue.serverTimestamp();
    if (status === 'delivered') update.deliveredAt = FieldValue.serverTimestamp();
    return update;
}

async function posKdsReadTableCleanup(transaction, branchId, tableId, tableName, currentOrderId, currentOrderDataAfter) {
    const branchRef = db.collection('Branch').doc(branchId);
    const reads = {
        branchSnap: await transaction.get(branchRef),
        orderSnaps: [],
        sessionSnaps: [],
        requestSnaps: [],
    };
    const found = new Map();
    const orders = db.collection('Orders');
    const collectByField = async (field, value) => {
        const clean = firstNonEmpty(value).trim();
        if (!clean) return;
        const snap = await transaction.get(
            orders
                .where('branchIds', 'array-contains', branchId)
                .where(field, '==', clean)
                .limit(100),
        );
        snap.docs.forEach((doc) => found.set(doc.id, doc));
    };
    await collectByField('tableId', tableId);
    await collectByField('tableId', tableName);
    await collectByField('tableName', tableName);
    await collectByField('tableName', tableId);
    await collectByField('tableNumber', tableName);
    await collectByField('tableNumber', tableId);
    const cleanOrderId = firstNonEmpty(currentOrderId).trim();
    if (cleanOrderId) {
        const current = await transaction.get(orders.doc(cleanOrderId));
        if (current.exists) found.set(current.id, current);
    }
    reads.orderSnaps = [...found.values()];
    reads.sessionSnaps = (await transaction.get(
        db.collection('qr_sessions')
            .where('branchIds', 'array-contains', branchId)
            .where('tableId', '==', tableId)
            .where('status', 'in', ['open', 'ordering', 'waiting_payment'])
            .limit(100),
    )).docs;
    reads.requestSnaps = (await transaction.get(
        db.collection('qr_service_requests')
            .where('branchIds', 'array-contains', branchId)
            .where('tableId', '==', tableId)
            .where('status', 'in', ['pending', 'acknowledged'])
            .limit(100),
    )).docs;
    reads.branchRef = branchRef;
    reads.tableId = tableId;
    reads.tableName = tableName;
    reads.currentOrderId = cleanOrderId;
    reads.currentOrderDataAfter = currentOrderDataAfter || null;
    return reads;
}

function posKdsApplyDirtyIfTableEmpty(transaction, cleanup, actor, reason = 'order_completed') {
    if (!cleanup || !cleanup.branchSnap?.exists || !cleanup.tableId) return false;
    const hasActiveOrder = cleanup.orderSnaps.some((snap) => {
        const data = snap.id === cleanup.currentOrderId && cleanup.currentOrderDataAfter
            ? cleanup.currentOrderDataAfter
            : (snap.data() || {});
        if (!posKdsMatchesTable(data, cleanup.tableId, cleanup.tableName)) return false;
        return posKdsIsActiveTableOccupying(data);
    });
    if (hasActiveOrder) return false;
    const branchData = cleanup.branchSnap.data() || {};
    const tableRootKey = posPaymentTableRootKey(branchData);
    transaction.update(cleanup.branchRef, {
        [`${tableRootKey}.${cleanup.tableId}.status`]: 'dirty',
        [`${tableRootKey}.${cleanup.tableId}.dirtyAt`]: FieldValue.serverTimestamp(),
        [`${tableRootKey}.${cleanup.tableId}.currentOrderId`]: FieldValue.delete(),
        [`${tableRootKey}.${cleanup.tableId}.occupiedAt`]: FieldValue.delete(),
        [`${tableRootKey}.${cleanup.tableId}.qrSessionActive`]: false,
        [`${tableRootKey}.${cleanup.tableId}.qrSessionId`]: FieldValue.delete(),
        [`${tableRootKey}.${cleanup.tableId}.lastCleanupReason`]: reason,
        [`${tableRootKey}.${cleanup.tableId}.lastCleanupBy`]: actor,
    });
    cleanup.sessionSnaps.forEach((doc) => transaction.update(doc.ref, {
        status: 'closed',
        closedAt: FieldValue.serverTimestamp(),
        closedBy: actor,
    }));
    cleanup.requestSnaps.forEach((doc) => transaction.update(doc.ref, {
        status: 'resolved',
        resolvedAt: FieldValue.serverTimestamp(),
        resolvedBy: actor,
        resolution: reason,
    }));
    return true;
}

function posKdsBuildCancelledPayload(data, actor, reason, source = 'kds') {
    return {
        status: 'cancelled',
        orderStatus: 'cancelled',
        paymentStatus: posPaymentIsCaptured(data) ? 'paid' : 'unpaid',
        cancelledAt: FieldValue.serverTimestamp(),
        cancelledBy: actor,
        cancellationReason: reason,
        cancellationSource: source,
        cancellationRequestStatus: 'approved',
        cancellationApprovedAt: FieldValue.serverTimestamp(),
        cancellationApprovedBy: actor,
        'cancellationRequest.status': 'approved',
        'cancellationRequest.approvedAt': FieldValue.serverTimestamp(),
        'cancellationRequest.approvedBy': actor,
        lastUpdated: FieldValue.serverTimestamp(),
        'timestamps.cancelled': FieldValue.serverTimestamp(),
        statusHistory: FieldValue.arrayUnion(posKdsStatusHistory('cancelled', actor, reason, source)),
        _cloudFunctionUpdate: true,
    };
}

exports.posKdsTransitionOrder = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    try {
        if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
        const staff = await loadCallableStaffData(request.auth);
        if (!staff || staff.data?.isActive === false) {
            throw new HttpsError('permission-denied', 'Active staff profile is required.');
        }
        const orderId = firstNonEmpty(request.data?.orderId).trim();
        const action = firstNonEmpty(request.data?.action, request.data?.newStatus).trim();
        const reason = firstNonEmpty(request.data?.reason).trim();
        const isAutoAccepted = request.data?.isAutoAccepted === true;
        if (!orderId || !action) throw new HttpsError('invalid-argument', 'Order id and action are required.');
        const actor = posKdsActor(staff, request.auth);
        return await db.runTransaction(async (transaction) => {
            const orderRef = db.collection('Orders').doc(orderId);
            const snap = await transaction.get(orderRef);
            if (!snap.exists) throw new HttpsError('not-found', 'Order was not found.');
            const data = snap.data() || {};
            const branchIds = posPaymentOrderBranchIds(data);
            posPaymentAssertStaffCanAccess(staff, branchIds);
            const orderType = posPaymentOrderType(data);
            const currentStage = posPaymentStageFromOrder(data);
            const currentStatus = firstNonEmpty(data.status, currentStage).toLowerCase();
            const captured = posPaymentIsCaptured(data);
            const rawItems = posKdsRawItems(data);
            const allItemIndexes = rawItems.map((_, index) => index);
            const branchId = branchIds[0] || '';
            const tableId = posPaymentTableId(data);
            const tableName = posKdsTableName(data);
            let update = {};
            let cleanup = null;
            let alreadyHandled = false;
            let message = `Order -> ${action.toUpperCase()}`;

            if (action === 'dismiss_cancelled') {
                if (data.isKdsDismissed === true) {
                    return { orderId, status: currentStatus, orderStatus: currentStage, alreadyHandled: true, message: 'Cancelled ticket already dismissed' };
                }
                update = {
                    isKdsDismissed: true,
                    lastUpdated: FieldValue.serverTimestamp(),
                    offlineUpdated: false,
                    offlineSyncStatus: 'synced',
                    offlineSyncedAt: FieldValue.serverTimestamp(),
                    offlineSyncedBy: actor,
                    _cloudFunctionUpdate: true,
                };
                message = 'Cancelled ticket dismissed';
            } else if (action === '__kds_cancel_order__' || action === '__kds_reject_pending__') {
                if (!reason) throw new HttpsError('invalid-argument', 'Cancellation reason is required.');
                if (currentStage === 'cancelled') {
                    alreadyHandled = true;
                    message = 'Order is already cancelled';
                } else if (posKdsCanApproveCancellation(staff)) {
                    update = posKdsBuildCancelledPayload(data, actor, reason, action === '__kds_reject_pending__' ? 'kds_reject' : 'kds');
                    if (action === '__kds_reject_pending__') update.kitchenDecisionStatus = 'rejected';
                    if (orderType === 'dine_in' && branchId && tableId) {
                        const afterData = { ...data, status: 'cancelled', orderStatus: 'cancelled' };
                        cleanup = await posKdsReadTableCleanup(transaction, branchId, tableId, tableName, orderId, afterData);
                    }
                    message = 'Order cancelled';
                } else {
                    update = {
                        cancellationRequestStatus: 'pending',
                        cancellationRequestedAt: FieldValue.serverTimestamp(),
                        cancellationRequestedBy: actor,
                        cancellationRequestedByUid: request.auth.uid,
                        cancellationReason: reason,
                        'cancellationRequest.status': 'pending',
                        'cancellationRequest.reason': reason,
                        'cancellationRequest.requestedAt': FieldValue.serverTimestamp(),
                        'cancellationRequest.requestedBy': actor,
                        'cancellationRequest.requestedByUid': request.auth.uid,
                        lastUpdated: FieldValue.serverTimestamp(),
                        _cloudFunctionUpdate: true,
                    };
                    if (action === '__kds_reject_pending__') update.kitchenDecisionStatus = 'rejected';
                    message = 'Cancellation request sent for manager approval';
                }
            } else if (action === '__kds_approve_cancellation__') {
                if (!posKdsCanApproveCancellation(staff)) {
                    throw new HttpsError('permission-denied', 'Manager approval is required.');
                }
                if (currentStage === 'cancelled') {
                    alreadyHandled = true;
                    message = 'Order is already cancelled';
                } else {
                    update = posKdsBuildCancelledPayload(data, actor, firstNonEmpty(data.cancellationReason, data?.cancellationRequest?.reason, 'Cancellation approved'), 'kds_manager');
                    if (orderType === 'dine_in' && branchId && tableId) {
                        const afterData = { ...data, status: 'cancelled', orderStatus: 'cancelled' };
                        cleanup = await posKdsReadTableCleanup(transaction, branchId, tableId, tableName, orderId, afterData);
                    }
                    message = 'Cancellation approved and order cancelled';
                }
            } else if (action === '__kds_reject_cancellation__') {
                if (!posKdsCanApproveCancellation(staff)) {
                    throw new HttpsError('permission-denied', 'Manager approval is required.');
                }
                if (!reason) throw new HttpsError('invalid-argument', 'Rejection reason is required.');
                update = {
                    cancellationRequestStatus: 'rejected',
                    cancellationRejectedAt: FieldValue.serverTimestamp(),
                    cancellationRejectedBy: actor,
                    cancellationRejectionReason: reason,
                    'cancellationRequest.status': 'rejected',
                    'cancellationRequest.rejectedAt': FieldValue.serverTimestamp(),
                    'cancellationRequest.rejectedBy': actor,
                    'cancellationRequest.rejectionReason': reason,
                    lastUpdated: FieldValue.serverTimestamp(),
                    _cloudFunctionUpdate: true,
                };
                message = 'Cancellation request rejected';
            } else if (action === 'preparing' || action === 'pending') {
                if (currentStage === 'cancelled' || currentStage === 'completed') {
                    throw new HttpsError('failed-precondition', 'Order has already been closed.');
                }
                if (currentStage === 'preparing' && action === 'preparing') {
                    alreadyHandled = true;
                } else {
                    const decisionStatus = isAutoAccepted ? 'auto_accepted' : 'accepted';
                    update = {
                        status: 'preparing',
                        orderStatus: 'preparing',
                        kitchenDecisionStatus: decisionStatus,
                        kitchenAcceptedAt: FieldValue.serverTimestamp(),
                        ...(isAutoAccepted ? { autoAcceptedAt: FieldValue.serverTimestamp(), isAutoAccepted: true } : { isAutoAccepted: false }),
                        lastUpdated: FieldValue.serverTimestamp(),
                        'timestamps.preparing': FieldValue.serverTimestamp(),
                        completedItems: [],
                        completedItemLineIds: [],
                        statusHistory: FieldValue.arrayUnion(posKdsStatusHistory('preparing', actor)),
                        _cloudFunctionUpdate: true,
                    };
                    message = currentStage === 'prepared' || currentStage === 'served'
                        ? 'Order recalled to kitchen'
                        : 'Order -> PREPARING';
                }
            } else if (action === 'prepared') {
                if (currentStage === 'cancelled' || currentStage === 'completed') {
                    throw new HttpsError('failed-precondition', 'Order has already been closed.');
                }
                if (currentStage === 'prepared') {
                    alreadyHandled = true;
                } else {
                    update = {
                        status: 'prepared',
                        orderStatus: 'prepared',
                        preparedAt: FieldValue.serverTimestamp(),
                        lastUpdated: FieldValue.serverTimestamp(),
                        'timestamps.prepared': FieldValue.serverTimestamp(),
                        completedItems: allItemIndexes,
                        completedItemLineIds: rawItems.map(posKdsItemLineId).filter(Boolean),
                        statusHistory: FieldValue.arrayUnion(posKdsStatusHistory('prepared', actor)),
                        _cloudFunctionUpdate: true,
                    };
                }
            } else if (action === 'served') {
                if (orderType !== 'dine_in') {
                    throw new HttpsError('failed-precondition', 'Only dine-in orders can be marked served.');
                }
                if (currentStage === 'cancelled' || currentStage === 'completed') {
                    alreadyHandled = true;
                } else if (captured) {
                    update = {
                        ...posKdsTerminalPayload(data, 'paid', actor),
                        servedAt: FieldValue.serverTimestamp(),
                        'timestamps.served': FieldValue.serverTimestamp(),
                        completedItems: allItemIndexes,
                        completedItemLineIds: rawItems.map(posKdsItemLineId).filter(Boolean),
                    };
                    if (branchId && tableId) {
                        const afterData = { ...data, status: 'paid', orderStatus: 'completed' };
                        cleanup = await posKdsReadTableCleanup(transaction, branchId, tableId, tableName, orderId, afterData);
                    }
                    message = 'Order served and table marked dirty';
                } else {
                    update = {
                        status: 'served',
                        orderStatus: 'served',
                        servedAt: FieldValue.serverTimestamp(),
                        lastUpdated: FieldValue.serverTimestamp(),
                        'timestamps.served': FieldValue.serverTimestamp(),
                        completedItems: allItemIndexes,
                        completedItemLineIds: rawItems.map(posKdsItemLineId).filter(Boolean),
                        statusHistory: FieldValue.arrayUnion(posKdsStatusHistory('served', actor)),
                        _cloudFunctionUpdate: true,
                    };
                }
            } else if (['paid', 'collected', 'delivered'].includes(action)) {
                if (!captured) {
                    throw new HttpsError('failed-precondition', 'Payment must be captured before this order can be closed.');
                }
                const terminal = posPaymentTerminalStatus(orderType);
                const closeStatus = action === terminal ? action : terminal;
                if (currentStage === 'completed' && currentStatus === closeStatus) {
                    alreadyHandled = true;
                } else {
                    update = posKdsTerminalPayload(data, closeStatus, actor);
                    if (orderType === 'dine_in' && branchId && tableId) {
                        const afterData = { ...data, status: closeStatus, orderStatus: 'completed' };
                        cleanup = await posKdsReadTableCleanup(transaction, branchId, tableId, tableName, orderId, afterData);
                    }
                    message = `Order -> ${closeStatus.toUpperCase()}`;
                }
            } else {
                throw new HttpsError('invalid-argument', 'Unsupported KDS action.');
            }

            if (Object.keys(update).length > 0) transaction.update(orderRef, update);
            const tableMarkedDirty = cleanup ? posKdsApplyDirtyIfTableEmpty(transaction, cleanup, actor, 'kds_order_closed') : false;
            return {
                orderId,
                status: update.status || currentStatus,
                orderStatus: update.orderStatus || currentStage,
                alreadyHandled,
                tableMarkedDirty,
                message,
            };
        });
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('posKdsTransitionOrder failed', { message: error?.message || String(error), stack: error?.stack });
        throw new HttpsError('internal', 'Order action could not be completed. Please refresh KDS and retry.');
    }
});

exports.posUpdateKdsItemStatus = onCall({ region: GCP_LOCATION, timeoutSeconds: 30 }, async (request) => {
    try {
        if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
        const staff = await loadCallableStaffData(request.auth);
        if (!staff || staff.data?.isActive === false) {
            throw new HttpsError('permission-denied', 'Active staff profile is required.');
        }
        const orderId = firstNonEmpty(request.data?.orderId).trim();
        const rawIndex = Number(request.data?.itemIndex);
        const itemIndex = Number.isInteger(rawIndex) ? rawIndex : -1;
        const lineId = firstNonEmpty(request.data?.lineId).trim();
        const completed = request.data?.completed === true;
        if (!orderId || itemIndex < 0) throw new HttpsError('invalid-argument', 'Order id and item index are required.');
        return await db.runTransaction(async (transaction) => {
            const ref = db.collection('Orders').doc(orderId);
            const snap = await transaction.get(ref);
            if (!snap.exists) throw new HttpsError('not-found', 'Order was not found.');
            const data = snap.data() || {};
            posPaymentAssertStaffCanAccess(staff, posPaymentOrderBranchIds(data));
            const stage = posPaymentStageFromOrder(data);
            if (stage === 'completed' || stage === 'cancelled') {
                throw new HttpsError('failed-precondition', 'Closed orders cannot be changed.');
            }
            const items = posKdsRawItems(data);
            if (itemIndex >= items.length) throw new HttpsError('failed-precondition', 'This dish is no longer on the order.');
            const matchedLineId = lineId && items.some((item) => posKdsItemLineId(item) === lineId) ? lineId : '';
            const update = {
                lastUpdated: FieldValue.serverTimestamp(),
                _cloudFunctionUpdate: true,
            };
            if (matchedLineId) {
                update.completedItemLineIds = completed
                    ? FieldValue.arrayUnion(matchedLineId)
                    : FieldValue.arrayRemove(matchedLineId);
            } else {
                update.completedItems = completed
                    ? FieldValue.arrayUnion(itemIndex)
                    : FieldValue.arrayRemove(itemIndex);
            }
            transaction.update(ref, update);
            return { orderId, itemIndex, lineId: matchedLineId || null, completed };
        });
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('posUpdateKdsItemStatus failed', { message: error?.message || String(error), stack: error?.stack });
        throw new HttpsError('internal', 'Dish status could not be updated. Please refresh KDS and retry.');
    }
});

exports.posForceClearTable = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    try {
        if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
        const staff = await loadCallableStaffData(request.auth);
        if (!staff || staff.data?.isActive === false) {
            throw new HttpsError('permission-denied', 'Active staff profile is required.');
        }
        const branchId = firstNonEmpty(request.data?.branchId).trim();
        const tableId = firstNonEmpty(request.data?.tableId).trim();
        const tableName = firstNonEmpty(request.data?.tableName).trim();
        const reason = firstNonEmpty(request.data?.reason, 'Table forcefully cleared').trim();
        if (!branchId || !tableId) throw new HttpsError('invalid-argument', 'Branch and table are required.');
        const actor = posKdsActor(staff, request.auth);
        posPaymentAssertStaffCanAccess(staff, [branchId]);
        const inventoryRestoreTargets = {};
        return await db.runTransaction(async (transaction) => {
            const branchRef = db.collection('Branch').doc(branchId);
            const branchSnap = await transaction.get(branchRef);
            if (!branchSnap.exists) throw new HttpsError('not-found', 'Branch was not found.');
            const branchData = branchSnap.data() || {};
            const tableRootKey = posPaymentTableRootKey(branchData);
            const tables = branchData[tableRootKey] && typeof branchData[tableRootKey] === 'object' ? branchData[tableRootKey] : {};
            const tableData = tables[tableId] && typeof tables[tableId] === 'object' ? tables[tableId] : {};
            const currentOrderId = firstNonEmpty(tableData.currentOrderId);
            const cleanup = await posKdsReadTableCleanup(transaction, branchId, tableId, tableName, currentOrderId, null);
            let paidOrdersCompleted = 0;
            let unpaidOrdersCancelled = 0;
            const statusHistory = posKdsStatusHistory('table_force_cleared', actor, reason, 'pos_floor_plan');
            for (const doc of cleanup.orderSnaps) {
                const data = doc.data() || {};
                const isCurrent = currentOrderId && currentOrderId === doc.id;
                if (data.forceCleared === true || data.tableForceCleared === true) continue;
                if (posPaymentOrderType(data) !== 'dine_in') continue;
                if (!isCurrent && !posKdsMatchesTable(data, tableId, tableName)) continue;
                const stage = posPaymentStageFromOrder(data);
                if (!isCurrent && (stage === 'completed' || stage === 'cancelled')) continue;
                const captured = posPaymentIsCaptured(data);
                const update = {
                    forceCleared: true,
                    tableForceCleared: true,
                    forceClearedAt: FieldValue.serverTimestamp(),
                    forceClearedBy: actor,
                    forceClearedReason: reason,
                    tableReleasedAt: FieldValue.serverTimestamp(),
                    lastUpdated: FieldValue.serverTimestamp(),
                    statusHistory: FieldValue.arrayUnion(statusHistory),
                    _cloudFunctionUpdate: true,
                };
                if (captured) {
                    Object.assign(update, {
                        status: 'paid',
                        orderStatus: 'completed',
                        completedAt: FieldValue.serverTimestamp(),
                        'timestamps.paid': FieldValue.serverTimestamp(),
                    });
                    paidOrdersCompleted += 1;
                } else {
                    Object.assign(update, {
                        status: 'cancelled',
                        orderStatus: 'cancelled',
                        paymentStatus: 'unpaid',
                        cancelledAt: FieldValue.serverTimestamp(),
                        cancelledBy: actor,
                        cancellationReason: reason,
                        cancellationSource: 'table_force_clear',
                        'timestamps.cancelled': FieldValue.serverTimestamp(),
                    });
                    if (data.inventoryDeducted === true && data.inventoryRestored !== true) {
                        update.inventoryRestorePending = true;
                        update.inventoryRestorePendingReason = 'table_force_clear';
                        const restoreBranchIds = posPaymentOrderBranchIds(data);
                        inventoryRestoreTargets[doc.id] = restoreBranchIds.length ? restoreBranchIds : [branchId];
                    }
                    unpaidOrdersCancelled += 1;
                }
                transaction.update(doc.ref, update);
            }
            transaction.update(branchRef, {
                [`${tableRootKey}.${tableId}.status`]: 'available',
                [`${tableRootKey}.${tableId}.currentOrderId`]: FieldValue.delete(),
                [`${tableRootKey}.${tableId}.qrSessionActive`]: false,
                [`${tableRootKey}.${tableId}.qrSessionId`]: FieldValue.delete(),
                [`${tableRootKey}.${tableId}.occupiedAt`]: FieldValue.delete(),
                [`${tableRootKey}.${tableId}.dirtyAt`]: FieldValue.delete(),
                [`${tableRootKey}.${tableId}.forceClearedAt`]: FieldValue.serverTimestamp(),
                [`${tableRootKey}.${tableId}.forceClearedBy`]: actor,
            });
            cleanup.sessionSnaps.forEach((doc) => transaction.update(doc.ref, {
                status: 'closed',
                closedAt: FieldValue.serverTimestamp(),
                closedBy: actor,
                forceCleared: true,
            }));
            cleanup.requestSnaps.forEach((doc) => transaction.update(doc.ref, {
                status: 'resolved',
                resolvedAt: FieldValue.serverTimestamp(),
                resolvedBy: actor,
                resolution: 'table_force_cleared',
            }));
            return {
                ordersClosed: paidOrdersCompleted + unpaidOrdersCancelled,
                paidOrdersCompleted,
                unpaidOrdersCancelled,
                qrSessionsClosed: cleanup.sessionSnaps.length,
                serviceRequestsResolved: cleanup.requestSnaps.length,
                inventoryRestoreTargets,
                alreadyHandled: paidOrdersCompleted + unpaidOrdersCancelled === 0,
            };
        });
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('posForceClearTable failed', { message: error?.message || String(error), stack: error?.stack });
        throw new HttpsError('internal', 'Table could not be force-cleared. Please refresh POS and retry.');
    }
});

function bulkOrderLineItems(data) {
    const rawItems = Array.isArray(data?.lineItems) ? data.lineItems : [];
    return rawItems
        .filter((item) => item && typeof item === 'object')
        .map((item) => ({
            menuItemId: firstNonEmpty(item.menuItemId, item.productId, item.itemId, item.id),
            menuItemName: firstNonEmpty(item.menuItemName, item.name, 'Item'),
            categoryName: firstNonEmpty(item.categoryName, item.category),
            quantity: Math.max(1, Math.floor(safeStockNumber(item.quantity) || 1)),
            unitPrice: posPaymentMoney(item.unitPrice ?? item.price),
        }))
        .filter((item) => item.menuItemId && item.quantity > 0);
}

function bulkOrderTrustedTotal(data) {
    const items = bulkOrderLineItems(data);
    const itemTotal = posPaymentMoney(items.reduce(
        (sum, item) => sum + (item.unitPrice * item.quantity),
        0,
    ));
    if (itemTotal > 0) return itemTotal;
    return posPaymentMoney(data?.totalAmount ?? data?.total ?? data?.amount);
}

function bulkOrderPaidAmount(data, totalAmount) {
    const payments = Array.isArray(data?.paymentHistory) ? data.paymentHistory : [];
    const historyTotal = posPaymentMoney(payments.reduce(
        (sum, payment) => sum + posPaymentMoney(payment?.appliedAmount ?? payment?.amount),
        0,
    ));
    const explicit = Math.max(
        historyTotal,
        posPaymentMoney(data?.advanceDeposit),
        posPaymentMoney(data?.paidAmount),
    );
    return posPaymentMoney(Math.min(Math.max(0, explicit), Math.max(0, totalAmount)));
}

function bulkImmediateReservations(data) {
    const raw = Array.isArray(data?.ingredientReservations) ? data.ingredientReservations : [];
    return raw
        .filter((entry) => entry && typeof entry === 'object' && entry.isDeferred !== true)
        .map((entry) => ({
            ingredientId: firstNonEmpty(entry.ingredientId),
            totalQty: safeStockNumber(entry.totalQty ?? entry.quantity ?? entry.qty),
        }))
        .filter((entry) => entry.ingredientId && entry.totalQty > 0);
}

async function bulkRecipeForMenuItem(transaction, itemId, menuData) {
    const recipeId = firstNonEmpty(menuData?.recipeId);
    if (recipeId) {
        const snap = await transaction.get(db.collection('recipes').doc(recipeId));
        if (snap.exists && (snap.data() || {}).isActive !== false) {
            return { id: snap.id, data: snap.data() || {} };
        }
    }
    const linkedSnap = await transaction.get(
        db.collection('recipes').where('linkedMenuItemId', '==', itemId).limit(5),
    );
    const match = linkedSnap.docs.find((doc) => (doc.data() || {}).isActive !== false);
    return match ? { id: match.id, data: match.data() || {} } : null;
}

async function bulkDeductInventoryInTransaction(transaction, {
    branchId,
    items,
    orderRef,
    orderId,
    recordedBy,
}) {
    const operationRef = orderRef.collection('inventoryOperations')
        .doc('order_deduction_bulk_fulfillment');
    const operationSnap = await transaction.get(operationRef);
    if (operationSnap.exists && operationSnap.data()?.applied === true) {
        return false;
    }

    const runningBalances = {};
    const pendingWrites = [];
    let movementCount = 0;

    for (let itemIndex = 0; itemIndex < items.length; itemIndex += 1) {
        const item = items[itemIndex];
        const menuItemId = firstNonEmpty(item.menuItemId, item.productId, item.itemId);
        if (!menuItemId) continue;
        const quantity = Math.max(1, Math.floor(safeStockNumber(item.quantity) || 1));
        const menuRef = db.collection('menu_items').doc(menuItemId);
        const menuSnap = await transaction.get(menuRef);
        if (!menuSnap.exists) continue;
        const menuData = menuSnap.data() || {};
        const recipe = await bulkRecipeForMenuItem(transaction, menuItemId, menuData);
        const lines = recipeIngredientLines(recipe?.data);
        if (!lines.length) continue;

        for (const line of lines) {
            const ingredientId = firstNonEmpty(line?.ingredientId);
            if (!ingredientId) continue;
            const recipeQty = safeStockNumber(line?.quantity);
            if (recipeQty <= 0) continue;

            const ingRef = db.collection('ingredients').doc(ingredientId);
            const ingSnap = await transaction.get(ingRef);
            if (!ingSnap.exists) continue;
            const ingData = { id: ingSnap.id, ...(ingSnap.data() || {}) };
            const ingredientUnit = firstNonEmpty(ingData.unit, 'pieces');
            const lineUnit = firstNonEmpty(line?.unit, ingredientUnit);
            const converted = convertStockUnit(recipeQty * quantity, lineUnit, ingredientUnit);
            if (converted === null) {
                throw new HttpsError(
                    'failed-precondition',
                    `Cannot convert ${lineUnit} to ${ingredientUnit} for ${ingData.name || ingredientId}.`,
                );
            }
            if (converted <= 0) continue;

            const before = Object.prototype.hasOwnProperty.call(runningBalances, ingredientId)
                ? runningBalances[ingredientId]
                : branchStockOnHand(ingData, branchId);
            const after = Math.max(0, posPaymentMoney(before - converted));
            runningBalances[ingredientId] = after;
            movementCount += 1;

            pendingWrites.push(() => {
                transaction.update(ingRef, {
                    [`branchStocks.${branchId}`]: after,
                    updatedAt: FieldValue.serverTimestamp(),
                });
                transaction.set(db.collection('stock_movements').doc(), {
                    branchIds: [branchId],
                    ingredientId,
                    ingredientName: firstNonEmpty(ingData.name, ingredientId),
                    movementType: 'order_deduction',
                    operationId: `bulk_${orderId}_${itemIndex}_${ingredientId}`,
                    sourceType: 'order_inventory',
                    sourceScreen: 'bulk_order_fulfillment',
                    quantity: -converted,
                    balanceBefore: before,
                    balanceAfter: after,
                    referenceId: orderId,
                    batchKey: 'bulk_fulfillment',
                    itemIndex,
                    menuItemId,
                    recipeId: recipe?.id || '',
                    reason: 'Bulk order fulfillment',
                    recordedBy,
                    createdAt: FieldValue.serverTimestamp(),
                });
            });
        }
    }

    pendingWrites.forEach((write) => write());
    transaction.set(operationRef, {
        applied: true,
        movementType: 'order_deduction',
        batchKey: 'bulk_fulfillment',
        itemCount: items.length,
        movementCount,
        recordedBy,
        createdAt: FieldValue.serverTimestamp(),
        reason: 'Bulk order fulfillment',
    }, { merge: true });
    return true;
}

exports.posFulfillBulkOrder = onCall({
    region: GCP_LOCATION,
    timeoutSeconds: 60,
    secrets: MYFATOORAH_SECRET_OPTIONS,
}, async (request) => {
    if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
    const staff = await loadCallableStaffData(request.auth);
    if (!staff || staff.data?.isActive === false) {
        throw new HttpsError('permission-denied', 'Active staff profile is required.');
    }

    const branchId = firstNonEmpty(request.data?.branchId);
    const orderId = firstNonEmpty(request.data?.orderId);
    if (!branchId || !orderId) {
        throw new HttpsError('invalid-argument', 'Branch id and bulk order id are required.');
    }
    posPaymentAssertStaffCanAccess(staff, [branchId]);

    const payment = request.data?.payment && typeof request.data.payment === 'object'
        ? request.data.payment
        : null;
    const providerStatus = payment
        ? await posPaymentVerifyProviderIfNeeded(payment, request.data?.provider || {})
        : null;

    return db.runTransaction(async (transaction) => {
        const bulkRef = db.collection('Branch').doc(branchId)
            .collection('bulkOrders').doc(orderId);
        const branchRef = db.collection('Branch').doc(branchId);
        const posOrderId = `bulk_${orderId}`;
        const posOrderRef = db.collection('Orders').doc(posOrderId);

        const [bulkSnap, branchSnap, posOrderSnap] = await Promise.all([
            transaction.get(bulkRef),
            transaction.get(branchRef),
            transaction.get(posOrderRef),
        ]);
        if (!bulkSnap.exists) throw new HttpsError('not-found', 'Bulk order no longer exists.');
        if (!branchSnap.exists) throw new HttpsError('not-found', 'Selected branch no longer exists.');

        const bulkData = bulkSnap.data() || {};
        const status = (bulkData.status || '').toString().toLowerCase();
        if (status === 'fulfilled') {
            return { fulfilledOrderId: firstNonEmpty(bulkData.fulfilledOrderId, posOrderId), alreadyFulfilled: true };
        }
        if (status === 'cancelled' || status === 'canceled') {
            throw new HttpsError('failed-precondition', 'Cancelled bulk orders cannot be fulfilled.');
        }
        if (status !== 'confirmed') {
            throw new HttpsError('failed-precondition', 'Only confirmed bulk orders can be fulfilled.');
        }

        const items = bulkOrderLineItems(bulkData);
        if (!items.length) throw new HttpsError('failed-precondition', 'Bulk order has no valid line items.');
        const totalAmount = bulkOrderTrustedTotal(bulkData);
        if (totalAmount <= 0) throw new HttpsError('failed-precondition', 'Bulk order total is invalid.');
        const paidBefore = bulkOrderPaidAmount(bulkData, totalAmount);
        const due = posPaymentMoney(Math.max(0, totalAmount - paidBefore));
        if (due > 0 && !payment) {
            throw new HttpsError('failed-precondition', 'Balance payment is required before fulfillment.');
        }

        const balanceParts = due > 0 ? (posPaymentAllocate(payment, [due])[0] || []) : [];
        const priorPart = paidBefore > 0
            ? [{ method: 'advance_deposit', amount: paidBefore, change: 0, appliedAmount: paidBefore }]
            : [];
        const paymentParts = [...priorPart, ...balanceParts];
        const paymentFields = posPaymentWriteFields(
            paymentParts,
            payment || { method: paidBefore > 0 ? 'advance_deposit' : 'cash' },
        );
        const paymentTimestamp = Timestamp.now();
        if (Array.isArray(paymentFields.payments)) {
            paymentFields.payments = paymentFields.payments.map((entry) => ({
                ...entry,
                timestamp: paymentTimestamp,
            }));
        }
        paymentFields.paymentAmount = totalAmount;
        paymentFields.paymentAppliedAmount = totalAmount;

        await bulkDeductInventoryInTransaction(transaction, {
            branchId,
            items,
            orderRef: posOrderRef,
            orderId: posOrderId,
            recordedBy: staff.id,
        });

        const reservations = bulkImmediateReservations(bulkData);
        const branchData = branchSnap.data() || {};
        const currentReservations = branchData.bulkIngredientReservations || {};
        const branchUpdates = {};
        for (const reservation of reservations) {
            const current = safeStockNumber(currentReservations[reservation.ingredientId]);
            branchUpdates[`bulkIngredientReservations.${reservation.ingredientId}`] =
                Math.max(0, posPaymentMoney(current - reservation.totalQty));
        }

        const orderPayload = {
            branchIds: [branchId],
            source: 'bulk_order',
            bulkOrderId: orderId,
            eventName: firstNonEmpty(bulkData.eventName, 'Bulk Order'),
            Order_type: 'bulk_order',
            orderType: 'bulk_order',
            status: 'paid',
            orderStatus: 'completed',
            paymentStatus: 'paid',
            isPaid: true,
            customerName: firstNonEmpty(bulkData.customerName, 'Guest'),
            ...(firstNonEmpty(bulkData.customerPhone) ? { customerPhone: firstNonEmpty(bulkData.customerPhone) } : {}),
            items: items.map((item) => ({
                productId: item.menuItemId,
                menuItemId: item.menuItemId,
                itemId: item.menuItemId,
                name: item.menuItemName,
                category: item.categoryName,
                price: item.unitPrice,
                quantity: item.quantity,
                total: posPaymentMoney(item.unitPrice * item.quantity),
            })),
            subtotal: totalAmount,
            totalAmount,
            discount: 0,
            discountPercent: 0,
            itemCount: items.reduce((sum, item) => sum + item.quantity, 0),
            ...paymentFields,
            paidAt: FieldValue.serverTimestamp(),
            createdBy: staff.id,
            fulfilledBy: staff.id,
            fulfilledAt: FieldValue.serverTimestamp(),
            completedAt: FieldValue.serverTimestamp(),
            'timestamps.completed': FieldValue.serverTimestamp(),
            inventoryDeducted: true,
            inventoryRestored: false,
            deductionOperationId: posOrderId,
            posOrder: true,
            kotPrinted: true,
            lastUpdated: FieldValue.serverTimestamp(),
            ...(posOrderSnap.exists ? {} : {
                timestamp: FieldValue.serverTimestamp(),
                createdAt: FieldValue.serverTimestamp(),
            }),
            ...(providerStatus ? {
                paymentProvider: 'myfatoorah',
                paymentProviderStatus: providerStatus.InvoiceStatus || 'Paid',
                paymentProviderInvoiceId: providerStatus.InvoiceId || providerStatus.InvoiceID || null,
            } : {}),
        };
        transaction.set(posOrderRef, orderPayload, { merge: true });

        const historyUpdates = balanceParts.map((part) => ({
            ...part,
            type: 'bulk_fulfillment_balance',
            recordedBy: staff.id,
            createdAt: Timestamp.now(),
        }));
        transaction.update(bulkRef, {
            status: 'fulfilled',
            fulfilledAt: FieldValue.serverTimestamp(),
            fulfilledOrderId: posOrderId,
            fulfilledBy: staff.id,
            paidAmount: totalAmount,
            balanceDue: 0,
            paymentStatus: 'paid',
            ...(historyUpdates.length ? { paymentHistory: FieldValue.arrayUnion(...historyUpdates) } : {}),
            lastUpdated: FieldValue.serverTimestamp(),
        });
        if (Object.keys(branchUpdates).length) {
            transaction.update(branchRef, branchUpdates);
        }

        return { fulfilledOrderId: posOrderId, alreadyFulfilled: false };
    });
});

const CK_TRANSFER_STATUS = {
    PENDING: 'pending',
    IN_TRANSIT: 'in_transit',
    RECEIVED: 'received',
    CANCELLED: 'cancelled',
};

const CK_TRANSFER_TYPE = {
    INGREDIENT: 'ingredient_transfer',
    PRODUCTION: 'production_distribution',
    BRANCH_REQUEST: 'branch_request',
    DISH: 'dish_transfer',
};

const CK_ITEM_TYPE = {
    INGREDIENT: 'ingredient',
    DISH: 'dish',
};

function ckIsPrivilegedRole(role) {
    return ['dev_admin', 'super_admin', 'superadmin'].includes(normalizeStaffRole(role));
}

function ckStaffBranchIds(staffData) {
    return normalizeIdList(staffData?.branchIds);
}

function ckCanUseCentralKitchen(staffData) {
    if (!staffData || staffData.isActive === false) return false;
    const role = normalizeStaffRole(staffData.role);
    if (ckIsPrivilegedRole(role) || ['branch_admin', 'branchadmin', 'branch_manager', 'branchmanager', 'manager'].includes(role)) {
        return true;
    }
    return hasTruthyPermission(staffData.permissions, [
        'canManageCentralKitchen',
        'canManageInventory',
        'canManageIngredients',
        'central_kitchen',
        'inventory',
    ]);
}

async function ckLoadStaff(request) {
    if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
    const staff = await loadCallableStaffData(request.auth);
    if (!staff || staff.data?.isActive === false) {
        throw new HttpsError('permission-denied', 'Active staff profile is required.');
    }
    if (!ckCanUseCentralKitchen(staff.data)) {
        throw new HttpsError('permission-denied', 'Central Kitchen permission is required.');
    }
    return staff;
}

function ckAssertBranchAccess(staff, branchIds, actionLabel) {
    const ids = normalizeIdList(branchIds);
    if (!ids.length) throw new HttpsError('failed-precondition', 'Transfer is missing branch scope.');
    if (ckIsPrivilegedRole(staff?.data?.role)) return;
    const assigned = ckStaffBranchIds(staff?.data);
    if (!ids.every((id) => assigned.includes(id))) {
        throw new HttpsError('permission-denied', `You can only ${actionLabel} transfers for assigned branches.`);
    }
}

function ckAssertAnyBranchAccess(staff, branchIds, actionLabel) {
    const ids = normalizeIdList(branchIds);
    if (!ids.length) throw new HttpsError('failed-precondition', 'Transfer is missing branch scope.');
    if (ckIsPrivilegedRole(staff?.data?.role)) return;
    const assigned = ckStaffBranchIds(staff?.data);
    if (!ids.some((id) => assigned.includes(id))) {
        throw new HttpsError('permission-denied', `You can only ${actionLabel} transfers for assigned branches.`);
    }
}

function ckStaffName(staff, auth) {
    return firstNonEmpty(
        staff?.data?.name,
        staff?.data?.email,
        staff?.id,
        auth?.token?.email,
        auth?.uid,
        'staff',
    );
}

function ckBranchName(data, fallback) {
    return firstNonEmpty(data?.name, data?.branchName, data?.displayName, fallback);
}

function ckBranchActive(data) {
    return data && data.isActive !== false && data.disabled !== true;
}

function ckTransferType(raw) {
    const value = firstNonEmpty(raw, CK_TRANSFER_TYPE.INGREDIENT);
    if ([CK_TRANSFER_TYPE.INGREDIENT, CK_TRANSFER_TYPE.PRODUCTION, CK_TRANSFER_TYPE.BRANCH_REQUEST, CK_TRANSFER_TYPE.DISH].includes(value)) {
        return value;
    }
    throw new HttpsError('invalid-argument', 'Invalid transfer type.');
}

function ckSanitizeTransferItems(rawItems, transferType) {
    if (!Array.isArray(rawItems) || rawItems.length === 0) {
        throw new HttpsError('invalid-argument', 'Transfer must contain at least one item.');
    }
    if (rawItems.length > 100) {
        throw new HttpsError('invalid-argument', 'A transfer cannot contain more than 100 items.');
    }
    return rawItems.map((raw, index) => {
        if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
            throw new HttpsError('invalid-argument', `Item ${index + 1} is invalid.`);
        }
        const requestedType = firstNonEmpty(raw.itemType, CK_ITEM_TYPE.INGREDIENT);
        const itemType = transferType === CK_TRANSFER_TYPE.PRODUCTION || transferType === CK_TRANSFER_TYPE.DISH
            ? CK_ITEM_TYPE.DISH
            : CK_ITEM_TYPE.INGREDIENT;
        if (requestedType !== itemType && requestedType !== CK_ITEM_TYPE.INGREDIENT && requestedType !== CK_ITEM_TYPE.DISH) {
            throw new HttpsError('invalid-argument', `Item ${index + 1} has an invalid item type.`);
        }
        const quantity = Number(raw.quantity);
        if (!Number.isFinite(quantity) || quantity <= 0 || quantity > 999999) {
            throw new HttpsError('invalid-argument', `Item ${index + 1}: quantity must be greater than 0.`);
        }
        if (itemType === CK_ITEM_TYPE.DISH) {
            const menuItemId = firstNonEmpty(raw.menuItemId, raw.itemId, raw.productId);
            if (!menuItemId) throw new HttpsError('invalid-argument', `Item ${index + 1}: menu item is required.`);
            return {
                itemType,
                menuItemId,
                itemName: firstNonEmpty(raw.itemName, raw.menuItemName, raw.name),
                quantity,
                unit: firstNonEmpty(raw.unit, 'portions'),
                pricePerUnit: posPaymentMoney(raw.pricePerUnit ?? raw.costPerUnit ?? raw.price),
            };
        }
        const ingredientId = firstNonEmpty(raw.ingredientId, raw.itemId);
        if (!ingredientId) throw new HttpsError('invalid-argument', `Item ${index + 1}: ingredient is required.`);
        return {
            itemType,
            ingredientId,
            ingredientName: firstNonEmpty(raw.ingredientName, raw.itemName, raw.name),
            quantity,
            unit: firstNonEmpty(raw.unit, 'pieces'),
            costPerUnit: posPaymentMoney(raw.costPerUnit ?? raw.pricePerUnit ?? raw.cost),
        };
    });
}

function ckIngredientQuantities(items) {
    const totals = {};
    for (const item of items) {
        if (item.itemType !== CK_ITEM_TYPE.INGREDIENT) continue;
        totals[item.ingredientId] = posPaymentMoney((totals[item.ingredientId] || 0) + safeStockNumber(item.quantity));
    }
    return totals;
}

function ckDishItems(items) {
    return items.filter((item) => item.itemType === CK_ITEM_TYPE.DISH);
}

function ckTotalCost(items) {
    return posPaymentMoney(items.reduce((sum, item) => {
        const price = item.itemType === CK_ITEM_TYPE.DISH ? item.pricePerUnit : item.costPerUnit;
        return sum + (safeStockNumber(item.quantity) * posPaymentMoney(price));
    }, 0));
}

function ckTransferDocItems(items) {
    return items.map((item) => {
        if (item.itemType === CK_ITEM_TYPE.DISH) {
            return {
                itemType: CK_ITEM_TYPE.DISH,
                menuItemId: item.menuItemId,
                itemName: item.itemName,
                quantity: item.quantity,
                unit: item.unit || 'portions',
                pricePerUnit: posPaymentMoney(item.pricePerUnit),
            };
        }
        return {
            itemType: CK_ITEM_TYPE.INGREDIENT,
            ingredientId: item.ingredientId,
            ingredientName: item.ingredientName,
            quantity: item.quantity,
            unit: item.unit || 'pieces',
            costPerUnit: posPaymentMoney(item.costPerUnit),
        };
    });
}

function ckIngredientIds(items) {
    return Object.keys(ckIngredientQuantities(items)).sort();
}

function ckDishIds(items) {
    return [...new Set(ckDishItems(items).map((item) => item.menuItemId).filter(Boolean))].sort();
}

function ckIngredientQuantitiesInStockUnit(items, ingredientSnaps) {
    const totals = {};
    for (const item of items) {
        if (item.itemType !== CK_ITEM_TYPE.INGREDIENT) continue;
        const ingredientId = item.ingredientId;
        const ingredient = ingredientSnaps[ingredientId]?.data;
        if (!ingredient) {
            throw new HttpsError('failed-precondition', `Ingredient ${ingredientId} was not found.`);
        }
        const converted = convertStockUnit(safeStockNumber(item.quantity), item.unit, ingredient.unit || item.unit);
        if (converted === null) {
            throw new HttpsError('failed-precondition', `Cannot convert ${item.unit || ''} to ${ingredient.unit || ''} for ${ingredient.name || ingredientId}.`);
        }
        totals[ingredientId] = posPaymentMoney((totals[ingredientId] || 0) + converted);
    }
    return totals;
}

function ckTransferItemsFromData(data) {
    return ckSanitizeTransferItems(Array.isArray(data?.items) ? data.items : [], ckTransferType(data?.transferType));
}

function ckRequireBranchStockKey(ingredientData, branchId, ingredientId, label) {
    if (!branchStockMapHasKey(ingredientData, 'branchStocks', branchId)) {
        throw new HttpsError(
            'failed-precondition',
            `${label} branch is missing stock setup for ${ingredientData?.name || ingredientId}.`,
        );
    }
}

function ckTransferNumberCounterId(now = new Date()) {
    const year = now.getUTCFullYear();
    const month = `${now.getUTCMonth() + 1}`.padStart(2, '0');
    return `stock_transfer_${year}_${month}`;
}

function ckTransferNumberFromCounter(counterId, sequence) {
    const parts = counterId.split('_');
    const year = parts[2];
    const month = parts[3];
    return `TRF-${year}-${month}-${sequence.toString().padStart(4, '0')}`;
}

async function ckValidateDishItems(transaction, items) {
    const dishIds = ckDishIds(items);
    const menuDataById = {};
    for (const menuItemId of dishIds) {
        const snap = await transaction.get(db.collection('menu_items').doc(menuItemId));
        if (!snap.exists) throw new HttpsError('failed-precondition', `Menu item ${menuItemId} was not found.`);
        const data = snap.data() || {};
        if (data.isActive === false || data.isAvailable === false) {
            throw new HttpsError('failed-precondition', `${data.name || menuItemId} is not active.`);
        }
        menuDataById[menuItemId] = data;
    }
    return menuDataById;
}

function ckExpiryMillis(batch) {
    return timestampMillis(batch?.expiryDate || batch?.expiryAt);
}

function ckFormatBatch(batch) {
    const result = { ...batch, quantity: posPaymentMoney(batch.quantity) };
    if (result.initialQuantity !== undefined) result.initialQuantity = posPaymentMoney(result.initialQuantity);
    return result;
}

function ckFormatAllocation(batch, quantity) {
    return {
        batchId: firstNonEmpty(batch.batchId),
        quantity: posPaymentMoney(quantity),
        ...(batch.expiryDate ? { expiryDate: batch.expiryDate } : {}),
        ...(batch.receivedAt ? { receivedAt: batch.receivedAt } : {}),
        shelfLifeDaysSnapshot: batch.shelfLifeDaysSnapshot || null,
        sourceType: batch.sourceType || null,
        sourceId: batch.sourceId || null,
        unit: batch.unit || null,
        costPerUnit: posPaymentMoney(batch.costPerUnit),
        status: batch.status || null,
    };
}

function ckConsumePerishableFifo(ingredientData, branchId, quantity) {
    const nowMs = Date.now();
    const batches = branchExpiryBatchRows(ingredientData, branchId)
        .map((entry) => ({ ...entry }))
        .sort((a, b) => {
            const am = ckExpiryMillis(a);
            const bm = ckExpiryMillis(b);
            if (!am && !bm) return firstNonEmpty(a.batchId).localeCompare(firstNonEmpty(b.batchId));
            if (!am) return 1;
            if (!bm) return -1;
            return am - bm;
        });
    let remaining = posPaymentMoney(quantity);
    const allocations = [];
    for (const batch of batches) {
        if (remaining <= 0.0001) break;
        const qty = safeStockNumber(batch.quantity);
        if (qty <= 0) continue;
        const expiryMs = ckExpiryMillis(batch);
        const status = firstNonEmpty(batch.status);
        if (!expiryMs || status === 'unknown_expiry') continue;
        if (expiryMs < nowMs || status === 'expired') continue;
        const take = posPaymentMoney(Math.min(qty, remaining));
        batch.quantity = posPaymentMoney(qty - take);
        remaining = posPaymentMoney(remaining - take);
        allocations.push(ckFormatAllocation(batch, take));
    }
    if (remaining > 0.0001) {
        return {
            appliedQuantity: posPaymentMoney(quantity - remaining),
            clamped: true,
            batches: batches.filter((batch) => safeStockNumber(batch.quantity) > 0).map(ckFormatBatch),
            allocations,
        };
    }
    return {
        appliedQuantity: posPaymentMoney(quantity),
        clamped: false,
        batches: batches.filter((batch) => safeStockNumber(batch.quantity) > 0).map(ckFormatBatch),
        allocations,
    };
}

function ckRestorePerishableAllocations(ingredientData, branchId, allocations, fallbackQuantity, sourceType, transferId) {
    const batches = branchExpiryBatchRows(ingredientData, branchId).map((entry) => ({ ...entry }));
    const restored = [];
    for (const raw of Array.isArray(allocations) ? allocations : []) {
        if (!raw || typeof raw !== 'object') continue;
        const qty = safeStockNumber(raw.quantity);
        if (qty <= 0) continue;
        const batchId = firstNonEmpty(raw.batchId);
        const existing = batches.find((batch) => batchId && firstNonEmpty(batch.batchId) === batchId);
        if (existing) {
            existing.quantity = posPaymentMoney(safeStockNumber(existing.quantity) + qty);
            existing.initialQuantity = Math.max(safeStockNumber(existing.initialQuantity), safeStockNumber(existing.quantity));
        } else {
            batches.push({
                batchId: batchId || `${branchId}_${sourceType}_${transferId}_${Date.now()}`,
                quantity: qty,
                initialQuantity: qty,
                receivedAt: raw.receivedAt || Timestamp.now(),
                ...(raw.expiryDate ? { expiryDate: raw.expiryDate } : {}),
                shelfLifeDaysSnapshot: raw.shelfLifeDaysSnapshot || null,
                sourceType: raw.sourceType || sourceType,
                sourceId: raw.sourceId || transferId,
                unit: raw.unit || ingredientData.unit || '',
                costPerUnit: posPaymentMoney(raw.costPerUnit || ingredientData.costPerUnit),
                status: raw.status || (raw.expiryDate ? 'active' : 'unknown_expiry'),
                ...(!raw.expiryDate ? { warning: 'Expiry date is unknown. This stock is not orderable.' } : {}),
            });
        }
        restored.push(ckFormatAllocation(raw, qty));
    }
    if (!restored.length && fallbackQuantity > 0) {
        const qty = posPaymentMoney(fallbackQuantity);
        const fallback = {
            batchId: `${branchId}_${sourceType}_${transferId}_${Date.now()}`,
            quantity: qty,
            initialQuantity: qty,
            receivedAt: Timestamp.now(),
            sourceType,
            sourceId: transferId,
            unit: ingredientData.unit || '',
            costPerUnit: posPaymentMoney(ingredientData.costPerUnit),
            status: 'unknown_expiry',
            warning: 'Expiry date is unknown. This stock is not orderable.',
        };
        batches.push(fallback);
        restored.push(ckFormatAllocation(fallback, qty));
    }
    return {
        batches: batches.filter((batch) => safeStockNumber(batch.quantity) > 0).map(ckFormatBatch),
        allocations: restored,
    };
}

function ckBatchAllocationsByIngredient(raw) {
    const result = {};
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return result;
    for (const [ingredientId, value] of Object.entries(raw)) {
        if (!Array.isArray(value)) continue;
        result[ingredientId] = value.filter((entry) => entry && typeof entry === 'object').map((entry) => ({ ...entry }));
    }
    return result;
}

function ckTransferResult(transferId, data, alreadyHandled = false) {
    return {
        transferId,
        transferNumber: firstNonEmpty(data?.transferNumber, transferId),
        status: firstNonEmpty(data?.status),
        alreadyHandled,
    };
}

function inventoryCanManageWaste(staffData) {
    if (!staffData || staffData.isActive === false) return false;
    const role = normalizeStaffRole(staffData.role);
    if (['dev_admin', 'super_admin', 'superadmin', 'admin', 'branch_admin', 'branchadmin', 'branch_manager', 'branchmanager', 'manager'].includes(role)) {
        return true;
    }
    return hasTruthyPermission(staffData, [
        'inventory',
        'waste',
        'stock_management',
        'canManageInventory',
        'canManageWaste',
        'canManageIngredients',
        'canRecordWaste',
    ]);
}

async function inventoryExpiredWriteOffFeatureEnabled() {
    const stockDisabled = await isAppFeatureExplicitlyDisabled('inventory', 'stock_management');
    const wasteDisabled = await isAppFeatureExplicitlyDisabled('inventory', 'waste_tracking');
    return !(stockDisabled && wasteDisabled);
}

async function inventoryLoadWasteStaff(request) {
    if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
    const staff = await loadCallableStaffData(request.auth);
    if (!staff || !inventoryCanManageWaste(staff.data || {})) {
        throw new HttpsError('permission-denied', 'Stock write-off permission is required.');
    }
    if (!(await inventoryExpiredWriteOffFeatureEnabled())) {
        throw new HttpsError('permission-denied', 'Expired stock write-off is not enabled for this tier.');
    }
    return staff;
}

function inventoryAssertBranchAccess(staff, branchId) {
    if (!branchId) throw new HttpsError('invalid-argument', 'Branch is required.');
    const role = normalizeStaffRole(staff?.data?.role);
    if (['dev_admin', 'super_admin', 'superadmin'].includes(role)) return;
    const assigned = normalizeIdList(staff?.data?.branchIds);
    if (!assigned.includes(branchId)) {
        throw new HttpsError('permission-denied', 'You can only write off stock for assigned branches.');
    }
}

function inventoryExpiredWriteOffId(ingredientId, branchId, batchId) {
    return `expired_${ingredientId}_${branchId}_${batchId}`
        .replace(/[^A-Za-z0-9_-]/g, '_')
        .replace(/_+/g, '_');
}

function inventoryExpiryReviewId(ingredientId, branchId, batchId, action) {
    return `expiry_review_${action}_${ingredientId}_${branchId}_${batchId}`
        .replace(/[^A-Za-z0-9_-]/g, '_')
        .replace(/_+/g, '_');
}

function inventoryNormalizeExpiryBatchesForBranch({
    rawBatches,
    ingredientId,
    branchId,
    unit,
    unitCost,
    branchStock,
    preserveMissingExpiry = true,
}) {
    const cleanBatches = Array.isArray(rawBatches)
        ? rawBatches
            .filter((entry) => entry && typeof entry === 'object' && !Array.isArray(entry))
            .map((entry, index) => ({
                ...entry,
                batchId: firstNonEmpty(entry.batchId, `batch_${index}`),
                quantity: safeStockNumber(entry.quantity),
            }))
            .filter((entry) => entry.quantity > 0)
        : [];
    const explicitQty = cleanBatches.reduce((sum, entry) => sum + safeStockNumber(entry.quantity), 0);
    const remainingStock = posPaymentMoney(branchStock);
    const missingQty = posPaymentMoney(Math.max(0, remainingStock - explicitQty));
    if (preserveMissingExpiry && missingQty > 0) {
        const existingMissing = cleanBatches.find((entry) =>
            firstNonEmpty(entry.status) === 'unknown_expiry' || !timestampMillis(entry.expiryDate || entry.expiryAt)
        );
        if (existingMissing) {
            existingMissing.quantity = posPaymentMoney(safeStockNumber(existingMissing.quantity) + missingQty);
            existingMissing.status = 'unknown_expiry';
            existingMissing.warning = 'Expiry date is unknown. This stock needs review.';
        } else {
            cleanBatches.push({
                batchId: inventoryExpiryReviewId(ingredientId, branchId, 'missing', 'batch'),
                quantity: missingQty,
                initialQuantity: missingQty,
                receivedAt: Timestamp.now(),
                unit,
                costPerUnit: posPaymentMoney(unitCost),
                status: 'unknown_expiry',
                warning: 'Expiry date is unknown. This stock needs review.',
            });
        }
    }
    return cleanBatches.map(inventoryFormatBatch);
}

function inventoryCleanFirestoreValue(value) {
    if (value === undefined) return null;
    if (value === null) return null;
    if (value instanceof Timestamp) return value;
    if (value instanceof Date) return Timestamp.fromDate(value);
    if (Array.isArray(value)) return value.map(inventoryCleanFirestoreValue);
    if (typeof value === 'object') {
        const out = {};
        Object.entries(value).forEach(([key, entry]) => {
            if (entry !== undefined && typeof entry !== 'function') {
                out[key] = inventoryCleanFirestoreValue(entry);
            }
        });
        return out;
    }
    return value;
}

function inventoryFormatBatch(batch) {
    return inventoryCleanFirestoreValue({
        ...batch,
        quantity: posPaymentMoney(batch.quantity),
        ...(batch.initialQuantity !== undefined ? { initialQuantity: posPaymentMoney(batch.initialQuantity) } : {}),
    });
}

function inventoryFormatAllocation(batch, quantity) {
    return inventoryCleanFirestoreValue({
        batchId: firstNonEmpty(batch.batchId),
        quantity: posPaymentMoney(quantity),
        ...(batch.expiryDate ? { expiryDate: batch.expiryDate } : {}),
        ...(batch.receivedAt ? { receivedAt: batch.receivedAt } : {}),
        shelfLifeDaysSnapshot: batch.shelfLifeDaysSnapshot || null,
        sourceType: batch.sourceType || null,
        sourceId: batch.sourceId || null,
        unit: batch.unit || null,
        costPerUnit: posPaymentMoney(batch.costPerUnit),
        status: batch.status || null,
    });
}

function inventoryStaffName(staff, auth, fallback = '') {
    return firstNonEmpty(
        fallback,
        staff?.data?.name,
        staff?.data?.displayName,
        staff?.data?.email,
        auth?.token?.email,
        auth?.uid,
        'system',
    );
}

exports.inventoryWriteOffExpiredBatch = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    try {
        const staff = await inventoryLoadWasteStaff(request);
        const ingredientId = firstNonEmpty(request.data?.ingredientId);
        const branchId = firstNonEmpty(request.data?.branchId);
        const batchId = firstNonEmpty(request.data?.batchId);
        if (!ingredientId || !branchId || !batchId) {
            throw new HttpsError('invalid-argument', 'Expired stock row is incomplete.');
        }
        inventoryAssertBranchAccess(staff, branchId);

        const recordedBy = inventoryStaffName(staff, request.auth, request.data?.recordedBy);
        const recordedByName = inventoryStaffName(staff, request.auth, request.data?.recordedByName);
        const recordedByEmail = firstNonEmpty(
            request.data?.recordedByEmail,
            staff?.data?.email,
            request.auth?.token?.email,
            '',
        );
        const recordedByUid = firstNonEmpty(
            request.data?.recordedByUid,
            request.auth?.uid,
            staff?.id,
            '',
        );
        const operationId = inventoryExpiredWriteOffId(ingredientId, branchId, batchId);
        const ingredientRef = db.collection('ingredients').doc(ingredientId);
        const wasteRef = db.collection('waste_entries').doc(operationId);

        return await db.runTransaction(async (transaction) => {
            const existingWaste = await transaction.get(wasteRef);
            if (existingWaste.exists) {
                const data = existingWaste.data() || {};
                return {
                    wasteEntryId: wasteRef.id,
                    operationId,
                    ingredientId,
                    branchId,
                    batchId,
                    quantity: safeStockNumber(data.quantity || data.actualDeducted),
                    estimatedLoss: posPaymentMoney(data.estimatedLoss),
                    alreadyHandled: true,
                };
            }

            const ingredientSnap = await transaction.get(ingredientRef);
            if (!ingredientSnap.exists) {
                throw new HttpsError('not-found', 'This ingredient no longer exists.');
            }
            const ingredient = ingredientSnap.data() || {};
            if (ingredient.isActive === false) {
                throw new HttpsError('failed-precondition', 'This ingredient is inactive.');
            }
            if (ingredient.isPerishable !== true) {
                throw new HttpsError('failed-precondition', 'This ingredient is no longer tracked as perishable.');
            }

            const rawExpiryMap = ingredient.branchExpiryBatches && typeof ingredient.branchExpiryBatches === 'object'
                ? ingredient.branchExpiryBatches
                : {};
            const rawBatches = Array.isArray(rawExpiryMap[branchId]) ? rawExpiryMap[branchId] : [];
            const batches = rawBatches.map((raw, index) => {
                if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
                return {
                    ...raw,
                    batchId: firstNonEmpty(raw.batchId, `batch_${index}`),
                    quantity: safeStockNumber(raw.quantity),
                };
            });
            const batchIndex = batches.findIndex((batch) => batch && firstNonEmpty(batch.batchId) === batchId);
            if (batchIndex < 0) {
                throw new HttpsError('failed-precondition', 'Expired batch was already handled.');
            }

            const batch = { ...batches[batchIndex] };
            const quantity = safeStockNumber(batch.quantity);
            const expiryMs = timestampMillis(batch.expiryDate || batch.expiryAt);
            const batchStatus = firstNonEmpty(batch.status);
            if (quantity <= 0 || !expiryMs || (expiryMs >= Date.now() && batchStatus !== 'expired')) {
                throw new HttpsError('failed-precondition', 'Expired batch was already handled.');
            }

            const branchStocks = ingredient.branchStocks && typeof ingredient.branchStocks === 'object'
                ? { ...ingredient.branchStocks }
                : {};
            const currentStock = safeStockNumber(branchStocks[branchId]);
            const unit = firstNonEmpty(batch.unit, ingredient.unit);
            const unitCost = safeStockNumber(batch.costPerUnit) > 0
                ? safeStockNumber(batch.costPerUnit)
                : safeStockNumber(ingredient.costPerUnit);
            const estimatedLoss = posPaymentMoney(quantity * unitCost);
            const newStock = posPaymentMoney(Math.max(0, currentStock - quantity));

            batches[batchIndex] = { ...batch, quantity: 0 };
            const nextExpiryMap = { ...rawExpiryMap };
            branchStocks[branchId] = newStock;
            nextExpiryMap[branchId] = inventoryNormalizeExpiryBatchesForBranch({
                rawBatches: batches.filter((entry) => entry && safeStockNumber(entry.quantity) > 0),
                ingredientId,
                branchId,
                unit,
                unitCost,
                branchStock: newStock,
                preserveMissingExpiry: true,
            });

            const allocation = inventoryFormatAllocation(batch, quantity);
            transaction.update(ingredientRef, {
                branchStocks,
                branchExpiryBatches: nextExpiryMap,
                updatedAt: FieldValue.serverTimestamp(),
            });

            const movementRef = db.collection('stock_movements').doc();
            transaction.set(movementRef, {
                branchIds: [branchId],
                ingredientId,
                ingredientName: firstNonEmpty(ingredient.name, 'Ingredient'),
                movementType: 'waste',
                operationId,
                sourceType: 'expired_stock_write_off',
                sourceScreen: 'inventory_waste',
                quantity: -quantity,
                unit,
                unitCost,
                balanceBefore: currentStock,
                balanceAfter: newStock,
                referenceId: operationId,
                reason: 'Expired stock write-off',
                batchAllocations: [allocation],
                recordedBy,
                recordedByName,
                recordedByEmail,
                recordedByUid,
                createdAt: FieldValue.serverTimestamp(),
            });

            transaction.set(wasteRef, {
                branchIds: [branchId],
                itemType: 'ingredient',
                itemId: ingredientId,
                itemName: firstNonEmpty(ingredient.name, 'Ingredient'),
                unit,
                quantity,
                actualDeducted: quantity,
                batchAllocations: [allocation],
                reason: 'expired',
                reasonNote: 'Expired batch write-off',
                estimatedLoss,
                wasteDate: FieldValue.serverTimestamp(),
                recordedBy,
                notes: `Expired batch ${batchId} written off. This is a non-cash inventory write-off.`,
                photoUrls: [],
                createdAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
                inventoryDeducted: true,
                operationId,
                sourceType: 'expired_stock_write_off',
                sourceScreen: 'inventory_waste',
                recordedByName,
                recordedByEmail,
                recordedByUid,
            });

            return {
                wasteEntryId: wasteRef.id,
                operationId,
                ingredientId,
                branchId,
                batchId,
                quantity,
                estimatedLoss,
                alreadyHandled: false,
            };
        });
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('inventoryWriteOffExpiredBatch failed', {
            message: error?.message,
            stack: error?.stack,
            ingredientId: request.data?.ingredientId,
            branchId: request.data?.branchId,
            batchId: request.data?.batchId,
            uid: request.auth?.uid,
        });
        throw new HttpsError('internal', 'Waste could not be saved right now. Please try again.');
    }
});

exports.inventoryResolveExpiryReviewStock = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    try {
        const staff = await inventoryLoadWasteStaff(request);
        const ingredientId = firstNonEmpty(request.data?.ingredientId);
        const branchId = firstNonEmpty(request.data?.branchId);
        const batchId = firstNonEmpty(request.data?.batchId);
        const action = firstNonEmpty(request.data?.action).toLowerCase();
        if (!ingredientId || !branchId || !batchId) {
            throw new HttpsError('invalid-argument', 'Stock review row is incomplete.');
        }
        if (!['assign_expiry', 'write_off'].includes(action)) {
            throw new HttpsError('invalid-argument', 'Choose whether to assign an expiry date or write off the stock.');
        }
        inventoryAssertBranchAccess(staff, branchId);

        const requestedQty = safeStockNumber(request.data?.quantity);
        const expiryMs = timestampMillis(request.data?.expiryDate);
        if (action === 'assign_expiry' && (!expiryMs || expiryMs <= Date.now())) {
            throw new HttpsError('invalid-argument', 'Choose a future expiry date for this stock.');
        }

        const recordedBy = inventoryStaffName(staff, request.auth, request.data?.recordedBy);
        const recordedByName = inventoryStaffName(staff, request.auth, request.data?.recordedByName);
        const recordedByEmail = firstNonEmpty(
            request.data?.recordedByEmail,
            staff?.data?.email,
            request.auth?.token?.email,
            '',
        );
        const recordedByUid = firstNonEmpty(
            request.data?.recordedByUid,
            request.auth?.uid,
            staff?.id,
            '',
        );

        const operationId = inventoryExpiryReviewId(ingredientId, branchId, batchId, action);
        const ingredientRef = db.collection('ingredients').doc(ingredientId);
        const movementRef = db.collection('stock_movements').doc(operationId);
        const wasteRef = db.collection('waste_entries').doc(operationId);

        return await db.runTransaction(async (transaction) => {
            const [existingMovement, existingWaste, ingredientSnap] = await Promise.all([
                transaction.get(movementRef),
                transaction.get(wasteRef),
                transaction.get(ingredientRef),
            ]);
            if (existingMovement.exists || existingWaste.exists) {
                return {
                    operationId,
                    ingredientId,
                    branchId,
                    batchId,
                    action,
                    alreadyHandled: true,
                };
            }
            if (!ingredientSnap.exists) {
                throw new HttpsError('not-found', 'This ingredient no longer exists.');
            }
            const ingredient = ingredientSnap.data() || {};
            if (ingredient.isActive === false) {
                throw new HttpsError('failed-precondition', 'This ingredient is inactive.');
            }
            if (ingredient.isPerishable !== true) {
                throw new HttpsError('failed-precondition', 'This ingredient is no longer tracked as perishable.');
            }

            const rawExpiryMap = ingredient.branchExpiryBatches && typeof ingredient.branchExpiryBatches === 'object'
                ? ingredient.branchExpiryBatches
                : {};
            const rawBatches = Array.isArray(rawExpiryMap[branchId]) ? rawExpiryMap[branchId] : [];
            const batches = rawBatches
                .filter((entry) => entry && typeof entry === 'object' && !Array.isArray(entry))
                .map((raw, index) => ({
                    ...raw,
                    batchId: firstNonEmpty(raw.batchId, `batch_${index}`),
                    quantity: safeStockNumber(raw.quantity),
                }));
            let batchIndex = batches.findIndex((batch) => firstNonEmpty(batch.batchId) === batchId);
            const branchStocks = ingredient.branchStocks && typeof ingredient.branchStocks === 'object'
                ? { ...ingredient.branchStocks }
                : {};
            const currentStock = safeStockNumber(branchStocks[branchId]);
            const unit = firstNonEmpty(ingredient.unit);
            const unitCost = safeStockNumber(ingredient.costPerUnit);
            if (batchIndex < 0 && batchId === inventoryExpiryReviewId(ingredientId, branchId, 'missing', 'batch')) {
                const explicitQty = batches.reduce((sum, entry) => sum + safeStockNumber(entry.quantity), 0);
                const missingQty = posPaymentMoney(Math.max(0, currentStock - explicitQty));
                if (missingQty > 0) {
                    batches.push({
                        batchId,
                        quantity: missingQty,
                        initialQuantity: missingQty,
                        receivedAt: Timestamp.now(),
                        unit,
                        costPerUnit: unitCost,
                        status: 'unknown_expiry',
                        warning: 'Expiry date is unknown. This stock needs review.',
                    });
                    batchIndex = batches.length - 1;
                }
            }
            if (batchIndex < 0) {
                return {
                    operationId,
                    ingredientId,
                    branchId,
                    batchId,
                    action,
                    alreadyHandled: true,
                };
            }

            const batch = { ...batches[batchIndex] };
            const currentQty = safeStockNumber(batch.quantity);
            const batchExpiryMs = timestampMillis(batch.expiryDate || batch.expiryAt);
            const isMissingExpiry = !batchExpiryMs || firstNonEmpty(batch.status) === 'unknown_expiry';
            if (currentQty <= 0) {
                return {
                    operationId,
                    ingredientId,
                    branchId,
                    batchId,
                    action,
                    alreadyHandled: true,
                };
            }
            if (!isMissingExpiry && action === 'assign_expiry') {
                return {
                    operationId,
                    ingredientId,
                    branchId,
                    batchId,
                    action,
                    alreadyHandled: true,
                };
            }

            const batchUnit = firstNonEmpty(batch.unit, unit);
            const batchUnitCost = safeStockNumber(batch.costPerUnit) > 0
                ? safeStockNumber(batch.costPerUnit)
                : unitCost;
            const quantity = requestedQty > 0 ? Math.min(currentQty, requestedQty) : currentQty;
            const now = Timestamp.now();
            const nextExpiryMap = { ...rawExpiryMap };

            if (action === 'assign_expiry') {
                const expiry = Timestamp.fromDate(new Date(expiryMs));
                batches[batchIndex] = {
                    ...batch,
                    quantity: currentQty,
                    initialQuantity: safeStockNumber(batch.initialQuantity) || currentQty,
                    expiryDate: expiry,
                    status: 'active',
                    warning: null,
                    reviewedAt: now,
                    reviewedByUid: recordedByUid,
                    reviewedByName: recordedByName,
                };
                nextExpiryMap[branchId] = inventoryNormalizeExpiryBatchesForBranch({
                    rawBatches: batches,
                    ingredientId,
                    branchId,
                    unit: batchUnit,
                    unitCost: batchUnitCost,
                    branchStock: currentStock,
                    preserveMissingExpiry: false,
                });
                transaction.update(ingredientRef, {
                    branchExpiryBatches: nextExpiryMap,
                    updatedAt: FieldValue.serverTimestamp(),
                });
                transaction.set(movementRef, {
                    branchIds: [branchId],
                    ingredientId,
                    ingredientName: firstNonEmpty(ingredient.name, 'Ingredient'),
                    movementType: 'expiry_review',
                    operationId,
                    sourceType: 'expiry_review_assign',
                    sourceScreen: 'inventory_stock_review',
                    quantity: 0,
                    unit: batchUnit,
                    unitCost: batchUnitCost,
                    balanceBefore: currentStock,
                    balanceAfter: currentStock,
                    referenceId: operationId,
                    reason: 'Assigned expiry date to reviewed stock',
                    expiryDate: expiry,
                    batchAllocations: [inventoryFormatAllocation({ ...batch, unit: batchUnit, costPerUnit: batchUnitCost, expiryDate: expiry, status: 'active' }, currentQty)],
                    recordedBy,
                    recordedByName,
                    recordedByEmail,
                    recordedByUid,
                    createdAt: FieldValue.serverTimestamp(),
                });
                return {
                    operationId,
                    ingredientId,
                    branchId,
                    batchId,
                    action,
                    quantity: currentQty,
                    alreadyHandled: false,
                };
            }

            const newStock = posPaymentMoney(Math.max(0, currentStock - quantity));
            const remainingQty = posPaymentMoney(Math.max(0, currentQty - quantity));
            if (remainingQty > 0) {
                batches[batchIndex] = { ...batch, quantity: remainingQty };
            } else {
                batches[batchIndex] = { ...batch, quantity: 0 };
            }
            branchStocks[branchId] = newStock;
            nextExpiryMap[branchId] = inventoryNormalizeExpiryBatchesForBranch({
                rawBatches: batches.filter((entry) => safeStockNumber(entry.quantity) > 0),
                ingredientId,
                branchId,
                unit: batchUnit,
                unitCost: batchUnitCost,
                branchStock: newStock,
                preserveMissingExpiry: true,
            });
            const allocation = inventoryFormatAllocation({ ...batch, unit: batchUnit, costPerUnit: batchUnitCost }, quantity);
            const estimatedLoss = posPaymentMoney(quantity * batchUnitCost);
            transaction.update(ingredientRef, {
                branchStocks,
                branchExpiryBatches: nextExpiryMap,
                updatedAt: FieldValue.serverTimestamp(),
            });
            transaction.set(movementRef, {
                branchIds: [branchId],
                ingredientId,
                ingredientName: firstNonEmpty(ingredient.name, 'Ingredient'),
                movementType: 'waste',
                operationId,
                sourceType: 'expiry_review_write_off',
                sourceScreen: 'inventory_stock_review',
                quantity: -quantity,
                unit: batchUnit,
                unitCost: batchUnitCost,
                balanceBefore: currentStock,
                balanceAfter: newStock,
                referenceId: operationId,
                reason: 'Missing expiry stock write-off',
                batchAllocations: [allocation],
                recordedBy,
                recordedByName,
                recordedByEmail,
                recordedByUid,
                createdAt: FieldValue.serverTimestamp(),
            });
            transaction.set(wasteRef, {
                branchIds: [branchId],
                itemType: 'ingredient',
                itemId: ingredientId,
                itemName: firstNonEmpty(ingredient.name, 'Ingredient'),
                unit: batchUnit,
                quantity,
                actualDeducted: quantity,
                batchAllocations: [allocation],
                reason: 'missing_expiry',
                reasonNote: 'Missing expiry stock write-off',
                estimatedLoss,
                wasteDate: FieldValue.serverTimestamp(),
                recordedBy,
                notes: `Missing expiry stock ${batchId} written off. This is a non-cash inventory write-off.`,
                photoUrls: [],
                createdAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
                inventoryDeducted: true,
                operationId,
                sourceType: 'expiry_review_write_off',
                sourceScreen: 'inventory_stock_review',
                recordedByName,
                recordedByEmail,
                recordedByUid,
            });
            return {
                wasteEntryId: wasteRef.id,
                operationId,
                ingredientId,
                branchId,
                batchId,
                action,
                quantity,
                estimatedLoss,
                alreadyHandled: false,
            };
        });
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('inventoryResolveExpiryReviewStock failed', {
            message: error?.message,
            stack: error?.stack,
            ingredientId: request.data?.ingredientId,
            branchId: request.data?.branchId,
            batchId: request.data?.batchId,
            action: request.data?.action,
            uid: request.auth?.uid,
        });
        throw new HttpsError('internal', 'Stock review could not be saved right now. Please try again.');
    }
});

function supplierEmailNormalize(raw) {
    return (raw || '').toString().trim();
}

function supplierEmailEscape(raw) {
    return supplierEmailNormalize(raw)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
}

function supplierEmailIsValid(email) {
    return /^[^\s@]+@[^\s@]+\.[^\s@]+$/i.test(supplierEmailNormalize(email));
}

function supplierEmailActorName(staff, auth) {
    return firstNonEmpty(
        staff?.data?.displayName,
        staff?.data?.name,
        staff?.data?.email,
        auth?.token?.email,
        auth?.uid,
        'Staff',
    );
}

function supplierEmailCanDirectSend(staffData) {
    if (!staffData || staffData.isActive === false) return false;
    const role = normalizeStaffRole(staffData.role || staffData.staffType);
    return [
        'dev_admin',
        'super_admin',
        'superadmin',
        'admin',
        'branch_admin',
        'branchadmin',
        'branch_manager',
        'branchmanager',
        'manager',
    ].includes(role);
}

function supplierEmailAssertBranchAccess(staff, branchIds) {
    const role = normalizeStaffRole(staff?.data?.role || staff?.data?.staffType);
    if (['dev_admin', 'super_admin', 'superadmin'].includes(role)) return;
    const target = normalizeIdList(branchIds);
    if (!target.length) return;
    const assigned = normalizeIdList(staff?.data?.branchIds);
    if (!target.some((branchId) => assigned.includes(branchId))) {
        throw new HttpsError('permission-denied', 'This supplier is outside your branch access.');
    }
}

async function supplierEmailLoadStaff(request) {
    if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
    const staff = await loadCallableStaffData(request.auth);
    if (!staff || staff.data?.isActive === false) {
        throw new HttpsError('permission-denied', 'Only active staff can send supplier email.');
    }
    return staff;
}

function supplierEmailBuildHtml({ supplier, subject, body, senderName }) {
    const supplierName = supplierEmailEscape(firstNonEmpty(supplier.companyName, supplier.name, 'Supplier'));
    const contact = supplierEmailEscape(firstNonEmpty(supplier.contactPerson, supplierName));
    const cleanBody = supplierEmailEscape(body).replace(/\n/g, '<br>');
    return `<!doctype html>
<html>
  <body style="margin:0;background:#F5F3FF;font-family:Arial,Helvetica,sans-serif;color:#1F2937;">
    <div style="max-width:720px;margin:0 auto;padding:28px 16px;">
      <div style="background:#4527A0;color:#fff;border-radius:18px 18px 0 0;padding:28px;">
        <div style="font-size:13px;letter-spacing:1.4px;text-transform:uppercase;color:#D1C4E9;">Qore Suite Procurement</div>
        <h1 style="margin:8px 0 0;font-size:26px;line-height:1.25;">${supplierEmailEscape(subject)}</h1>
      </div>
      <div style="background:#fff;border:1px solid #E5E7EB;border-top:0;border-radius:0 0 18px 18px;padding:28px;">
        <p style="font-size:16px;margin:0 0 18px;">Dear ${contact},</p>
        <div style="font-size:15px;line-height:1.62;margin:0 0 24px;">${cleanBody}</div>
        <div style="background:#F9FAFB;border:1px solid #E5E7EB;border-radius:12px;padding:14px;margin-top:22px;">
          <div style="font-weight:700;color:#4527A0;">Supplier</div>
          <div style="margin-top:4px;">${supplierName}</div>
        </div>
        <p style="font-size:13px;color:#6B7280;margin-top:28px;">Sent by ${supplierEmailEscape(senderName)} through Qore Admin.</p>
      </div>
    </div>
  </body>
</html>`;
}

function supplierEmailBuildText({ supplier, body, senderName }) {
    const contact = firstNonEmpty(supplier.contactPerson, supplier.companyName, 'Supplier');
    return `Dear ${contact},\n\n${body}\n\nSupplier: ${firstNonEmpty(supplier.companyName, 'Supplier')}\nSent by ${senderName} through Qore Admin.`;
}

async function supplierEmailLoadRequestAndSupplier(requestId) {
    const requestRef = db.collection('supplier_email_requests').doc(requestId);
    const requestSnap = await requestRef.get();
    if (!requestSnap.exists) throw new HttpsError('not-found', 'Email request not found.');
    const data = requestSnap.data() || {};
    return { requestRef, data };
}

exports.supplierSendOrRequestEmail = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    try {
        const staff = await supplierEmailLoadStaff(request);
        const supplierId = supplierEmailNormalize(request.data?.supplierId);
        const to = supplierEmailNormalize(request.data?.to).toLowerCase();
        const subject = supplierEmailNormalize(request.data?.subject);
        const body = supplierEmailNormalize(request.data?.body);
        if (!supplierId) throw new HttpsError('invalid-argument', 'Supplier is required.');
        if (!supplierEmailIsValid(to)) throw new HttpsError('invalid-argument', 'Please enter a valid supplier email address.');
        if (!subject || subject.length > 180) throw new HttpsError('invalid-argument', 'Subject must be between 1 and 180 characters.');
        if (!body || body.length > 6000) throw new HttpsError('invalid-argument', 'Message must be between 1 and 6000 characters.');

        const supplierSnap = await db.collection('suppliers').doc(supplierId).get();
        if (!supplierSnap.exists) throw new HttpsError('not-found', 'Supplier not found.');
        const supplier = supplierSnap.data() || {};
        if (supplier.isActive === false) throw new HttpsError('failed-precondition', 'Supplier is inactive.');
        const branchIds = normalizeIdList(supplier.branchIds);
        supplierEmailAssertBranchAccess(staff, branchIds);

        const requestRef = db.collection('supplier_email_requests').doc();
        const mailRef = db.collection('mail').doc();
        const senderName = supplierEmailActorName(staff, request.auth);
        const html = supplierEmailBuildHtml({ supplier, subject, body, senderName });
        const text = supplierEmailBuildText({ supplier, body, senderName });
        const mailPayload = {
            to,
            message: { subject, html, text },
        };
        const direct = supplierEmailCanDirectSend(staff.data || {});
        const baseRequest = {
            type: 'supplier_custom',
            supplierId,
            supplierName: firstNonEmpty(supplier.companyName, supplier.name, 'Supplier'),
            branchIds,
            to,
            subject,
            bodyText: body,
            htmlPreview: html,
            textPreview: text,
            mailPayload,
            requestedById: request.auth.uid,
            requestedByUid: request.auth.uid,
            requestedByName: senderName,
            requestedByEmail: firstNonEmpty(staff.data?.email, request.auth.token?.email),
            createdAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
        };

        const batch = db.batch();
        if (direct) {
            batch.set(requestRef, {
                ...baseRequest,
                status: 'sent',
                mailDocumentId: mailRef.id,
                sentAt: FieldValue.serverTimestamp(),
                reviewedById: request.auth.uid,
                reviewedByName: senderName,
                reviewedByEmail: firstNonEmpty(staff.data?.email, request.auth.token?.email),
            });
            batch.set(mailRef, mailPayload);
            await batch.commit();
            return { requestId: requestRef.id, status: 'sent', mailDocumentId: mailRef.id };
        }

        batch.set(requestRef, {
            ...baseRequest,
            status: 'pending_approval',
        });
        await batch.commit();
        return { requestId: requestRef.id, status: 'pending_approval' };
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('supplierSendOrRequestEmail failed', {
            message: error?.message,
            stack: error?.stack,
            supplierId: request.data?.supplierId,
            uid: request.auth?.uid,
        });
        throw new HttpsError('internal', 'Supplier email could not be processed right now.');
    }
});

exports.supplierApproveEmailRequest = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    try {
        const staff = await supplierEmailLoadStaff(request);
        if (!supplierEmailCanDirectSend(staff.data || {})) {
            throw new HttpsError('permission-denied', 'Only an admin can approve supplier emails.');
        }
        const requestId = supplierEmailNormalize(request.data?.requestId);
        if (!requestId) throw new HttpsError('invalid-argument', 'Email request is required.');
        const actorName = supplierEmailActorName(staff, request.auth);
        const mailRef = db.collection('mail').doc();
        return await db.runTransaction(async (transaction) => {
            const requestRef = db.collection('supplier_email_requests').doc(requestId);
            const snap = await transaction.get(requestRef);
            if (!snap.exists) throw new HttpsError('not-found', 'Email request not found.');
            const data = snap.data() || {};
            if (data.status === 'sent') {
                return { requestId, status: 'sent', mailDocumentId: firstNonEmpty(data.mailDocumentId), alreadyHandled: true };
            }
            if (data.status !== 'pending_approval') {
                throw new HttpsError('failed-precondition', 'Only pending email requests can be approved.');
            }
            supplierEmailAssertBranchAccess(staff, normalizeIdList(data.branchIds));
            const payload = data.mailPayload;
            if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
                throw new HttpsError('failed-precondition', 'Email request is missing the mail payload.');
            }
            transaction.set(mailRef, payload);
            transaction.update(requestRef, {
                status: 'sent',
                mailDocumentId: mailRef.id,
                reviewedById: request.auth.uid,
                reviewedByName: actorName,
                reviewedByEmail: firstNonEmpty(staff.data?.email, request.auth.token?.email),
                sentAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });
            return { requestId, status: 'sent', mailDocumentId: mailRef.id, alreadyHandled: false };
        });
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('supplierApproveEmailRequest failed', {
            message: error?.message,
            stack: error?.stack,
            requestId: request.data?.requestId,
            uid: request.auth?.uid,
        });
        throw new HttpsError('internal', 'Supplier email approval could not be processed right now.');
    }
});

exports.supplierRejectEmailRequest = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    try {
        const staff = await supplierEmailLoadStaff(request);
        if (!supplierEmailCanDirectSend(staff.data || {})) {
            throw new HttpsError('permission-denied', 'Only an admin can reject supplier emails.');
        }
        const requestId = supplierEmailNormalize(request.data?.requestId);
        const reason = supplierEmailNormalize(request.data?.reason);
        if (!requestId) throw new HttpsError('invalid-argument', 'Email request is required.');
        const actorName = supplierEmailActorName(staff, request.auth);
        return await db.runTransaction(async (transaction) => {
            const requestRef = db.collection('supplier_email_requests').doc(requestId);
            const snap = await transaction.get(requestRef);
            if (!snap.exists) throw new HttpsError('not-found', 'Email request not found.');
            const data = snap.data() || {};
            if (data.status === 'rejected') {
                return { requestId, status: 'rejected', alreadyHandled: true };
            }
            if (data.status !== 'pending_approval') {
                throw new HttpsError('failed-precondition', 'Only pending email requests can be rejected.');
            }
            supplierEmailAssertBranchAccess(staff, normalizeIdList(data.branchIds));
            transaction.update(requestRef, {
                status: 'rejected',
                rejectionReason: reason,
                reviewedById: request.auth.uid,
                reviewedByName: actorName,
                reviewedByEmail: firstNonEmpty(staff.data?.email, request.auth.token?.email),
                rejectedAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });
            return { requestId, status: 'rejected', alreadyHandled: false };
        });
    } catch (error) {
        if (error instanceof HttpsError) throw error;
        logger.error('supplierRejectEmailRequest failed', {
            message: error?.message,
            stack: error?.stack,
            requestId: request.data?.requestId,
            uid: request.auth?.uid,
        });
        throw new HttpsError('internal', 'Supplier email rejection could not be processed right now.');
    }
});

async function ckReadIngredientSnaps(transaction, ingredientIds) {
    const snaps = {};
    for (const ingredientId of ingredientIds) {
        const snap = await transaction.get(db.collection('ingredients').doc(ingredientId));
        if (!snap.exists) throw new HttpsError('failed-precondition', `Ingredient ${ingredientId} was not found.`);
        const data = { id: snap.id, ...(snap.data() || {}) };
        if (data.isActive === false) {
            throw new HttpsError('failed-precondition', `${data.name || ingredientId} is inactive.`);
        }
        snaps[ingredientId] = { snap, data };
    }
    return snaps;
}

exports.ckCreateTransfer = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    const staff = await ckLoadStaff(request);
    const sourceBranchId = firstNonEmpty(request.data?.sourceBranchId);
    const destinationBranchId = firstNonEmpty(request.data?.destinationBranchId);
    if (!sourceBranchId || !destinationBranchId) {
        throw new HttpsError('invalid-argument', 'Source and destination branches are required.');
    }
    if (sourceBranchId === destinationBranchId) {
        throw new HttpsError('invalid-argument', 'Source and destination branches must be different.');
    }
    const transferType = ckTransferType(request.data?.transferType);
    if (transferType === CK_TRANSFER_TYPE.BRANCH_REQUEST) {
        ckAssertBranchAccess(staff, [destinationBranchId], 'request');
    } else {
        ckAssertBranchAccess(staff, [sourceBranchId, destinationBranchId], 'create');
    }
    const items = ckSanitizeTransferItems(request.data?.items, transferType);
    const ingredientIds = ckIngredientIds(items);
    const createdBy = firstNonEmpty(request.data?.createdBy, ckStaffName(staff, request.auth));
    const now = new Date();
    const counterId = ckTransferNumberCounterId(now);

    return db.runTransaction(async (transaction) => {
        const sourceRef = db.collection('Branch').doc(sourceBranchId);
        const destRef = db.collection('Branch').doc(destinationBranchId);
        const counterRef = db.collection('system_counters').doc(counterId);
        const transferRef = db.collection('stock_transfers').doc();
        const [sourceSnap, destSnap, counterSnap] = await Promise.all([
            transaction.get(sourceRef),
            transaction.get(destRef),
            transaction.get(counterRef),
        ]);
        if (!sourceSnap.exists) throw new HttpsError('not-found', 'Source branch was not found.');
        if (!destSnap.exists) throw new HttpsError('not-found', 'Destination branch was not found.');
        const sourceData = sourceSnap.data() || {};
        const destData = destSnap.data() || {};
        if (!ckBranchActive(sourceData) || !ckBranchActive(destData)) {
            throw new HttpsError('failed-precondition', 'Source and destination branches must be active.');
        }
        const sourceIsCentralKitchen = sourceData.isCentralKitchen === true;
        const destinationIsCentralKitchen = destData.isCentralKitchen === true;
        if (transferType === CK_TRANSFER_TYPE.BRANCH_REQUEST) {
            if (!sourceIsCentralKitchen) {
                throw new HttpsError('failed-precondition', 'Branch requests must be sourced from a central kitchen.');
            }
            if (destinationIsCentralKitchen) {
                throw new HttpsError('failed-precondition', 'Branch requests must be sent to a regular branch.');
            }
        }

        const ingredientSnaps = await ckReadIngredientSnaps(transaction, ingredientIds);
        const ingredientQtyById = ckIngredientQuantitiesInStockUnit(items, ingredientSnaps);
        await ckValidateDishItems(transaction, items);

        for (const [ingredientId, qty] of Object.entries(ingredientQtyById)) {
            const { data } = ingredientSnaps[ingredientId];
            ckRequireBranchStockKey(data, sourceBranchId, ingredientId, 'Source');
            ckRequireBranchStockKey(data, destinationBranchId, ingredientId, 'Destination');
            const reserved = branchStockReserved(data, sourceBranchId, sourceData);
            const usable = branchUsableStock(data, sourceBranchId);
            const available = posPaymentMoney(usable - reserved);
            if (available + 0.0001 < qty) {
                throw new HttpsError('failed-precondition', `Insufficient stock for ${data.name || ingredientId}: available ${available}, requested ${qty}.`);
            }
        }

        const nextSequence = (safeStockNumber(counterSnap.data()?.nextSequence) || 1);
        const transferNumber = ckTransferNumberFromCounter(counterId, nextSequence);
        transaction.set(counterRef, {
            nextSequence: nextSequence + 1,
            updatedAt: FieldValue.serverTimestamp(),
        }, { merge: true });

        const transferData = {
            transferNumber,
            sourceBranchId,
            sourceBranchName: firstNonEmpty(request.data?.sourceBranchName, ckBranchName(sourceData, sourceBranchId)),
            sourceIsCentralKitchen,
            destinationBranchId,
            destinationBranchName: firstNonEmpty(request.data?.destinationBranchName, ckBranchName(destData, destinationBranchId)),
            destinationIsCentralKitchen,
            transferType,
            status: CK_TRANSFER_STATUS.PENDING,
            items: ckTransferDocItems(items),
            totalCost: ckTotalCost(items),
            notes: firstNonEmpty(request.data?.notes),
            createdBy,
            createdByUid: request.auth.uid,
            createdAt: FieldValue.serverTimestamp(),
            lastStatusChangedAt: FieldValue.serverTimestamp(),
            statusRevision: 1,
            lastOperationId: `create:${request.auth.uid}:${Date.now()}`,
            approvedBy: null,
            approvedAt: null,
            receivedBy: null,
            receivedAt: null,
            branchIds: normalizeIdList([sourceBranchId, destinationBranchId]),
            recordLabel: `${ckBranchName(sourceData, sourceBranchId)} -> ${ckBranchName(destData, destinationBranchId)} (${transferNumber})`,
        };

        for (const [ingredientId, qty] of Object.entries(ingredientQtyById)) {
            transaction.update(db.collection('ingredients').doc(ingredientId), {
                [`branchReservedStocks.${sourceBranchId}`]: FieldValue.increment(qty),
                updatedAt: FieldValue.serverTimestamp(),
            });
        }
        transaction.set(transferRef, transferData);
        return ckTransferResult(transferRef.id, transferData, false);
    });
});

exports.ckApproveDispatchTransfer = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    const staff = await ckLoadStaff(request);
    const transferId = firstNonEmpty(request.data?.transferId);
    if (!transferId) throw new HttpsError('invalid-argument', 'Transfer id is required.');
    const approvedBy = firstNonEmpty(request.data?.approvedBy, ckStaffName(staff, request.auth));

    return db.runTransaction(async (transaction) => {
        const transferRef = db.collection('stock_transfers').doc(transferId);
        const transferSnap = await transaction.get(transferRef);
        if (!transferSnap.exists) throw new HttpsError('not-found', 'Transfer not found.');
        const transfer = transferSnap.data() || {};
        const status = firstNonEmpty(transfer.status);
        if (status === CK_TRANSFER_STATUS.IN_TRANSIT || status === CK_TRANSFER_STATUS.RECEIVED) {
            return ckTransferResult(transferId, transfer, true);
        }
        if (status === CK_TRANSFER_STATUS.CANCELLED) {
            throw new HttpsError('failed-precondition', 'Cancelled transfers cannot be dispatched.');
        }
        if (status !== CK_TRANSFER_STATUS.PENDING) {
            throw new HttpsError('failed-precondition', `Transfer must be pending. Current: ${status || 'unknown'}.`);
        }
        const sourceBranchId = firstNonEmpty(transfer.sourceBranchId);
        const destBranchId = firstNonEmpty(transfer.destinationBranchId);
        ckAssertBranchAccess(staff, [sourceBranchId], 'dispatch');

        const items = ckTransferItemsFromData(transfer);
        const ingredientSnaps = await ckReadIngredientSnaps(transaction, ckIngredientIds(items));
        const ingredientQtyById = ckIngredientQuantitiesInStockUnit(items, ingredientSnaps);
        const batchAllocationsByIngredient = {};

        for (const [ingredientId, qty] of Object.entries(ingredientQtyById)) {
            const { data } = ingredientSnaps[ingredientId];
            ckRequireBranchStockKey(data, sourceBranchId, ingredientId, 'Source');
            ckRequireBranchStockKey(data, destBranchId, ingredientId, 'Destination');
            const sourceStock = branchStockOnHand(data, sourceBranchId);
            const sourceReserved = branchStockValue(data, 'branchReservedStocks', sourceBranchId);
            const usable = branchUsableStock(data, sourceBranchId);
            if (usable + 0.0001 < qty || sourceStock + 0.0001 < qty) {
                throw new HttpsError('failed-precondition', `Insufficient usable stock for ${data.name || ingredientId}.`);
            }
            const update = {
                [`branchStocks.${sourceBranchId}`]: FieldValue.increment(-qty),
                [`branchReservedStocks.${sourceBranchId}`]: Math.max(0, posPaymentMoney(sourceReserved - qty)),
                [`branchInTransitStocks.${destBranchId}`]: FieldValue.increment(qty),
                updatedAt: FieldValue.serverTimestamp(),
            };
            let allocations = [];
            if (data.isPerishable === true) {
                const mutation = ckConsumePerishableFifo(data, sourceBranchId, qty);
                if (mutation.clamped) {
                    throw new HttpsError('failed-precondition', `Insufficient non-expired stock for ${data.name || ingredientId}.`);
                }
                allocations = mutation.allocations;
                update[`branchExpiryBatches.${sourceBranchId}`] = mutation.batches;
                if (allocations.length) batchAllocationsByIngredient[ingredientId] = allocations;
            }
            transaction.update(db.collection('ingredients').doc(ingredientId), update);
            transaction.set(db.collection('stock_movements').doc(), {
                branchIds: [sourceBranchId],
                relatedBranchIds: normalizeIdList([sourceBranchId, destBranchId]),
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName || '',
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName || '',
                ingredientId,
                ingredientName: data.name || ingredientId,
                movementType: 'transfer_out',
                itemType: CK_ITEM_TYPE.INGREDIENT,
                quantity: -qty,
                balanceBefore: sourceStock,
                balanceAfter: posPaymentMoney(sourceStock - qty),
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber || transferId,
                counterpartBranchId: destBranchId,
                counterpartBranchName: transfer.destinationBranchName || '',
                reason: `Stock transfer to ${transfer.destinationBranchName || destBranchId}`,
                ...(allocations.length ? { batchAllocations: allocations } : {}),
                recordedBy: approvedBy,
                createdAt: FieldValue.serverTimestamp(),
            });
            transaction.set(db.collection('stock_movements').doc(), {
                branchIds: [destBranchId],
                relatedBranchIds: normalizeIdList([sourceBranchId, destBranchId]),
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName || '',
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName || '',
                ingredientId,
                ingredientName: data.name || ingredientId,
                movementType: 'transfer_in_transit',
                itemType: CK_ITEM_TYPE.INGREDIENT,
                quantity: qty,
                balanceBefore: branchStockOnHand(data, destBranchId),
                balanceAfter: branchStockOnHand(data, destBranchId),
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber || transferId,
                counterpartBranchId: sourceBranchId,
                counterpartBranchName: transfer.sourceBranchName || '',
                reason: `Stock dispatched from ${transfer.sourceBranchName || sourceBranchId} and awaiting receipt`,
                ...(allocations.length ? { batchAllocations: allocations } : {}),
                recordedBy: approvedBy,
                createdAt: FieldValue.serverTimestamp(),
            });
        }

        for (const item of ckDishItems(items)) {
            transaction.set(db.collection('stock_movements').doc(), {
                branchIds: [sourceBranchId],
                relatedBranchIds: normalizeIdList([sourceBranchId, destBranchId]),
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName || '',
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName || '',
                menuItemId: item.menuItemId,
                ingredientName: item.itemName || item.menuItemId,
                movementType: 'dish_transfer_out',
                itemType: CK_ITEM_TYPE.DISH,
                quantity: -safeStockNumber(item.quantity),
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber || transferId,
                counterpartBranchId: destBranchId,
                counterpartBranchName: transfer.destinationBranchName || '',
                reason: `Dish dispatch to ${transfer.destinationBranchName || destBranchId}`,
                recordedBy: approvedBy,
                createdAt: FieldValue.serverTimestamp(),
            });
            transaction.set(db.collection('stock_movements').doc(), {
                branchIds: [destBranchId],
                relatedBranchIds: normalizeIdList([sourceBranchId, destBranchId]),
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName || '',
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName || '',
                menuItemId: item.menuItemId,
                ingredientName: item.itemName || item.menuItemId,
                movementType: 'dish_transfer_in_transit',
                itemType: CK_ITEM_TYPE.DISH,
                quantity: safeStockNumber(item.quantity),
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber || transferId,
                counterpartBranchId: sourceBranchId,
                counterpartBranchName: transfer.sourceBranchName || '',
                reason: `Dish sent from ${transfer.sourceBranchName || sourceBranchId} and awaiting receipt`,
                recordedBy: approvedBy,
                createdAt: FieldValue.serverTimestamp(),
            });
        }

        const update = {
            status: CK_TRANSFER_STATUS.IN_TRANSIT,
            approvedBy,
            approvedByUid: request.auth.uid,
            approvedAt: FieldValue.serverTimestamp(),
            lastOperationId: `approve:${request.auth.uid}:${Date.now()}`,
            lastStatusChangedAt: FieldValue.serverTimestamp(),
            statusRevision: FieldValue.increment(1),
            ...(Object.keys(batchAllocationsByIngredient).length ? { batchAllocationsByIngredient } : {}),
        };
        transaction.update(transferRef, update);
        return ckTransferResult(transferId, { ...transfer, ...update, status: CK_TRANSFER_STATUS.IN_TRANSIT }, false);
    });
});

exports.ckReceiveTransfer = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    const staff = await ckLoadStaff(request);
    const transferId = firstNonEmpty(request.data?.transferId);
    if (!transferId) throw new HttpsError('invalid-argument', 'Transfer id is required.');
    const receivedBy = firstNonEmpty(request.data?.receivedBy, ckStaffName(staff, request.auth));

    return db.runTransaction(async (transaction) => {
        const transferRef = db.collection('stock_transfers').doc(transferId);
        const transferSnap = await transaction.get(transferRef);
        if (!transferSnap.exists) throw new HttpsError('not-found', 'Transfer not found.');
        const transfer = transferSnap.data() || {};
        const status = firstNonEmpty(transfer.status);
        if (status === CK_TRANSFER_STATUS.RECEIVED) return ckTransferResult(transferId, transfer, true);
        if (status === CK_TRANSFER_STATUS.CANCELLED) throw new HttpsError('failed-precondition', 'Cancelled transfers cannot be received.');
        if (status !== CK_TRANSFER_STATUS.IN_TRANSIT) {
            throw new HttpsError('failed-precondition', `Transfer must be in transit. Current: ${status || 'unknown'}.`);
        }
        const sourceBranchId = firstNonEmpty(transfer.sourceBranchId);
        const destBranchId = firstNonEmpty(transfer.destinationBranchId);
        ckAssertBranchAccess(staff, [destBranchId], 'receive');

        const items = ckTransferItemsFromData(transfer);
        const ingredientSnaps = await ckReadIngredientSnaps(transaction, ckIngredientIds(items));
        const ingredientQtyById = ckIngredientQuantitiesInStockUnit(items, ingredientSnaps);
        const transferAllocations = ckBatchAllocationsByIngredient(transfer.batchAllocationsByIngredient);

        for (const [ingredientId, qty] of Object.entries(ingredientQtyById)) {
            const { data } = ingredientSnaps[ingredientId];
            ckRequireBranchStockKey(data, destBranchId, ingredientId, 'Destination');
            const inTransit = branchStockValue(data, 'branchInTransitStocks', destBranchId);
            if (inTransit + 0.0001 < qty) {
                throw new HttpsError('failed-precondition', `In-transit stock for ${data.name || ingredientId} is lower than this transfer quantity.`);
            }
            const destStock = branchStockOnHand(data, destBranchId);
            const update = {
                [`branchInTransitStocks.${destBranchId}`]: Math.max(0, posPaymentMoney(inTransit - qty)),
                [`branchStocks.${destBranchId}`]: FieldValue.increment(qty),
                updatedAt: FieldValue.serverTimestamp(),
            };
            let allocations = [];
            if (data.isPerishable === true) {
                const restored = ckRestorePerishableAllocations(
                    data,
                    destBranchId,
                    transferAllocations[ingredientId] || [],
                    qty,
                    'transfer_in',
                    transferId,
                );
                update[`branchExpiryBatches.${destBranchId}`] = restored.batches;
                allocations = restored.allocations;
            }
            transaction.update(db.collection('ingredients').doc(ingredientId), update);
            transaction.set(db.collection('stock_movements').doc(), {
                branchIds: [destBranchId],
                relatedBranchIds: normalizeIdList([sourceBranchId, destBranchId]),
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName || '',
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName || '',
                ingredientId,
                ingredientName: data.name || ingredientId,
                movementType: 'transfer_in',
                itemType: CK_ITEM_TYPE.INGREDIENT,
                quantity: qty,
                balanceBefore: destStock,
                balanceAfter: posPaymentMoney(destStock + qty),
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber || transferId,
                counterpartBranchId: sourceBranchId,
                counterpartBranchName: transfer.sourceBranchName || '',
                reason: `Stock received from ${transfer.sourceBranchName || sourceBranchId}`,
                ...(allocations.length ? { batchAllocations: allocations } : {}),
                recordedBy: receivedBy,
                createdAt: FieldValue.serverTimestamp(),
            });
        }

        for (const item of ckDishItems(items)) {
            transaction.set(db.collection('stock_movements').doc(), {
                branchIds: [destBranchId],
                relatedBranchIds: normalizeIdList([sourceBranchId, destBranchId]),
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName || '',
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName || '',
                menuItemId: item.menuItemId,
                ingredientName: item.itemName || item.menuItemId,
                movementType: 'dish_transfer_in',
                itemType: CK_ITEM_TYPE.DISH,
                quantity: safeStockNumber(item.quantity),
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber || transferId,
                counterpartBranchId: sourceBranchId,
                counterpartBranchName: transfer.sourceBranchName || '',
                reason: `Dish received from ${transfer.sourceBranchName || sourceBranchId}`,
                recordedBy: receivedBy,
                createdAt: FieldValue.serverTimestamp(),
            });
        }

        const update = {
            status: CK_TRANSFER_STATUS.RECEIVED,
            receivedBy,
            receivedByUid: request.auth.uid,
            receivedAt: FieldValue.serverTimestamp(),
            lastOperationId: `receive:${request.auth.uid}:${Date.now()}`,
            lastStatusChangedAt: FieldValue.serverTimestamp(),
            statusRevision: FieldValue.increment(1),
            ...(firstNonEmpty(request.data?.notes) ? { receiveNotes: firstNonEmpty(request.data.notes) } : {}),
        };
        transaction.update(transferRef, update);
        return ckTransferResult(transferId, { ...transfer, ...update, status: CK_TRANSFER_STATUS.RECEIVED }, false);
    });
});

exports.ckCancelTransfer = onCall({ region: GCP_LOCATION, timeoutSeconds: 60 }, async (request) => {
    const staff = await ckLoadStaff(request);
    const transferId = firstNonEmpty(request.data?.transferId);
    if (!transferId) throw new HttpsError('invalid-argument', 'Transfer id is required.');
    const cancelledBy = firstNonEmpty(request.data?.cancelledBy, ckStaffName(staff, request.auth));

    return db.runTransaction(async (transaction) => {
        const transferRef = db.collection('stock_transfers').doc(transferId);
        const transferSnap = await transaction.get(transferRef);
        if (!transferSnap.exists) throw new HttpsError('not-found', 'Transfer not found.');
        const transfer = transferSnap.data() || {};
        const status = firstNonEmpty(transfer.status);
        if (status === CK_TRANSFER_STATUS.CANCELLED) return ckTransferResult(transferId, transfer, true);
        if (status === CK_TRANSFER_STATUS.RECEIVED) throw new HttpsError('failed-precondition', 'Received transfers cannot be cancelled.');
        if (status !== CK_TRANSFER_STATUS.PENDING && status !== CK_TRANSFER_STATUS.IN_TRANSIT) {
            throw new HttpsError('failed-precondition', `Transfer cannot be cancelled from status: ${status || 'unknown'}.`);
        }
        const sourceBranchId = firstNonEmpty(transfer.sourceBranchId);
        const destBranchId = firstNonEmpty(transfer.destinationBranchId);
        if (status === CK_TRANSFER_STATUS.PENDING) {
            ckAssertAnyBranchAccess(staff, [sourceBranchId, destBranchId], 'cancel');
        } else {
            ckAssertBranchAccess(staff, [sourceBranchId], 'cancel in-transit');
        }

        const items = ckTransferItemsFromData(transfer);
        const ingredientSnaps = await ckReadIngredientSnaps(transaction, ckIngredientIds(items));
        const ingredientQtyById = ckIngredientQuantitiesInStockUnit(items, ingredientSnaps);
        const transferAllocations = ckBatchAllocationsByIngredient(transfer.batchAllocationsByIngredient);

        for (const [ingredientId, qty] of Object.entries(ingredientQtyById)) {
            const { data } = ingredientSnaps[ingredientId];
            const sourceReserved = branchStockValue(data, 'branchReservedStocks', sourceBranchId);
            const sourceStock = branchStockOnHand(data, sourceBranchId);
            const destInTransit = branchStockValue(data, 'branchInTransitStocks', destBranchId);
            if (status === CK_TRANSFER_STATUS.PENDING) {
                transaction.update(db.collection('ingredients').doc(ingredientId), {
                    [`branchReservedStocks.${sourceBranchId}`]: Math.max(0, posPaymentMoney(sourceReserved - qty)),
                    updatedAt: FieldValue.serverTimestamp(),
                });
                continue;
            }
            const update = {
                [`branchStocks.${sourceBranchId}`]: FieldValue.increment(qty),
                [`branchInTransitStocks.${destBranchId}`]: Math.max(0, posPaymentMoney(destInTransit - qty)),
                updatedAt: FieldValue.serverTimestamp(),
            };
            let allocations = [];
            if (data.isPerishable === true) {
                const restored = ckRestorePerishableAllocations(
                    data,
                    sourceBranchId,
                    transferAllocations[ingredientId] || [],
                    qty,
                    'transfer_cancel_rollback',
                    transferId,
                );
                update[`branchExpiryBatches.${sourceBranchId}`] = restored.batches;
                allocations = restored.allocations;
            }
            transaction.update(db.collection('ingredients').doc(ingredientId), update);
            transaction.set(db.collection('stock_movements').doc(), {
                branchIds: [sourceBranchId],
                relatedBranchIds: normalizeIdList([sourceBranchId, destBranchId]),
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName || '',
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName || '',
                ingredientId,
                ingredientName: data.name || ingredientId,
                movementType: 'transfer_rollback',
                itemType: CK_ITEM_TYPE.INGREDIENT,
                quantity: qty,
                balanceBefore: sourceStock,
                balanceAfter: posPaymentMoney(sourceStock + qty),
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber || transferId,
                counterpartBranchId: destBranchId,
                counterpartBranchName: transfer.destinationBranchName || '',
                reason: `Transfer #${transfer.transferNumber || transferId} cancelled - stock restored`,
                ...(allocations.length ? { batchAllocations: allocations } : {}),
                recordedBy: cancelledBy,
                createdAt: FieldValue.serverTimestamp(),
            });
        }

        const update = {
            status: CK_TRANSFER_STATUS.CANCELLED,
            cancelledBy,
            cancelledByUid: request.auth.uid,
            cancelledAt: FieldValue.serverTimestamp(),
            cancelReason: firstNonEmpty(request.data?.reason, 'Cancelled by admin'),
            lastOperationId: `cancel:${request.auth.uid}:${Date.now()}`,
            lastStatusChangedAt: FieldValue.serverTimestamp(),
            statusRevision: FieldValue.increment(1),
        };
        transaction.update(transferRef, update);
        return ckTransferResult(transferId, { ...transfer, ...update, status: CK_TRANSFER_STATUS.CANCELLED }, false);
    });
});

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
            return null;
        }

        // --- GUARD 4: Skip Cloud Function self-writes (prevents re-trigger loop) ---
        if (afterData._cloudFunctionUpdate === true) {
            return null;
        }

        // --- TRIGGER CONDITIONS ---
        // 1. Status just changed TO 'preparing' (admin accepts order)
        // 2. OR 'autoAssignStarted' was just set (manual trigger from Admin UI)
        const statusBecamePreparing = beforeData.status !== 'preparing' && afterData.status === 'preparing';
        const manualTrigger = !beforeData.autoAssignStarted && afterData.autoAssignStarted;

        if (!statusBecamePreparing && !manualTrigger) {
            return null;
        }

        logger.log(`🚀 [${orderId}] STARTING AUTO-ASSIGNMENT WORKFLOW (trigger: ${statusBecamePreparing ? 'status_change' : 'manual'})`);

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
            await markManualAssignmentReminderHandled(orderId, {
                handledBy: firstNonEmpty(afterData.cancelledByName, afterData.cancelledBy, afterData.updatedByName, afterData.updatedBy, afterData.riderId, 'system'),
                handledByName: firstNonEmpty(afterData.cancelledByName, afterData.cancelledBy, afterData.updatedByName, afterData.updatedBy, afterData.riderId, 'system'),
                handledAction: afterStatus || 'terminal',
            });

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

            return null;
        } catch (error) {
            logger.error(`[${orderId}] Error in handleOrderCancellation:`, error);
            return null;
        }
    }
);

exports.handleStalePosOrderResolution = onDocumentUpdated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const beforeData = event.data.before.data() || {};
        const afterData = event.data.after.data() || {};
        const orderId = event.params.orderId;

        if (beforeData.staleOrder !== true && afterData.staleOrder !== true) return null;

        const stillActive = shouldStalePosOrderStayActive(afterData, Date.now());
        if (stillActive) return null;

        const status = normalizeStatus(afterData.status || afterData.orderStatus || '');
        const handledBy = firstNonEmpty(
            afterData.cancelledByName,
            afterData.cancelledBy,
            afterData.forceClearedBy,
            afterData.updatedByName,
            afterData.updatedBy,
            afterData.cashierName,
            afterData.cashierId,
            'system'
        );
        const handledAction = firstNonEmpty(
            afterData.staleResolution,
            afterData.cancellationSource,
            status,
            'resolved'
        );

        try {
            await markStalePosOrderHandled(orderId, {
                handledBy,
                handledByName: handledBy,
                handledAction,
            });

            const update = {
                staleOrder: false,
                staleResolvedAt: FieldValue.serverTimestamp(),
                staleResolvedBy: handledBy,
                staleResolution: handledAction,
                lastUpdated: FieldValue.serverTimestamp(),
            };
            if (beforeData.staleOrder === true && afterData.staleResolvedAt) {
                delete update.staleResolvedAt;
            }
            await event.data.after.ref.set(update, { merge: true });
            logger.log(`[${orderId}] ✅ Stale POS order notification handled (${handledAction})`);
        } catch (error) {
            logger.error(`[${orderId}] Error resolving stale POS order notification:`, error);
        }
        return null;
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

function orderCancellationRequestedDedupeKey(orderId, data) {
    const nested = data?.cancellationRequest && typeof data.cancellationRequest === 'object'
        ? data.cancellationRequest
        : {};
    const requestedAtMs = timestampToMillis(nested.requestedAt || data?.cancellationRequestedAt);
    return `order_cancel:${orderId}:requested:${requestedAtMs || 'latest'}`;
}

function manualAssignmentReminderDedupeKey(orderId) {
    return `manual_assignment:${orderId}:active`;
}

function stalePosOrderDedupeKey(orderId) {
    return `stale_pos_order:${orderId}:active`;
}

function isManualAssignmentTerminalStatus(status) {
    const normalized = normalizeStatus(status);
    return isTerminalStatus(normalized) || [
        STATUS.RIDER_ASSIGNED,
        STATUS.PICKED_UP,
        'pickedup',
        'completed',
        'closed',
        'settled',
        'void',
        'refunded',
        'rejected',
        'failed',
    ].includes(normalized);
}

function manualAssignmentAgeStartMs(data) {
    return timestampToMillis(
        data?.manualAssignmentEnteredAt ||
        data?.lastAssignmentUpdate ||
        data?.autoAssignFailedAt ||
        data?.timestamp ||
        data?.createdAt
    );
}

function stalePosOrderAgeStartMs(data) {
    return timestampToMillis(
        data?.timestamp ||
        data?.createdAt ||
        data?.createdAtMs ||
        data?.orderPlacedAt ||
        data?.placedAt ||
        data?.timestamps?.pending ||
        data?.timestamps?.createdAt
    );
}

function isClosedStaleOrderStatus(status) {
    const normalized = normalizeStatus(status);
    const key = (normalized || '').toString().trim().toLowerCase();
    return isTerminalStatus(normalized) || [
        'cancelled',
        'refunded',
        'void',
        'failed',
        'rejected',
        'completed',
        'closed',
        'settled',
    ].includes(key);
}

function isStaleOrderEligibleSource(data) {
    const source = normalizeOrderSource(
        data?.source ||
        data?.Order_source ||
        data?.orderSource ||
        data?.platform ||
        data?.aggregatorSource
    );
    const type = normalizeOrderType(data?.Order_type || data?.orderType || data?.type);
    return isAggregatorOrder(data) ||
        ['pos', 'qr_table', 'qr', 'whatsapp'].includes(source) ||
        [ORDER_TYPE.DELIVERY, ORDER_TYPE.PICKUP, ORDER_TYPE.TAKEAWAY, ORDER_TYPE.DINE_IN].includes(type);
}

function shouldStalePosOrderStayActive(data, nowMs = Date.now()) {
    const status = normalizeStatus(data?.status || data?.orderStatus || '');
    if (!status || isClosedStaleOrderStatus(status)) return false;
    if (orderBranchIds(data).length === 0) return false;
    if (!isStaleOrderEligibleSource(data)) return false;
    const ageStartMs = stalePosOrderAgeStartMs(data);
    if (!ageStartMs) return false;
    return (nowMs - ageStartMs) >= 2 * 60 * 60 * 1000;
}

const STALE_POS_ORDER_ACTIVE_STATUSES = [
    STATUS.PENDING,
    STATUS.PREPARING,
    STATUS.PREPARED,
    STATUS.SERVED,
    STATUS.NEEDS_ASSIGNMENT,
    STATUS.RIDER_ASSIGNED,
    STATUS.PICKED_UP,
    'pickedup',
    'ready',
    'placed',
    'accepted',
    'waiting_payment',
    'open',
];

function chunkList(values, size) {
    const chunks = [];
    for (let i = 0; i < values.length; i += size) {
        chunks.push(values.slice(i, i + size));
    }
    return chunks;
}

function stalePosOrderSeverity(ageMinutes) {
    return ageMinutes >= 24 * 60 ? 'critical' : 'warning';
}

async function markStalePosOrderHandled(orderId, {
    handledBy = 'system',
    handledByName = '',
    handledAction = 'resolved',
} = {}) {
    await markAppNotificationHandled(
        stalePosOrderDedupeKey(orderId),
        { handledBy, handledByName, handledAction }
    );
}

function orderCustomerName(data) {
    return firstNonEmpty(
        data?.customerName,
        data?.customer_name,
        data?.customer?.name,
        data?.customerInfo?.name,
        'Customer'
    );
}

function orderCustomerPhone(data) {
    return firstNonEmpty(
        data?.customerPhone,
        data?.phone,
        data?.phoneNumber,
        data?.customer?.mobile_number,
        data?.customer?.phone,
        data?.customerInfo?.phone
    );
}

async function markManualAssignmentReminderHandled(orderId, {
    handledBy = 'system',
    handledByName = '',
    handledAction = 'resolved',
} = {}) {
    await markAppNotificationHandled(
        manualAssignmentReminderDedupeKey(orderId),
        { handledBy, handledByName, handledAction }
    );
}

async function shouldManualAssignmentReminderStayActive(data) {
    const status = normalizeStatus(data?.status || data?.orderStatus || '');
    if (status !== STATUS.NEEDS_ASSIGNMENT) return false;
    if (isManualAssignmentTerminalStatus(status)) return false;
    if ((data?.riderId || '').toString().trim()) return false;
    if (normalizeOrderType(data?.Order_type || data?.orderType || data?.type) !== ORDER_TYPE.DELIVERY) {
        return false;
    }
    if (normalizeIdList(data?.branchIds).length === 0) return false;
    if (await aggregatorUsesAggregatorRider(data)) return false;
    return true;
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
                dedupeKey: orderCancellationRequestedDedupeKey(orderId, afterData),
                metadata: { orderId, orderLabel, requestedBy, reason, status: afterStatus },
            });
            return null;
        }

        if (beforeStatus === 'pending' && ['approved', 'rejected', 'cancelled'].includes(afterStatus)) {
            const approved = afterStatus === 'approved';
            const handledBy = firstNonEmpty(
                afterData.cancellationRequest?.handledByName,
                afterData.cancellationRequest?.handledBy,
                afterData.cancellationRequest?.approvedBy,
                afterData.cancellationRequest?.rejectedBy,
                afterData.cancellationApprovedBy,
                afterData.cancellationRejectedBy,
                afterData.cancelledBy,
                'system'
            );
            await markAppNotificationHandled(
                orderCancellationRequestedDedupeKey(orderId, afterData),
                {
                    handledBy,
                    handledByName: handledBy,
                    handledAction: afterStatus,
                }
            );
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

exports.handleManualAssignmentReminderResolution = onDocumentUpdated(
    { document: "Orders/{orderId}", region: GCP_LOCATION },
    async (event) => {
        const beforeData = event.data.before.data() || {};
        const afterData = event.data.after.data() || {};
        const orderId = event.params.orderId;

        const hadReminder = numberOrZero(beforeData.manualAssignmentReminderCount) > 0 ||
            numberOrZero(afterData.manualAssignmentReminderCount) > 0;
        const wasManual = normalizeStatus(beforeData.status || beforeData.orderStatus || '') === STATUS.NEEDS_ASSIGNMENT;
        if (!hadReminder && !wasManual) return null;

        const stillActive = await shouldManualAssignmentReminderStayActive(afterData);
        if (stillActive) return null;

        const handledBy = firstNonEmpty(
            afterData.assignedByName,
            afterData.assignedBy,
            afterData.cancelledByName,
            afterData.cancelledBy,
            afterData.updatedByName,
            afterData.updatedBy,
            afterData.riderId,
            'system'
        );
        const action = afterData.riderId
            ? 'assigned'
            : (normalizeStatus(afterData.status || afterData.orderStatus || '') || 'resolved');

        await markManualAssignmentReminderHandled(orderId, {
            handledBy,
            handledByName: handledBy,
            handledAction: action,
        });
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

        if (beforeData && beforeStatus && beforeStatus !== afterStatus) {
            const handledBy = firstNonEmpty(
                afterData.updatedByName,
                afterData.updatedBy,
                afterData.approvedBy,
                afterData.receivedBy,
                afterData.cancelledBy,
                'system'
            );
            await markAppNotificationHandled(`stock_transfer:${transferId}:${beforeStatus}`, {
                handledBy,
                handledByName: handledBy,
                handledAction: afterStatus,
            });
        }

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

async function isAppFeatureExplicitlyDisabled(module, subFeature) {
    try {
        const snap = await db.collection('config').doc('app_features').get();
        if (!snap.exists) return false;
        const data = snap.data() || {};
        const moduleData = data[module];
        if (!moduleData || typeof moduleData !== 'object' || Array.isArray(moduleData)) {
            return false;
        }
        if (moduleData.enabled === false) return true;
        if (subFeature && moduleData[subFeature] === false) return true;
        return false;
    } catch (error) {
        logger.warn('Feature flag read failed; continuing notification trigger', {
            module,
            subFeature,
            message: error?.message,
        });
        return false;
    }
}

exports.notifyAttendanceChange = onDocumentWritten(
    { document: "attendance/{attendanceId}", region: GCP_LOCATION },
    async (event) => {
        if (!event.data?.after?.exists) return null;
        if (await isAppFeatureExplicitlyDisabled('human_resources', 'attendance')) {
            return null;
        }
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
        const beforeData = event.data.before.exists ? event.data.before.data() || {} : null;
        const data = event.data.after.data() || {};
        const requestId = event.params.requestId;
        const status = (data.status || '').toString();
        const beforeStatus = (beforeData?.status || '').toString();
        if (beforeData && beforeStatus !== status && beforeStatus === 'pending') {
            const handledBy = firstNonEmpty(
                data.handledByName,
                data.handledBy,
                data.resolvedBy,
                data.acknowledgedBy,
                'system'
            );
            await markAppNotificationHandled(`qr_service_request:${requestId}:pending`, {
                handledBy,
                handledByName: handledBy,
                handledAction: status || 'handled',
            });
        }
        if (beforeData) return null;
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

exports.notifyPurchaseRequestChange = onDocumentWritten(
    { document: "purchase_orders/{purchaseOrderId}", region: GCP_LOCATION },
    async (event) => {
        if (!event.data?.after?.exists) return null;
        const beforeData = event.data.before.exists ? event.data.before.data() || {} : null;
        const afterData = event.data.after.data() || {};
        const purchaseOrderId = event.params.purchaseOrderId;
        const beforeStatus = (beforeData?.status || '').toString();
        const afterStatus = (afterData.status || '').toString();
        const beforeRequestStatus = (beforeData?.requestStatus || '').toString();
        const afterRequestStatus = (afterData.requestStatus || '').toString();
        const branchIds = normalizeIdList(afterData.branchIds || afterData.branchId);
        if (branchIds.length === 0) return null;

        const wasPendingRequest = beforeStatus === 'request_pending' ||
            beforeRequestStatus === 'pending' ||
            beforeData?.isPurchaseRequest === true;
        const isPendingRequest = afterStatus === 'request_pending' ||
            afterRequestStatus === 'pending' ||
            (afterData.isPurchaseRequest === true && afterStatus === 'request_pending');
        const requestLabel = firstNonEmpty(
            afterData.requestNumber,
            afterData.poNumber,
            purchaseOrderId
        );
        const supplierName = firstNonEmpty(afterData.supplierName, afterData.vendorName, 'Supplier');
        const requestedBy = firstNonEmpty(afterData.requestedBy, afterData.createdBy, 'Staff');
        const approvedBy = firstNonEmpty(afterData.approvedBy, afterData.updatedBy, 'Manager');
        const rejectedBy = firstNonEmpty(afterData.rejectedBy, afterData.updatedBy, 'Manager');
        const total = Number(afterData.totalAmount ?? afterData.grandTotal ?? afterData.total ?? 0) || 0;
        const baseNotification = {
            branchIds,
            category: 'procurement',
            entityType: 'purchase_request',
            entityId: purchaseOrderId,
            routeKey: 'procurement',
            targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
            targetPermissions: ['canManagePurchases', 'canApprovePurchaseRequests'],
        };

        if (!beforeData && isPendingRequest) {
            await writeAppNotification({
                ...baseNotification,
                type: 'purchase_request_created',
                severity: 'warning',
                title: `Purchase request ${requestLabel}`,
                body: `${requestedBy} requested ${supplierName}${total > 0 ? ` for QAR ${total.toFixed(2)}` : ''}.`,
                dedupeKey: `purchase_request:${purchaseOrderId}:created`,
                metadata: { purchaseOrderId, requestLabel, supplierName, requestedBy, status: afterStatus },
            });
            return null;
        }

        if (!beforeData || !wasPendingRequest ||
            (beforeStatus === afterStatus && beforeRequestStatus === afterRequestStatus)) {
            return null;
        }

        const generatedNumbers = Array.isArray(afterData.generatedPurchaseOrderNumbers)
            ? afterData.generatedPurchaseOrderNumbers.filter(Boolean).join(', ')
            : '';
        const approved = afterStatus === 'request_approved' ||
            afterRequestStatus === 'approved' ||
            (afterData.isPurchaseRequest === false && afterStatus !== 'request_pending' && afterStatus !== 'request_rejected');
        const rejected = afterRequestStatus === 'rejected' || afterStatus === 'request_rejected';

        if (!approved && !rejected) return null;

        await markAppNotificationHandled(`purchase_request:${purchaseOrderId}:created`, {
            handledBy: approved ? approvedBy : rejectedBy,
            handledByName: approved ? approvedBy : rejectedBy,
            handledAction: approved ? 'approved' : 'rejected',
        });

        await writeAppNotification({
            ...baseNotification,
            type: approved ? 'purchase_request_approved' : 'purchase_request_rejected',
            severity: approved ? 'success' : 'info',
            title: approved
                ? `Purchase request approved: ${requestLabel}`
                : `Purchase request rejected: ${requestLabel}`,
            body: approved
                ? `${approvedBy} approved ${supplierName}${generatedNumbers ? ` and created PO ${generatedNumbers}` : afterData.poNumber ? ` and converted it to PO ${afterData.poNumber}` : ''}.`
                : `${rejectedBy} rejected ${supplierName}${afterData.rejectionReason ? `. Reason: ${afterData.rejectionReason}` : ''}.`,
            dedupeKey: `purchase_request:${purchaseOrderId}:${approved ? 'approved' : 'rejected'}`,
            metadata: {
                purchaseOrderId,
                requestLabel,
                supplierName,
                status: afterStatus,
                requestStatus: afterRequestStatus,
                generatedPurchaseOrderIds: Array.isArray(afterData.generatedPurchaseOrderIds)
                    ? afterData.generatedPurchaseOrderIds
                    : [],
                generatedPurchaseOrderNumbers: Array.isArray(afterData.generatedPurchaseOrderNumbers)
                    ? afterData.generatedPurchaseOrderNumbers
                    : [],
            },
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

    if (!(await validateTaskAuth(req, res, 'processKitchenResponseTask'))) {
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
    if (!(await validateTaskAuth(req, res, 'processAssignmentTask'))) {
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
            logger.warn(`[${sanitizedOrderId}] 🚫 MAX RIDERS LIMIT (${triedCount}/${MAX_TRIED_RIDERS}). Moving to manual.`);
            await unlockRider(assignData.riderId, sanitizedOrderId);
            await markOrderForManualAssignment(sanitizedOrderId, `Max ${MAX_TRIED_RIDERS} riders tried - moving to manual`);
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
            // No more riders - move to manual assignment
            logger.warn(`[${sanitizedOrderId}] No more riders available. Moving to manual assignment.`);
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
        const orderData = freshOrderDoc.exists ? freshOrderDoc.data() : orderDoc.data();

        // 🔔 Send notification to the new rider
        await sendAssignmentFCM(nextRider.riderId, sanitizedOrderId, orderData);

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
            await markManualAssignmentReminderHandled(orderId, {
                handledBy: newRider,
                handledByName: await resolveRiderName(newRider),
                handledAction: 'auto_assigned',
            });
            return null;
        }

        try {
            logger.log(`[${orderId}] 👮 Manual Assignment Detect: ${prevRider} -> ${newRider}`);

            await sendManualAssignmentFCM(newRider, orderId);
            await markManualAssignmentReminderHandled(orderId, {
                handledBy: firstNonEmpty(afterData.assignedBy, newRider),
                handledByName: firstNonEmpty(afterData.assignedByName, await resolveRiderName(newRider)),
                handledAction: 'assigned',
            });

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

exports.manualAssignmentReminderSweep = onSchedule(
    { schedule: "every 5 minutes", region: GCP_LOCATION },
    async () => {
        const nowMs = Date.now();
        const reminderCycle = Math.floor(nowMs / (5 * 60 * 1000));
        let scanned = 0;
        let reminded = 0;
        let skipped = 0;

        try {
            logger.log('🔔 Running manual assignment reminder sweep...');
            const statusSnap = await db.collection('Orders')
                .where('status', '==', STATUS.NEEDS_ASSIGNMENT)
                .limit(250)
                .get();
            const legacyStatusSnap = await db.collection('Orders')
                .where('orderStatus', '==', STATUS.NEEDS_ASSIGNMENT)
                .limit(250)
                .get();
            const docsById = new Map();
            for (const candidate of [...statusSnap.docs, ...legacyStatusSnap.docs]) {
                docsById.set(candidate.id, candidate);
            }
            const candidateDocs = [...docsById.values()];

            if (candidateDocs.length === 0) {
                logger.log('✅ No manual-assignment orders found');
                return;
            }

            let batch = db.batch();
            let writes = 0;
            const commitIfNeeded = async (force = false) => {
                if (writes === 0) return;
                if (!force && writes < 420) return;
                await batch.commit();
                batch = db.batch();
                writes = 0;
            };

            for (const doc of candidateDocs) {
                scanned++;
                const data = doc.data() || {};
                const orderId = doc.id;

                if (!await shouldManualAssignmentReminderStayActive(data)) {
                    if (numberOrZero(data.manualAssignmentReminderCount) > 0) {
                        await markManualAssignmentReminderHandled(orderId, {
                            handledBy: 'system',
                            handledByName: 'system',
                            handledAction: 'no_longer_pending',
                        });
                    }
                    skipped++;
                    continue;
                }

                if (numberOrZero(data.manualAssignmentReminderCycle) === reminderCycle) {
                    skipped++;
                    continue;
                }

                const branchIds = normalizeIdList(data.branchIds);
                const ageStartMs = manualAssignmentAgeStartMs(data) || nowMs;
                const ageMinutes = Math.max(0, Math.floor((nowMs - ageStartMs) / 60000));
                const previousCount = numberOrZero(data.manualAssignmentReminderCount);
                const reminderCount = previousCount + 1;
                const orderLabel = orderDisplayLabel(orderId, data);
                const customer = orderCustomerName(data);
                const phone = orderCustomerPhone(data);
                const notes = firstNonEmpty(
                    data.assignmentNotes,
                    data.autoAssignError,
                    data.autoAssignmentFailureReason,
                    'No rider assigned yet'
                );
                const severity = ageMinutes >= 30 ? 'critical' : 'warning';
                const bodyParts = [
                    `${orderLabel} has waited ${ageMinutes} min for rider assignment.`,
                    customer ? `Customer: ${customer}` : '',
                    phone ? `Phone: ${phone}` : '',
                    notes ? `Reason: ${notes}` : '',
                ].filter(Boolean);

                batch.update(doc.ref, {
                    manualAssignmentReminderCycle: reminderCycle,
                    manualAssignmentReminderCount: reminderCount,
                    lastManualAssignmentReminderAt: FieldValue.serverTimestamp(),
                    lastManualAssignmentReminderAtMs: nowMs,
                    manualAssignmentAgeMinutes: ageMinutes,
                    manualAssignmentReminderStatus: 'active',
                    manualAssignmentEnteredAt: data.manualAssignmentEnteredAt || data.lastAssignmentUpdate || data.timestamp || FieldValue.serverTimestamp(),
                });
                writes++;

                const notification = appNotificationPayload({
                    branchIds,
                    type: 'manual_assignment_required',
                    category: 'orders',
                    severity,
                    title: `Assign or cancel ${orderLabel}`,
                    body: bodyParts.join(' '),
                    entityType: 'order',
                    entityId: orderId,
                    routeKey: 'manual_assignment',
                    targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
                    targetPermissions: ['canManageManualAssignment', 'canManageOrders', 'canManagePOS'],
                    dedupeKey: manualAssignmentReminderDedupeKey(orderId),
                    metadata: {
                        orderId,
                        orderLabel,
                        branchIds,
                        customer,
                        phone,
                        assignmentAgeMinutes: ageMinutes,
                        reminderCycle,
                        reminderCount,
                        notes,
                        status: STATUS.NEEDS_ASSIGNMENT,
                    },
                });
                const notifRef = db.collection(APP_NOTIFICATIONS_COLLECTION)
                    .doc(safeNotificationDocId(notification.dedupeKey));
                batch.set(notifRef, {
                    ...notification,
                    readBy: [],
                    dismissedBy: [],
                    lastReminderAt: FieldValue.serverTimestamp(),
                    lastReminderAtMs: nowMs,
                });
                writes++;
                reminded++;
                await commitIfNeeded();
            }

            await commitIfNeeded(true);
            logger.log(`🔔 Manual assignment reminder sweep complete: scanned=${scanned}, reminded=${reminded}, skipped=${skipped}`);
        } catch (error) {
            logger.error('🔥 Error in manualAssignmentReminderSweep:', error);
        }
    }
);

exports.stalePosOrderReminderSweep = onSchedule(
    { schedule: "every 15 minutes", region: GCP_LOCATION },
    async () => {
        const nowMs = Date.now();
        const reminderCycle = Math.floor(nowMs / (15 * 60 * 1000));
        let scanned = 0;
        let reminded = 0;
        let skipped = 0;

        try {
            logger.log('🔔 Running stale POS/order-board reminder sweep...');
            const docsById = new Map();
            for (const statusChunk of chunkList(STALE_POS_ORDER_ACTIVE_STATUSES, 10)) {
                const statusSnap = await db.collection('Orders')
                    .where('status', 'in', statusChunk)
                    .limit(500)
                    .get();
                const legacyStatusSnap = await db.collection('Orders')
                    .where('orderStatus', 'in', statusChunk)
                    .limit(500)
                    .get();
                for (const candidate of [...statusSnap.docs, ...legacyStatusSnap.docs]) {
                    docsById.set(candidate.id, candidate);
                }
            }

            if (docsById.size === 0) {
                logger.log('✅ No active POS/order-board candidates found');
                return;
            }

            let batch = db.batch();
            let writes = 0;
            const commitIfNeeded = async (force = false) => {
                if (writes === 0) return;
                if (!force && writes < 420) return;
                await batch.commit();
                batch = db.batch();
                writes = 0;
            };

            for (const doc of docsById.values()) {
                scanned++;
                const data = doc.data() || {};
                const orderId = doc.id;
                if (!shouldStalePosOrderStayActive(data, nowMs)) {
                    if (data.staleOrder === true) {
                        await markStalePosOrderHandled(orderId, {
                            handledBy: 'system',
                            handledByName: 'system',
                            handledAction: 'no_longer_active',
                        });
                        batch.update(doc.ref, {
                            staleOrder: false,
                            staleResolvedAt: FieldValue.serverTimestamp(),
                            staleResolution: 'no_longer_active',
                            lastUpdated: FieldValue.serverTimestamp(),
                        });
                        writes++;
                    }
                    skipped++;
                    await commitIfNeeded();
                    continue;
                }

                if (numberOrZero(data.staleReminderCycle) === reminderCycle) {
                    skipped++;
                    continue;
                }

                const branchIds = orderBranchIds(data);
                const ageStartMs = stalePosOrderAgeStartMs(data) || nowMs;
                const ageMinutes = Math.max(0, Math.floor((nowMs - ageStartMs) / 60000));
                const severity = stalePosOrderSeverity(ageMinutes);
                const orderLabel = orderDisplayLabel(orderId, data);
                const customer = orderCustomerName(data);
                const phone = orderCustomerPhone(data);
                const source = normalizeOrderSource(data.source || data.Order_source || data.orderSource || data.platform || data.aggregatorSource);
                const type = normalizeOrderType(data.Order_type || data.orderType || data.type);
                const previousCount = numberOrZero(data.staleReminderCount);
                const reminderCount = previousCount + 1;
                const bodyParts = [
                    `${orderLabel} has been active for ${ageMinutes} min and needs manager review.`,
                    customer ? `Customer: ${customer}` : '',
                    phone ? `Phone: ${phone}` : '',
                    source ? `Source: ${source}` : '',
                    type && type !== 'unknown' ? `Type: ${type}` : '',
                ].filter(Boolean);

                const orderUpdates = {
                    staleOrder: true,
                    staleReason: severity === 'critical' ? 'active_order_over_24h' : 'active_order_over_2h',
                    staleAgeMinutes: ageMinutes,
                    staleSeverity: severity,
                    staleReminderCycle: reminderCycle,
                    staleReminderCount: reminderCount,
                    lastStaleReminderAt: FieldValue.serverTimestamp(),
                    lastStaleReminderAtMs: nowMs,
                    lastUpdated: FieldValue.serverTimestamp(),
                };
                if (!data.staleDetectedAt) orderUpdates.staleDetectedAt = FieldValue.serverTimestamp();
                if (!numberOrZero(data.staleDetectedAtMs)) orderUpdates.staleDetectedAtMs = nowMs;
                batch.update(doc.ref, orderUpdates);
                writes++;

                const notification = appNotificationPayload({
                    branchIds,
                    type: 'stale_pos_order',
                    category: 'orders',
                    severity,
                    title: `Resolve stale order ${orderLabel}`,
                    body: bodyParts.join(' '),
                    entityType: 'order',
                    entityId: orderId,
                    routeKey: 'pos',
                    targetRoles: ['super_admin', 'branch_admin', 'branch_manager', 'manager'],
                    targetPermissions: ['canManageOrders', 'canManagePOS'],
                    dedupeKey: stalePosOrderDedupeKey(orderId),
                    metadata: {
                        orderId,
                        orderLabel,
                        branchIds,
                        customer,
                        phone,
                        source,
                        orderType: type,
                        status: normalizeStatus(data.status || data.orderStatus || ''),
                        ageMinutes,
                        reminderCycle,
                        reminderCount,
                    },
                });
                const notifRef = db.collection(APP_NOTIFICATIONS_COLLECTION)
                    .doc(safeNotificationDocId(notification.dedupeKey));
                batch.set(notifRef, {
                    ...notification,
                    readBy: [],
                    dismissedBy: [],
                    lastReminderAt: FieldValue.serverTimestamp(),
                    lastReminderAtMs: nowMs,
                });
                writes++;
                reminded++;
                await commitIfNeeded();
            }

            await commitIfNeeded(true);
            logger.log(`🔔 Stale POS/order-board sweep complete: scanned=${scanned}, reminded=${reminded}, skipped=${skipped}`);
        } catch (error) {
            logger.error('🔥 Error in stalePosOrderReminderSweep:', error);
        }
    }
);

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

function isQrOrderClosedForSession(order) {
    const status = (order?.status || "").toString().toLowerCase();
    const paymentStatus = (order?.paymentStatus || order?.payment_status || "").toString().toLowerCase();
    if (["cancelled", "canceled", "void", "voided", "refunded", "failed", "rejected"].includes(status)) {
        return true;
    }
    if (["paid", "collected", "settled", "closed", "completed", "delivered"].includes(status)) {
        return true;
    }
    return ["paid", "collected", "settled"].includes(paymentStatus);
}

async function fetchQrSessionOrders(orderIds) {
    const uniqueIds = [...new Set((orderIds || []).map((id) => cleanQrText(id, 160)).filter(Boolean))];
    const orders = [];
    for (const orderId of uniqueIds) {
        const snap = await db.collection("Orders").doc(orderId).get();
        if (snap.exists) orders.push({ id: snap.id, ref: snap.ref, data: snap.data() || {} });
    }
    return orders;
}

async function resolveQrSessionRequestsInBatch(batch, sessionId, actor, resolution) {
    const serviceRequests = await db.collection('qr_service_requests')
        .where('sessionId', '==', sessionId)
        .where('status', 'in', ['pending', 'acknowledged'])
        .get();
    serviceRequests.forEach((doc) => {
        batch.update(doc.ref, {
            status: 'resolved',
            resolvedAt: FieldValue.serverTimestamp(),
            resolvedBy: actor,
            resolution,
            handledAt: FieldValue.serverTimestamp(),
            handledBy: actor,
            handledByName: actor,
            handledAction: resolution,
        });
    });
    return serviceRequests.size;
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

        if (!branchSnap.exists) {
            throw new HttpsError('not-found', 'Branch not found for this QR code.');
        }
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
    const data = request.data || {};
    const sessionId = cleanQrText(data.sessionId, 120);
    const type = cleanQrText(data.type, 40);
    const message = cleanQrText(data.message, 300);
    const validTypes = ['call_waiter', 'request_bill', 'report_issue'];

    if (!sessionId || !type || !validTypes.includes(type)) {
        throw new HttpsError('invalid-argument', 'Invalid request parameters');
    }

    try {
        // Fetch by session only, then filter in memory. This avoids composite-index
        // failures and lets us dedupe pending/acknowledged requests robustly.
        const existingRequests = await db.collection('qr_service_requests')
            .where('sessionId', '==', sessionId)
            .get();

        const nowMs = Date.now();
        const oneMinuteAgo = nowMs - 60000;
        let recentCount = 0;
        let existingActive = null;
        existingRequests.forEach(doc => {
            const d = doc.data() || {};
            if (d.type !== type) return;
            const status = (d.status || '').toString();
            if (['pending', 'acknowledged'].includes(status)) {
                existingActive = existingActive || { id: doc.id, ...d };
            }
            if ((d.createdAtMs || 0) > oneMinuteAgo) recentCount++;
        });

        if (existingActive) {
            logger.log(`[QR] Reused active ${type} request ${existingActive.id} for session ${sessionId}`);
            if (type === 'request_bill') {
                await db.collection('qr_sessions').doc(sessionId).update({
                    status: 'waiting_payment',
                    billRequestedAt: FieldValue.serverTimestamp(),
                    lastActivityAt: FieldValue.serverTimestamp(),
                }).catch((error) => {
                    logger.warn(`[QR] Could not refresh waiting_payment for duplicate bill request ${existingActive.id}`, error);
                });
            }
            return {
                requestId: existingActive.id,
                status: existingActive.status || 'pending',
                duplicate: true,
            };
        }

        if (recentCount >= 3) {
            logger.warn(`[QR] Rate limit hit for session ${sessionId}, type ${type}`);
            throw new HttpsError('resource-exhausted', 'Please wait before making another request');
        }

        const sessionRef = db.collection('qr_sessions').doc(sessionId);
        const requestRef = db.collection('qr_service_requests').doc();

        const result = await db.runTransaction(async (transaction) => {
            const sessionSnap = await transaction.get(sessionRef);
            if (!sessionSnap.exists) {
                throw new HttpsError('not-found', 'Session not found. Please refresh the QR page.');
            }

            const session = sessionSnap.data() || {};
            const sessionBranchId = primaryBranchId(session);
            if (!sessionBranchId) {
                throw new HttpsError('failed-precondition', 'This QR session is missing branch information. Please ask staff to refresh the QR code.');
            }

            const sessionStatus = (session.status || 'open').toString();
            if (sessionStatus === 'closed' || session.closedAt) {
                throw new HttpsError('failed-precondition', 'This QR session is already closed. Please ask staff for a new QR code.');
            }

            const tableId = cleanQrText(session.tableId, 120);
            if (!tableId) {
                throw new HttpsError('failed-precondition', 'This QR session is missing table information. Please ask staff to refresh the QR code.');
            }

            const cartItems = Array.isArray(session.cart?.items) ? session.cart.items : [];
            let orderIds = Array.isArray(session.orderIds)
                ? session.orderIds.map((id) => id?.toString()).filter(Boolean)
                : [];

            if (type === 'request_bill') {
                if (cartItems.length > 0) {
                    throw new HttpsError('failed-precondition', 'Please place or remove the items in your cart before requesting the bill.');
                }
                if (orderIds.length === 0) {
                    const branchSnap = await transaction.get(db.collection('Branch').doc(sessionBranchId));
                    const branchData = branchSnap.data() || {};
                    const tables = branchData.Tables || branchData.tables || {};
                    const tableData = tables && typeof tables === 'object' ? tables[tableId] || {} : {};
                    const currentOrderId = cleanQrText(tableData.currentOrderId, 120);
                    if (currentOrderId) orderIds = [currentOrderId];
                }
                if (orderIds.length === 0) {
                    throw new HttpsError('failed-precondition', 'Please place an order before requesting the bill.');
                }
            }

            const requestSnap = await transaction.get(
                db.collection('qr_service_requests').where('sessionId', '==', sessionId)
            );
            let activeRequest = null;
            let recentRequestCount = 0;
            requestSnap.forEach((doc) => {
                const d = doc.data() || {};
                if (d.type !== type) return;
                const status = (d.status || '').toString();
                if (['pending', 'acknowledged'].includes(status)) {
                    activeRequest = activeRequest || { id: doc.id, ...d };
                }
                if ((d.createdAtMs || 0) > oneMinuteAgo) recentRequestCount++;
            });
            if (activeRequest) {
                const sessionUpdate = {
                    branchIds: [sessionBranchId],
                    lastActivityAt: FieldValue.serverTimestamp(),
                    serviceRequestIds: FieldValue.arrayUnion(activeRequest.id),
                };
                if (orderIds.length > 0) {
                    sessionUpdate.orderIds = FieldValue.arrayUnion(...orderIds);
                }
                if (type === 'request_bill') {
                    sessionUpdate.status = 'waiting_payment';
                    sessionUpdate.billRequestedAt = FieldValue.serverTimestamp();
                }
                transaction.set(sessionRef, sessionUpdate, { merge: true });
                return {
                    requestId: activeRequest.id,
                    tableId,
                    branchId: sessionBranchId,
                    status: activeRequest.status || 'pending',
                    duplicate: true,
                };
            }
            if (recentRequestCount >= 3) {
                throw new HttpsError('resource-exhausted', 'Please wait before making another request');
            }

            const requestData = {
                sessionId,
                branchIds: [sessionBranchId],
                tableId,
                tableName: cleanQrText(session.tableName || tableId, 120),
                type,
                message,
                status: 'pending',
                createdAt: FieldValue.serverTimestamp(),
                createdAtMs: nowMs,
                acknowledgedAt: null,
                acknowledgedBy: null,
                resolvedAt: null,
                resolvedBy: null,
                resolution: null,
                handledAt: null,
                handledBy: null,
                handledByName: null,
                handledAction: null,
                orderIds,
                createdByUid: request.auth?.uid || '',
                deviceId: cleanQrText(data.deviceId, 120),
                requestDedupeKey: `${sessionId}_${type}`,
            };

            transaction.set(requestRef, requestData);

            const sessionUpdate = {
                branchIds: [sessionBranchId],
                lastActivityAt: FieldValue.serverTimestamp(),
                serviceRequestIds: FieldValue.arrayUnion(requestRef.id),
            };
            if (orderIds.length > 0) {
                sessionUpdate.orderIds = FieldValue.arrayUnion(...orderIds);
            }

            if (type === 'request_bill') {
                sessionUpdate.status = 'waiting_payment';
                sessionUpdate.billRequestedAt = FieldValue.serverTimestamp();
            }

            transaction.set(sessionRef, sessionUpdate, { merge: true });

            return {
                requestId: requestRef.id,
                tableId,
                branchId: sessionBranchId,
                status: 'pending',
            };
        });

        logger.log(`[QR] Service request ${type} created for table ${result.tableId}`);
        return result;
    } catch (err) {
        if (err instanceof HttpsError) throw err;
        logger.error('[QR] Fatal error in createServiceRequest:', {
            sessionId,
            type,
            message: err?.message,
            stack: err?.stack,
        });
        throw new HttpsError('unavailable', 'Could not send this request right now. Please try again.');
    }
});

/**
 * closeQrSession — Called by POS when payment is complete.
 * Input: { sessionId }
 */
exports.closeQrSession = onCall({ region: 'us-central1' }, async (request) => {
    // Anonymous QR customers may close only fully paid/cancelled sessions.
    // Authenticated staff/POS calls use the same safety checks before table cleanup.
    const sessionId = cleanQrText(request.data?.sessionId, 120);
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

    const tableId = cleanQrText(session.tableId, 120);
    if (!tableId) {
        throw new HttpsError('failed-precondition', 'Session is missing table information');
    }

    const orderIds = Array.isArray(session.orderIds)
        ? session.orderIds.map((id) => cleanQrText(id, 160)).filter(Boolean)
        : [];
    const orders = await fetchQrSessionOrders(orderIds);
    const hasOrders = orders.length > 0;
    const allOrdersClosed = !hasOrders || orders.every((order) => isQrOrderClosedForSession(order.data));
    if (!allOrdersClosed) {
        throw new HttpsError('failed-precondition', 'This QR session still has unpaid or active orders.');
    }

    const batch = db.batch();
    const actor = request.auth?.token?.email || request.auth?.uid || 'system';

    batch.update(sessionRef, {
        status: 'closed',
        closedAt: FieldValue.serverTimestamp(),
        lastActivityAt: FieldValue.serverTimestamp(),
        closedBy: actor,
    });

    // Reset table QR flags
    const tableUpdate = {
        [`Tables.${tableId}.qrSessionActive`]: false,
        [`Tables.${tableId}.qrSessionId`]: FieldValue.delete(),
    };
    if (hasOrders) {
        tableUpdate[`Tables.${tableId}.status`] = 'dirty';
        tableUpdate[`Tables.${tableId}.dirtyAt`] = FieldValue.serverTimestamp();
        tableUpdate[`Tables.${tableId}.currentOrderId`] = FieldValue.delete();
    }
    batch.update(db.collection('Branch').doc(sessionBranchId), tableUpdate);

    await resolveQrSessionRequestsInBatch(batch, sessionId, actor, 'session_closed');

    orders.forEach((order) => {
        batch.set(order.ref, {
            qrSessionClosedAt: FieldValue.serverTimestamp(),
            qrSessionClosedBy: actor,
        }, { merge: true });
    });

    await batch.commit();

    logger.log(`[QR] Session ${sessionId} closed for table ${tableId}`);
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

    const closeBatch = db.batch();
    const actor = request.auth.token.email || request.auth.uid;
    for (const doc of activeSessions.docs) {
        const session = doc.data() || {};
        closeBatch.update(doc.ref, {
            status: 'closed',
            closedAt: FieldValue.serverTimestamp(),
            lastActivityAt: FieldValue.serverTimestamp(),
            closedBy: actor,
            closeReason: 'token_rotated',
        });
        await resolveQrSessionRequestsInBatch(closeBatch, doc.id, actor, 'token_rotated');
        closeBatch.update(db.collection('Branch').doc(branchId), {
            [`Tables.${tableId}.qrSessionActive`]: false,
            [`Tables.${tableId}.qrSessionId`]: FieldValue.delete(),
            ...(session.orderIds && session.orderIds.length
                ? { [`Tables.${tableId}.status`]: 'dirty', [`Tables.${tableId}.dirtyAt`]: FieldValue.serverTimestamp() }
                : {}),
        });
    }
    if (!activeSessions.empty) await closeBatch.commit();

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
        generatedBy: actor,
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
            const tableId = cleanQrText(session.tableId, 120);
            if (!sessionBranchId) {
                continue;
            }
            // Only auto-close sessions with no orders
            if ((session.orderIds || []).length === 0) {
                batch.update(doc.ref, {
                    status: 'closed',
                    closedAt: FieldValue.serverTimestamp(),
                    closeReason: 'timeout_no_orders',
                    lastActivityAt: FieldValue.serverTimestamp(),
                });

                // Reset table QR flags
                if (tableId) {
                    const branchRef = db.collection('Branch').doc(sessionBranchId);
                    batch.update(branchRef, {
                        [`Tables.${tableId}.qrSessionActive`]: false,
                        [`Tables.${tableId}.qrSessionId`]: FieldValue.delete(),
                    });
                }
                await resolveQrSessionRequestsInBatch(batch, doc.id, 'system', 'session_timeout');
                count++;
            }
        }

        if (count > 0) {
            await batch.commit();
            logger.log(`[QR] Auto-closed ${count} stale sessions`);
        }
    }
);
