"use strict";

const { DateTime } = require("luxon");

const PROMO_TIMEZONE = "Asia/Qatar";
const AUDIT_IGNORED_FIELDS = new Set([
    "usageCount",
    "usage_count",
    "orderCount",
    "updatedAt",
    "lastUpdated",
    "lastUpdatedAt",
]);
const REVERSAL_ORDER_STATUSES = new Set([
    "cancelled",
    "canceled",
    "voided",
    "refunded",
    "rejected",
]);
const PROMOTION_PERMISSION_KEYS = [
    "canManagePromotions",
    "canManageCoupons",
    "canManageCustomerOutreach",
    "promotions",
    "coupons",
    "offers",
];

// ─────────────────────────────────────────────────────────────────────────────
// Pure Normalization & Validation Helpers
// ─────────────────────────────────────────────────────────────────────────────

function roundCurrency(value) {
    const num = Number(value);
    if (!Number.isFinite(num)) return 0;
    return Math.round(num * 100) / 100;
}

function toFiniteNumber(value, fallback = 0) {
    if (value === null || value === undefined || value === "") return fallback;
    const num = Number(value);
    return Number.isFinite(num) ? num : fallback;
}

function toDateOrNull(value) {
    if (value === null || value === undefined || value === "") return null;
    if (value instanceof Date) {
        return Number.isNaN(value.getTime()) ? null : value;
    }
    if (typeof value === "object") {
        if (typeof value.toDate === "function") {
            const d = value.toDate();
            return d instanceof Date && !Number.isNaN(d.getTime()) ? d : null;
        }
        const secs = value.seconds ?? value._seconds;
        if (typeof secs === "number" && Number.isFinite(secs)) {
            const nanos = value.nanoseconds ?? value._nanoseconds ?? 0;
            return new Date(secs * 1000 + Math.floor(nanos / 1e6));
        }
        return null;
    }
    if (typeof value === "number" && Number.isFinite(value)) {
        const d = new Date(value);
        return Number.isNaN(d.getTime()) ? null : d;
    }
    const d = new Date(value);
    return Number.isNaN(d.getTime()) ? null : d;
}

function normalizeIdArray(raw) {
    if (!Array.isArray(raw)) return [];
    const seen = new Set();
    const out = [];
    for (const entry of raw) {
        const s = String(entry ?? "").trim();
        if (s && !seen.has(s)) {
            seen.add(s);
            out.push(s);
        }
    }
    return out;
}

function normalizeChannel(raw) {
    const cleaned = String(raw || "").trim().toLowerCase().replace(/[\s-]+/g, "_");
    if (!cleaned) return "";
    if (["web", "app", "mobile", "mobile_app", "direct", "direct_app", "direct_web", "online"].includes(cleaned)) {
        return "direct_web";
    }
    if (["pos", "in_store", "instore", "pos_in_store", "dine_in", "takeaway", "counter"].includes(cleaned)) {
        return "pos";
    }
    return cleaned;
}

function normalizeChannelScope(raw) {
    if (!Array.isArray(raw)) return [];
    const seen = new Set();
    const out = [];
    for (const entry of raw) {
        const ch = normalizeChannel(entry);
        if (ch && !seen.has(ch)) {
            seen.add(ch);
            out.push(ch);
        }
    }
    return out;
}

function normalizeCouponType(rawType) {
    const cleaned = String(rawType || "").trim().toLowerCase();
    if (cleaned === "flat") return "fixed";
    if (cleaned === "percent") return "percentage";
    return cleaned;
}

function normalizeCouponDoc(raw = {}, id = "") {
    const src = raw && typeof raw === "object" ? raw : {};
    const code = String(src.code || id || "").trim().toUpperCase();
    const docId = String(id || src.id || code || "").trim();
    const type = normalizeCouponType(src.type);

    const rawValue = src.value !== undefined && src.value !== null ? src.value : src.discount;
    const rawMaxDiscount = src.max_discount !== undefined && src.max_discount !== null
        ? src.max_discount
        : src.maxDiscount;
    const rawMinSubtotal = src.min_subtotal !== undefined && src.min_subtotal !== null
        ? src.min_subtotal
        : src.minOrderValue;

    let active = false;
    if (typeof src.active === "boolean") {
        active = src.active;
    } else if (typeof src.isActive === "boolean") {
        active = src.isActive;
    }

    const maxUses = Math.max(0, Math.floor(toFiniteNumber(src.maxUses ?? src.max_uses, 0)));
    const usageCount = Math.max(0, Math.floor(toFiniteNumber(src.usageCount ?? src.usage_count, 0)));
    const maxUsesPerUser = Math.max(0, Math.floor(toFiniteNumber(src.maxUsesPerUser ?? src.max_uses_per_user, 0)));

    return {
        id: docId,
        code,
        type,
        value: toFiniteNumber(rawValue, 0),
        maxDiscount: Math.max(0, toFiniteNumber(rawMaxDiscount, 0)),
        minSubtotal: Math.max(0, toFiniteNumber(rawMinSubtotal, 0)),
        validFrom: toDateOrNull(src.valid_from ?? src.startDate),
        validUntil: toDateOrNull(src.valid_until ?? src.endDate),
        active,
        branchIds: normalizeIdArray(src.branchIds ?? src.branchids),
        channelScope: normalizeChannelScope(src.channelScope ?? src.channels),
        maxUses,
        usageCount,
        maxUsesPerUser,
        stackable: src.stackable === true || src.stackableWithPromoSales === true,
    };
}

function calculateCouponDiscount(couponOrRaw, subtotalInput) {
    const coupon = couponOrRaw && Object.prototype.hasOwnProperty.call(couponOrRaw, "minSubtotal")
        ? couponOrRaw
        : normalizeCouponDoc(couponOrRaw);
    const subtotal = Math.max(0, toFiniteNumber(subtotalInput, 0));
    if (subtotal <= 0 || !Number.isFinite(coupon.value) || coupon.value <= 0) {
        return 0;
    }

    let discount = 0;
    if (coupon.type === "percentage") {
        if (coupon.value > 100) return 0;
        discount = subtotal * (coupon.value / 100);
    } else if (coupon.type === "fixed") {
        discount = coupon.value;
    } else {
        return 0;
    }

    if (coupon.maxDiscount > 0 && discount > coupon.maxDiscount) {
        discount = coupon.maxDiscount;
    }
    if (discount > subtotal) {
        discount = subtotal;
    }
    return roundCurrency(Math.max(0, discount));
}

function evaluateCouponEligibility(couponOrRaw, context = {}) {
    const coupon = couponOrRaw && Object.prototype.hasOwnProperty.call(couponOrRaw, "minSubtotal")
        ? couponOrRaw
        : normalizeCouponDoc(couponOrRaw);

    const now = toDateOrNull(context.now) || new Date();
    const branchId = String(context.branchId || "").trim();
    const channel = normalizeChannel(context.channel || "");
    const subtotal = Math.max(0, toFiniteNumber(context.subtotal, 0));
    const userUsageCount = Math.max(0, Math.floor(toFiniteNumber(context.userUsageCount, 0)));
    const skipStartCheck = context.skipStartCheck === true;
    const skipMinSubtotal = context.skipMinSubtotal === true;
    const skipUsageLimits = context.skipUsageLimits === true;

    const fail = (reason, message) => ({ eligible: false, reason, message, coupon });

    if (!coupon.active) {
        return fail("inactive", "This coupon is currently inactive.");
    }
    if (coupon.type !== "fixed" && coupon.type !== "percentage") {
        return fail("invalid_type", `Unsupported coupon discount type: ${coupon.type || "unknown"}.`);
    }
    if (!Number.isFinite(coupon.value) || coupon.value <= 0) {
        return fail("invalid_value", "Coupon discount value must be greater than 0.");
    }
    if (coupon.type === "percentage" && coupon.value > 100) {
        return fail("invalid_value", "Percentage coupon discount cannot exceed 100%.");
    }
    if (!skipStartCheck && coupon.validFrom && now < coupon.validFrom) {
        return fail("not_started", "This coupon is not active yet.");
    }
    if (coupon.validUntil && now > coupon.validUntil) {
        return fail("expired", "This coupon has expired.");
    }
    if (branchId && coupon.branchIds.length > 0 && !coupon.branchIds.includes(branchId)) {
        return fail("branch_not_eligible", "This coupon is not valid for the selected branch.");
    }
    if (channel && coupon.channelScope.length > 0 && !coupon.channelScope.includes(channel)) {
        return fail("channel_not_eligible", `This coupon is not valid for channel "${channel}".`);
    }
    if (!skipMinSubtotal && coupon.minSubtotal > 0 && subtotal < coupon.minSubtotal) {
        return fail(
            "min_subtotal_not_met",
            `Minimum order subtotal of QAR ${coupon.minSubtotal.toFixed(2)} is required.`
        );
    }
    if (!skipUsageLimits && coupon.maxUses > 0 && coupon.usageCount >= coupon.maxUses) {
        return fail("max_uses_reached", "This coupon has reached its maximum usage limit.");
    }
    if (!skipUsageLimits && coupon.maxUsesPerUser > 0 && userUsageCount >= coupon.maxUsesPerUser) {
        return fail("user_limit_reached", "You have already used this coupon the maximum number of times.");
    }

    return { eligible: true, reason: null, message: null, coupon };
}

function evaluateComboAvailability(combo = {}, context = {}) {
    const src = combo && typeof combo === "object" ? combo : {};
    const now = toDateOrNull(context.now) || new Date();
    const timeZone = context.timeZone || PROMO_TIMEZONE;
    const branchId = String(context.branchId || "").trim();
    const quantity = Math.max(1, Math.floor(toFiniteNumber(context.quantity, 1)));
    const fail = (reason, message) => ({ available: false, reason, message });

    if (src.isActive !== true) {
        return fail("inactive", "Combo deal is inactive.");
    }
    if (src.hasUnavailableComponent === true) {
        return fail("component_unavailable", "One or more items in this combo are unavailable.");
    }

    const branchIds = normalizeIdArray(src.branchIds ?? src.branchids);
    if (branchId && branchIds.length > 0 && !branchIds.includes(branchId)) {
        return fail("branch_not_eligible", "Combo deal is not available at this branch.");
    }

    if (src.isLimitedTime === true) {
        const startDate = toDateOrNull(src.startDate);
        const endDate = toDateOrNull(src.endDate);
        if (startDate && now < startDate) {
            return fail("not_started", "Combo deal has not started yet.");
        }
        if (endDate && now > endDate) {
            return fail("expired", "Combo deal has expired.");
        }
    }

    const zonedNow = DateTime.fromJSDate(now, { zone: timeZone });
    if (Array.isArray(src.availableDays) && src.availableDays.length > 0) {
        const allowedDays = src.availableDays.map((d) => Number(d)).filter((d) => Number.isInteger(d));
        if (allowedDays.length > 0 && !allowedDays.includes(zonedNow.weekday)) {
            return fail("day_not_eligible", "Combo deal is not available today.");
        }
    }

    const hasStartHour = src.availableStartHour !== null && src.availableStartHour !== undefined;
    const hasEndHour = src.availableEndHour !== null && src.availableEndHour !== undefined;
    if (hasStartHour && hasEndHour) {
        const startHour = Number(src.availableStartHour);
        const endHour = Number(src.availableEndHour);
        if (Number.isFinite(startHour) && Number.isFinite(endHour)) {
            const hour = zonedNow.hour;
            const inWindow = startHour <= endHour
                ? (hour >= startHour && hour < endHour)
                : (hour >= startHour || hour < endHour);
            if (!inWindow) {
                return fail("outside_hours", "Combo deal is not available at this hour.");
            }
        }
    }

    const maxQty = Math.floor(toFiniteNumber(src.maxQuantityPerOrder, 0));
    if (maxQty > 0 && quantity > maxQty) {
        return fail("max_quantity_exceeded", `Combo quantity exceeds max allowed (${maxQty}).`);
    }

    return { available: true, reason: null, message: null };
}

function evaluatePromoSaleEligibility(promo = {}, context = {}) {
    const src = promo && typeof promo === "object" ? promo : {};
    const now = toDateOrNull(context.now) || new Date();
    const branchId = String(context.branchId || "").trim();
    const channel = normalizeChannel(context.channel || "");
    const subtotal = Math.max(0, toFiniteNumber(context.subtotal, 0));
    const fail = (reason, message) => ({ eligible: false, reason, message });

    if (src.isActive !== true) {
        return fail("inactive", "Promotional sale is inactive.");
    }
    const type = normalizeCouponType(src.discountType || src.type);
    const value = toFiniteNumber(src.discountValue ?? src.value, 0);
    if (type !== "fixed" && type !== "percentage") {
        return fail("invalid_type", `Unsupported promo discount type: ${type || "unknown"}.`);
    }
    if (!Number.isFinite(value) || value <= 0) {
        return fail("invalid_value", "Promo discount value must be greater than 0.");
    }
    if (type === "percentage" && value > 100) {
        return fail("invalid_value", "Percentage promo discount cannot exceed 100%.");
    }

    const startDate = toDateOrNull(src.startDate);
    const endDate = toDateOrNull(src.endDate);
    if (startDate && now < startDate) {
        return fail("not_started", "Promotional sale has not started yet.");
    }
    if (endDate && now > endDate) {
        return fail("expired", "Promotional sale has expired.");
    }

    const branchIds = normalizeIdArray(src.branchIds ?? src.branchids);
    if (branchId && branchIds.length > 0 && !branchIds.includes(branchId)) {
        return fail("branch_not_eligible", "Promotional sale is not valid at this branch.");
    }

    const channelScope = normalizeChannelScope(src.channelScope ?? src.channels);
    if (channel && channelScope.length > 0 && !channelScope.includes(channel)) {
        return fail("channel_not_eligible", `Promotional sale is not valid for channel "${channel}".`);
    }

    const minOrderValue = Math.max(0, toFiniteNumber(src.minOrderValue, 0));
    if (minOrderValue > 0 && subtotal < minOrderValue) {
        return fail("min_subtotal_not_met", `Minimum order value of QAR ${minOrderValue.toFixed(2)} is required.`);
    }

    return { eligible: true, reason: null, message: null };
}

function computePromoSaleDiscount(promo = {}, subtotalInput = 0) {
    const src = promo && typeof promo === "object" ? promo : {};
    return calculateCouponDiscount(
        {
            type: normalizeCouponType(src.discountType || src.type),
            value: toFiniteNumber(src.discountValue ?? src.value, 0),
            maxDiscount: Math.max(0, toFiniteNumber(src.maxDiscountCap ?? src.maxDiscount, 0)),
            minSubtotal: Math.max(0, toFiniteNumber(src.minOrderValue, 0)),
        },
        subtotalInput
    );
}

function serializeValueForDiff(value) {
    if (value === undefined) return undefined;
    if (value === null) return null;
    const d = toDateOrNull(value);
    if (d && (value instanceof Date || typeof value?.toDate === "function" || typeof value?.seconds === "number" || typeof value?._seconds === "number")) {
        return d.toISOString();
    }
    if (Array.isArray(value)) {
        return value.map(serializeValueForDiff);
    }
    if (typeof value === "object") {
        const out = {};
        for (const k of Object.keys(value).sort()) {
            out[k] = serializeValueForDiff(value[k]);
        }
        return out;
    }
    return value;
}

function buildAuditDiff(before, after, ignoreFields = AUDIT_IGNORED_FIELDS) {
    const ignored = ignoreFields instanceof Set ? ignoreFields : new Set(ignoreFields || []);
    const bObj = before && typeof before === "object" ? before : null;
    const aObj = after && typeof after === "object" ? after : null;

    if (!bObj && !aObj) return null;
    if (!bObj && aObj) {
        return {
            actionType: "created",
            changedFields: Object.keys(aObj).filter((k) => !ignored.has(k)).sort(),
            before: null,
            after: serializeValueForDiff(aObj),
        };
    }
    if (bObj && !aObj) {
        return {
            actionType: "deleted",
            changedFields: Object.keys(bObj).filter((k) => !ignored.has(k)).sort(),
            before: serializeValueForDiff(bObj),
            after: null,
        };
    }

    const keys = new Set([...Object.keys(bObj), ...Object.keys(aObj)]);
    const changedFields = [];
    const diffBefore = {};
    const diffAfter = {};

    for (const key of [...keys].sort()) {
        if (ignored.has(key)) continue;
        const bVal = serializeValueForDiff(bObj[key]);
        const aVal = serializeValueForDiff(aObj[key]);
        if (JSON.stringify(bVal) !== JSON.stringify(aVal)) {
            changedFields.push(key);
            diffBefore[key] = bVal === undefined ? null : bVal;
            diffAfter[key] = aVal === undefined ? null : aVal;
        }
    }

    if (changedFields.length === 0) return null;
    return {
        actionType: "updated",
        changedFields,
        before: diffBefore,
        after: diffAfter,
    };
}

function isMenuItemUnavailable(data) {
    if (!data || typeof data !== "object") return true;
    if (data.isActive === false || data.active === false) return true;
    if (data.isAvailable === false) return true;
    if (data.manually86d === true || data.is86d === true || data.outOfStock === true) return true;
    if (String(data.status || "").trim().toLowerCase() === "inactive") return true;
    return false;
}

function extractOrderComboCounts(items = []) {
    const counts = new Map();
    if (!Array.isArray(items)) return counts;
    for (const item of items) {
        if (!item || typeof item !== "object") continue;
        const isCombo = item.isCombo === true || Boolean(item.comboId);
        if (!isCombo) continue;
        const comboId = String(item.comboId || item.itemId || item.id || "").trim();
        if (!comboId) continue;
        const qty = Math.max(1, Math.floor(toFiniteNumber(item.quantity ?? item.qty, 1)));
        counts.set(comboId, (counts.get(comboId) || 0) + qty);
    }
    return counts;
}

function isReversalOrderStatus(status) {
    return REVERSAL_ORDER_STATUSES.has(String(status || "").trim().toLowerCase());
}

// ─────────────────────────────────────────────────────────────────────────────
// Rate Limiter (bounded in-memory sliding window for validateCouponCode)
// ─────────────────────────────────────────────────────────────────────────────

const _rateBuckets = new Map();
const RATE_WINDOW_MS = 60 * 1000;
const RATE_MAX_REQUESTS = 30;
const RATE_MAX_KEYS = 2000;

function checkRateLimit(key, nowMs = Date.now(), maxReq = RATE_MAX_REQUESTS, windowMs = RATE_WINDOW_MS) {
    const bucketKey = String(key || "anon");
    const cutoff = nowMs - windowMs;
    const recent = (_rateBuckets.get(bucketKey) || []).filter((ts) => ts > cutoff);
    if (recent.length >= maxReq) {
        _rateBuckets.set(bucketKey, recent);
        return false;
    }
    recent.push(nowMs);
    if (!_rateBuckets.has(bucketKey) && _rateBuckets.size >= RATE_MAX_KEYS) {
        const oldestKey = _rateBuckets.keys().next().value;
        _rateBuckets.delete(oldestKey);
    }
    _rateBuckets.set(bucketKey, recent);
    return true;
}

// ─────────────────────────────────────────────────────────────────────────────
// Firestore Helpers
// ─────────────────────────────────────────────────────────────────────────────

async function lookupCouponRef(db, couponIdOrCode) {
    const raw = String(couponIdOrCode || "").trim();
    if (!raw) return null;

    const directRef = db.collection("coupons").doc(raw);
    const directSnap = await directRef.get();
    if (directSnap.exists) return directSnap;

    const upper = raw.toUpperCase();
    if (upper !== raw) {
        const upperSnap = await db.collection("coupons").doc(upper).get();
        if (upperSnap.exists) return upperSnap;
    }

    const byCode = await db.collection("coupons").where("code", "==", upper).limit(1).get();
    if (!byCode.empty) return byCode.docs[0];
    return null;
}

async function countUserCouponRedemptions(db, couponDocId, userId) {
    if (!couponDocId || !userId) return 0;
    const snap = await db.collection("coupons").doc(couponDocId)
        .collection("redemptions")
        .where("userId", "==", String(userId))
        .where("status", "==", "redeemed")
        .limit(50)
        .get();
    return snap.size;
}

async function applyOrderPromoAccounting({ db, FieldValue, logger, orderRef, orderId, orderData }) {
    if (!orderData || typeof orderData !== "object") return { action: "skipped", reason: "no_data" };

    const status = String(orderData.status || "").trim().toLowerCase();
    const isCancelled = isReversalOrderStatus(status);
    const couponCandidate = String(orderData.couponId || orderData.couponCode || "").trim();
    const comboCounts = extractOrderComboCounts(orderData.items);

    // ── Reverse previously applied promo counters when order is cancelled/voided/refunded ──
    if (isCancelled) {
        if (orderData.promoCountersApplied !== true || orderData.promoCountersReversed === true) {
            return { action: "skipped", reason: "nothing_to_reverse" };
        }

        const couponDocId = String(orderData.promoCouponDocId || "").trim();
        const storedComboCounts = orderData.promoComboCounts && typeof orderData.promoComboCounts === "object"
            ? orderData.promoComboCounts
            : Object.fromEntries(comboCounts);

        await db.runTransaction(async (tx) => {
            const latestOrder = await tx.get(orderRef);
            if (!latestOrder.exists) return;
            const latest = latestOrder.data() || {};
            if (latest.promoCountersApplied !== true || latest.promoCountersReversed === true) return;

            if (couponDocId) {
                const couponRef = db.collection("coupons").doc(couponDocId);
                const redemptionRef = couponRef.collection("redemptions").doc(orderId);
                const [couponSnap, redemptionSnap] = await Promise.all([
                    tx.get(couponRef),
                    tx.get(redemptionRef),
                ]);
                if (redemptionSnap.exists && redemptionSnap.data()?.status === "redeemed") {
                    tx.update(redemptionRef, {
                        status: "reversed",
                        reversedAt: FieldValue.serverTimestamp(),
                        reversalReason: status,
                    });
                    if (couponSnap.exists) {
                        const current = Math.max(0, Math.floor(toFiniteNumber(couponSnap.data()?.usageCount, 0)));
                        tx.update(couponRef, { usageCount: Math.max(0, current - 1) });
                    }
                }
            }

            const comboEntries = Object.entries(storedComboCounts)
                .map(([cId, qty]) => [String(cId).trim(), Math.max(0, Math.floor(toFiniteNumber(qty, 0)))])
                .filter(([cId, qty]) => cId && qty > 0);
            if (comboEntries.length > 0) {
                const comboRefs = comboEntries.map(([cId]) => db.collection("combos").doc(cId));
                const comboSnaps = await Promise.all(comboRefs.map((r) => tx.get(r)));
                comboEntries.forEach(([, qty], idx) => {
                    const snap = comboSnaps[idx];
                    if (!snap.exists) return;
                    const current = Math.max(0, Math.floor(toFiniteNumber(snap.data()?.orderCount, 0)));
                    tx.update(comboRefs[idx], { orderCount: Math.max(0, current - qty) });
                });
            }

            tx.update(orderRef, {
                promoCountersReversed: true,
                promoCountersReversedAt: FieldValue.serverTimestamp(),
                promoReversalReason: status,
            });
        });

        logger.info(`[PromotionsAccounting] Reversed promo counters for order ${orderId} (${status})`);
        return { action: "reversed" };
    }

    // ── Apply promo counters once for qualifying orders ──
    if (orderData.promoCountersApplied === true) {
        return { action: "skipped", reason: "already_applied" };
    }
    if (!couponCandidate && comboCounts.size === 0) {
        return { action: "skipped", reason: "no_promotions" };
    }

    // Pre-resolve coupon doc outside transaction (supports docId OR uppercase code query)
    let resolvedCouponId = "";
    if (couponCandidate && orderData.pricingIntegrityCouponValid !== false) {
        const couponSnap = await lookupCouponRef(db, couponCandidate);
        if (couponSnap) resolvedCouponId = couponSnap.id;
    }

    if (!resolvedCouponId && comboCounts.size === 0) {
        return { action: "skipped", reason: "no_matching_docs" };
    }

    await db.runTransaction(async (tx) => {
        const latestOrder = await tx.get(orderRef);
        if (!latestOrder.exists) return;
        const latest = latestOrder.data() || {};
        if (latest.promoCountersApplied === true) return;
        if (isReversalOrderStatus(latest.status)) return;

        let appliedCouponId = null;
        if (resolvedCouponId && latest.pricingIntegrityCouponValid !== false) {
            const couponRef = db.collection("coupons").doc(resolvedCouponId);
            const redemptionRef = couponRef.collection("redemptions").doc(orderId);
            const [couponSnap, redemptionSnap] = await Promise.all([
                tx.get(couponRef),
                tx.get(redemptionRef),
            ]);
            if (couponSnap.exists && (!redemptionSnap.exists || redemptionSnap.data()?.status !== "redeemed")) {
                const cData = couponSnap.data() || {};
                const normalized = normalizeCouponDoc(cData, couponSnap.id);
                tx.set(redemptionRef, {
                    orderId,
                    userId: latest.userId || latest.customerId || null,
                    code: normalized.code,
                    discountAmount: toFiniteNumber(latest.couponDiscount ?? latest.discountAmount, 0),
                    status: "redeemed",
                    redeemedAt: FieldValue.serverTimestamp(),
                });
                tx.update(couponRef, { usageCount: FieldValue.increment(1) });
                appliedCouponId = couponSnap.id;
            }
        }

        const appliedComboCounts = {};
        const comboEntries = [...comboCounts.entries()];
        if (comboEntries.length > 0) {
            const comboRefs = comboEntries.map(([cId]) => db.collection("combos").doc(cId));
            const comboSnaps = await Promise.all(comboRefs.map((r) => tx.get(r)));
            comboEntries.forEach(([cId, qty], idx) => {
                if (!comboSnaps[idx].exists) return;
                tx.update(comboRefs[idx], { orderCount: FieldValue.increment(qty) });
                appliedComboCounts[cId] = qty;
            });
        }

        tx.update(orderRef, {
            promoCountersApplied: true,
            promoCountersAppliedAt: FieldValue.serverTimestamp(),
            promoCouponDocId: appliedCouponId,
            promoComboCounts: appliedComboCounts,
        });
    });

    logger.info(`[PromotionsAccounting] Applied promo counters for order ${orderId}`);
    return { action: "applied" };
}

async function commitBatchedUpdates(db, updates, chunkSize = 400) {
    let committed = 0;
    for (let i = 0; i < updates.length; i += chunkSize) {
        const slice = updates.slice(i, i + chunkSize);
        const batch = db.batch();
        for (const u of slice) {
            batch.update(u.ref, u.data);
        }
        await batch.commit();
        committed += slice.length;
    }
    return committed;
}

// ─────────────────────────────────────────────────────────────────────────────
// Cloud Function Registration
// ─────────────────────────────────────────────────────────────────────────────

function registerPromotionsBackendFunctions(exports, deps) {
    const {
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
    } = deps;

    // 1. Safe Coupon Validation Callable (customer/kiosk/staff)
    exports.validateCouponCode = onCall(
        { region: GCP_LOCATION },
        async (request) => {
            const callerKey = request.auth?.uid ||
                request.rawRequest?.ip ||
                request.rawRequest?.headers?.["x-forwarded-for"] ||
                "anon";
            if (!checkRateLimit(callerKey)) {
                throw new HttpsError("resource-exhausted", "Too many coupon validation attempts. Please try again shortly.");
            }

            const rawCode = String(request.data?.code || "").trim().toUpperCase();
            if (!rawCode || rawCode.length > 64) {
                throw new HttpsError("invalid-argument", "A valid coupon code is required.");
            }

            const branchId = String(request.data?.branchId || "").trim();
            const channel = normalizeChannel(request.data?.channel || "direct_web");
            const subtotal = Math.max(0, toFiniteNumber(request.data?.subtotal, 0));

            const couponSnap = await lookupCouponRef(db, rawCode);
            if (!couponSnap) {
                return {
                    valid: false,
                    code: rawCode,
                    type: null,
                    value: 0,
                    maxDiscount: 0,
                    estimatedDiscount: 0,
                    reason: "not_found",
                    message: "Coupon code not found.",
                };
            }

            const normalized = normalizeCouponDoc(couponSnap.data() || {}, couponSnap.id);
            let userUsageCount = 0;
            if (request.auth?.uid && normalized.maxUsesPerUser > 0) {
                userUsageCount = await countUserCouponRedemptions(db, couponSnap.id, request.auth.uid);
            }

            const eligibility = evaluateCouponEligibility(normalized, {
                now: new Date(),
                branchId,
                channel,
                subtotal,
                userUsageCount,
            });
            const estimatedDiscount = eligibility.eligible
                ? calculateCouponDiscount(normalized, subtotal)
                : 0;

            return {
                valid: eligibility.eligible,
                code: normalized.code,
                type: normalized.type,
                value: normalized.value,
                maxDiscount: normalized.maxDiscount,
                estimatedDiscount,
                reason: eligibility.reason,
                message: eligibility.message,
            };
        }
    );

    // 2. Immutable Promotion Audit Triggers
    async function writePromoAudit(entityType, entityId, event) {
        const before = event.data?.before?.exists ? event.data.before.data() : null;
        const after = event.data?.after?.exists ? event.data.after.data() : null;
        const diff = buildAuditDiff(before, after);
        if (!diff) return null;

        const docId = event.id ? `promo_${entityType}_${event.id}` : undefined;
        const actor = after?.lastUpdatedBy || after?.updatedBy || before?.lastUpdatedBy || "system_or_client";
        const payload = {
            module: "promotions",
            entityType,
            entityId,
            action: `promo_${entityType}_${diff.actionType}`,
            changedFields: diff.changedFields,
            before: diff.before,
            after: diff.after,
            actor,
            source: "cloud_function_trigger",
            eventId: event.id || null,
            timestamp: FieldValue.serverTimestamp(),
        };

        if (docId) {
            await db.collection("audit_logs").doc(docId).set(payload, { merge: false });
        } else {
            await db.collection("audit_logs").add(payload);
        }
        return null;
    }

    exports.onCouponWritten = onDocumentWritten(
        { document: "coupons/{couponId}", region: FIRESTORE_TRIGGER_REGION },
        async (event) => writePromoAudit("coupon", event.params.couponId, event)
    );

    exports.onComboWritten = onDocumentWritten(
        { document: "combos/{comboId}", region: FIRESTORE_TRIGGER_REGION },
        async (event) => writePromoAudit("combo", event.params.comboId, event)
    );

    exports.onPromoSaleWritten = onDocumentWritten(
        { document: "promoSales/{saleId}", region: FIRESTORE_TRIGGER_REGION },
        async (event) => writePromoAudit("promo_sale", event.params.saleId, event)
    );

    // 3. Atomic Redemption & Combo orderCount Accounting Triggers
    exports.onOrderPromoAccountingCreated = onDocumentCreated(
        { document: "Orders/{orderId}", region: FIRESTORE_TRIGGER_REGION },
        async (event) => {
            const snap = event.data;
            if (!snap) return null;
            return applyOrderPromoAccounting({
                db,
                FieldValue,
                logger,
                orderRef: snap.ref,
                orderId: event.params.orderId,
                orderData: snap.data() || {},
            });
        }
    );

    exports.onOrderPromoAccountingUpdated = onDocumentUpdated(
        { document: "Orders/{orderId}", region: FIRESTORE_TRIGGER_REGION },
        async (event) => {
            const before = event.data?.before?.data() || {};
            const afterSnap = event.data?.after;
            if (!afterSnap) return null;
            const after = afterSnap.data() || {};

            const statusChanged = String(before.status || "").toLowerCase() !== String(after.status || "").toLowerCase();
            const needsApply = after.promoCountersApplied !== true &&
                (Boolean(after.couponId || after.couponCode) || extractOrderComboCounts(after.items).size > 0);
            const needsReverse = isReversalOrderStatus(after.status) &&
                after.promoCountersApplied === true &&
                after.promoCountersReversed !== true;

            if (!statusChanged && !needsApply && !needsReverse) {
                return null;
            }
            if (after.promoCountersApplied === true && !needsReverse) {
                return null;
            }

            return applyOrderPromoAccounting({
                db,
                FieldValue,
                logger,
                orderRef: afterSnap.ref,
                orderId: event.params.orderId,
                orderData: after,
            });
        }
    );

    // 4. Menu Item -> Combo Component Availability Cascade
    exports.onMenuItemPromoCascade = onDocumentWritten(
        { document: "menu_items/{itemId}", region: FIRESTORE_TRIGGER_REGION },
        async (event) => {
            const itemId = event.params.itemId;
            const before = event.data?.before?.exists ? event.data.before.data() : null;
            const after = event.data?.after?.exists ? event.data.after.data() : null;

            const wasUnavailable = isMenuItemUnavailable(before);
            const isUnavailable = isMenuItemUnavailable(after);

            // Early exit when availability state did not change (ignores price/name/description edits)
            if (before && after && wasUnavailable === isUnavailable) {
                return null;
            }

            const combosSnap = await db.collection("combos")
                .where("itemIds", "array-contains", itemId)
                .limit(100)
                .get();
            if (combosSnap.empty) return null;

            const updates = [];
            for (const doc of combosSnap.docs) {
                const combo = doc.data() || {};
                const currentUnavailable = new Set(normalizeIdArray(combo.unavailableItemIds));

                if (isUnavailable) {
                    const alreadyFlagged = combo.hasUnavailableComponent === true && currentUnavailable.has(itemId);
                    if (alreadyFlagged) continue;
                    currentUnavailable.add(itemId);
                    updates.push({
                        ref: doc.ref,
                        data: {
                            hasUnavailableComponent: true,
                            unavailableItemIds: [...currentUnavailable].sort(),
                            componentAvailabilityUpdatedAt: FieldValue.serverTimestamp(),
                        },
                    });
                } else {
                    if (!currentUnavailable.has(itemId) && combo.hasUnavailableComponent !== true) continue;
                    currentUnavailable.delete(itemId);

                    // Verify any remaining combo components aren't also unavailable
                    let nextUnavailableList = [...currentUnavailable];
                    if (nextUnavailableList.length === 0) {
                        const otherIds = normalizeIdArray(combo.itemIds).filter((id) => id !== itemId);
                        if (otherIds.length > 0) {
                            const otherSnaps = await Promise.all(
                                otherIds.slice(0, 30).map((id) => db.collection("menu_items").doc(id).get())
                            );
                            nextUnavailableList = otherSnaps
                                .filter((s) => !s.exists || isMenuItemUnavailable(s.data()))
                                .map((s) => s.id);
                        }
                    }

                    const nextFlag = nextUnavailableList.length > 0;
                    const sortedNext = nextUnavailableList.sort();
                    const prevSorted = normalizeIdArray(combo.unavailableItemIds).sort();
                    if (
                        combo.hasUnavailableComponent === nextFlag &&
                        JSON.stringify(prevSorted) === JSON.stringify(sortedNext)
                    ) {
                        continue;
                    }

                    updates.push({
                        ref: doc.ref,
                        data: {
                            hasUnavailableComponent: nextFlag,
                            unavailableItemIds: sortedNext,
                            componentAvailabilityUpdatedAt: FieldValue.serverTimestamp(),
                        },
                    });
                }
            }

            if (updates.length > 0) {
                await commitBatchedUpdates(db, updates);
                logger.info(`[ComboCascade] Updated ${updates.length} combos for menu item ${itemId} (unavailable=${isUnavailable})`);
            }
            return null;
        }
    );

    // 5. Hourly Scheduled Expiry Sweep (Asia/Qatar)
    exports.expirePromotionsSweep = onSchedule(
        { schedule: "0 * * * *", timeZone: PROMO_TIMEZONE, region: GCP_LOCATION },
        async () => {
            const now = new Date();
            const updates = [];

            const [combosSnap, promoSalesSnap, couponsSnap] = await Promise.all([
                db.collection("combos").where("endDate", "<", now).limit(400).get(),
                db.collection("promoSales").where("endDate", "<", now).limit(400).get(),
                db.collection("coupons").where("valid_until", "<", now).limit(400).get(),
            ]);

            combosSnap.forEach((doc) => {
                const d = doc.data() || {};
                if (d.isActive === true && d.isLimitedTime === true) {
                    updates.push({
                        ref: doc.ref,
                        data: {
                            isActive: false,
                            expiredBySweep: true,
                            expiredAt: FieldValue.serverTimestamp(),
                        },
                    });
                }
            });

            promoSalesSnap.forEach((doc) => {
                const d = doc.data() || {};
                if (d.isActive === true) {
                    updates.push({
                        ref: doc.ref,
                        data: {
                            isActive: false,
                            expiredBySweep: true,
                            expiredAt: FieldValue.serverTimestamp(),
                        },
                    });
                }
            });

            couponsSnap.forEach((doc) => {
                const d = doc.data() || {};
                if (d.active === true) {
                    updates.push({
                        ref: doc.ref,
                        data: {
                            active: false,
                            expiredBySweep: true,
                            expiredAt: FieldValue.serverTimestamp(),
                        },
                    });
                }
            });

            if (updates.length > 0) {
                const total = await commitBatchedUpdates(db, updates);
                logger.info(`[ExpirePromotionsSweep] Deactivated ${total} expired promotion documents.`);
            }
            return null;
        }
    );
}

module.exports = {
    PROMO_TIMEZONE,
    PROMOTION_PERMISSION_KEYS,
    REVERSAL_ORDER_STATUSES,
    roundCurrency,
    toDateOrNull,
    normalizeChannel,
    normalizeChannelScope,
    normalizeCouponType,
    normalizeCouponDoc,
    calculateCouponDiscount,
    evaluateCouponEligibility,
    evaluateComboAvailability,
    evaluatePromoSaleEligibility,
    computePromoSaleDiscount,
    buildAuditDiff,
    isMenuItemUnavailable,
    extractOrderComboCounts,
    isReversalOrderStatus,
    checkRateLimit,
    lookupCouponRef,
    countUserCouponRedemptions,
    applyOrderPromoAccounting,
    registerPromotionsBackendFunctions,
};
