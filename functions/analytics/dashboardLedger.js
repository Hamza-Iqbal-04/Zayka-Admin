const { onCall, HttpsError } = require("firebase-functions/v2/https");
const { onDocumentWritten } = require("firebase-functions/v2/firestore");
const { getFirestore, FieldValue } = require("firebase-admin/firestore");
const { logger } = require("firebase-functions");
const { DateTime } = require("luxon");

const admin = require("firebase-admin");
if (!admin.apps.length) {
    admin.initializeApp();
}
const db = getFirestore();
const FIRESTORE_TRIGGER_REGION = process.env.FIRESTORE_REGION || 'me-central1';

function normalizeStatus(status) {
    return (status || '').toString().toLowerCase().trim().replace(/-/g, '_').replace(/ /g, '_');
}

function normalizeOrderType(orderType) {
    if (!orderType || typeof orderType !== 'string') return 'unknown';
    const cleaned = orderType.toLowerCase().trim().replace(/-/g, '_').replace(/ /g, '_');
    if (['dinein', 'dine_in', 'dine', 'dine_in_order', 'dineinorder'].includes(cleaned)) return 'dine_in';
    if (['pickup', 'pick_up', 'pickup_order', 'pickuporder'].includes(cleaned)) return 'pickup';
    if (['takeaway', 'take_away', 'takeaway_order', 'takeawayorder'].includes(cleaned)) return 'takeaway';
    if (['delivery', 'deliver', 'delivery_order', 'deliveryorder'].includes(cleaned)) return 'delivery';
    return 'unknown';
}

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

const AGGREGATOR_SOURCES = new Set(['snoonu', 'talabat', 'rafeeq', 'rafeq', 'keeta', 'keta']);

function isAggregatorOrder(data) {
    if (!data) return false;
    if (data.isAggregatorOrder === true) return true;
    if (data.aggregatorSource || data.aggregatorId || data.aggregatorName) return true;
    const source = normalizeOrderSource(data.source || data.Order_source || data.orderSource || data.platform || data.channel);
    if (!source || ['pos', 'app', 'website', 'qr_table', 'whatsapp'].includes(source)) {
        return false;
    }
    return AGGREGATOR_SOURCES.has(source);
}

function isBillable(order) {
    if (!order) return false;
    const status = normalizeStatus(order.status || order.orderStatus);
    const billable = new Set([
        'delivered', 'paid', 'completed', 'collected', 'done', 'served', 'settled', 'closed',
        'pickedup', 'picked_up'
    ]);
    if (billable.has(status)) return true;
    if (order.isExchange === true && status === 'preparing') return true;
    return false;
}

function isCancelledOrRefunded(order) {
    if (!order) return false;
    const status = normalizeStatus(order.status || order.orderStatus);
    return ['cancelled', 'canceled', 'refunded', 'voided', 'rejected'].includes(status);
}

function isActive(order) {
    if (!order) return false;
    const status = normalizeStatus(order.status || order.orderStatus);
    const inactive = new Set(['cancelled', 'canceled', 'refunded', 'voided', 'rejected', 'paid', 'collected', 'completed', 'delivered', 'closed']);
    return !inactive.has(status);
}

function isDelivered(order) {
    if (!order) return false;
    const status = normalizeStatus(order.status || order.orderStatus);
    const delivered = new Set(['delivered', 'completed', 'paid', 'collected', 'closed', 'settled']);
    return delivered.has(status);
}

function parseOrderDate(data) {
    if (!data) return null;
    const val = data.timestamp || data.createdAt || data.orderDate;
    if (!val) return null;
    if (val.toDate && typeof val.toDate === 'function') return val.toDate();
    if (val instanceof Date) return val;
    if (typeof val === 'number') return new Date(val);
    if (typeof val === 'string') {
        const d = new Date(val);
        return isNaN(d.getTime()) ? null : d;
    }
    return null;
}

function getQatarOperatingDayStr(dateObj) {
    if (!dateObj) return DateTime.now().setZone('Asia/Qatar').toISODate();
    const dt = DateTime.fromJSDate(dateObj, { zone: 'Asia/Qatar' });
    if (dt.hour < 6) {
        return dt.minus({ days: 1 }).toISODate();
    }
    return dt.toISODate();
}

function getQatarWindowForDateStr(dateStr) {
    const start = DateTime.fromISO(dateStr, { zone: 'Asia/Qatar' }).set({ hour: 6, minute: 0, second: 0, millisecond: 0 });
    const end = start.plus({ days: 1 });
    return { start: start.toJSDate(), end: end.toJSDate() };
}

function calculateStatsFromOrders(orders, nowQatarMs) {
    let totalRevenue = 0;
    let orderCount = 0;
    let activeOrders = 0;
    let deliveredOrders = 0;
    let delayedOrders = 0;
    let takeawayOrders = 0;
    let walkInOrders = 0;
    let onlineOrders = 0;

    const quantities = {};
    const hourlyMap = {};
    for (let i = 0; i < 24; i++) {
        const hour = String(i).padStart(2, '0');
        hourlyMap[hour] = { hour, revenue: 0, orderCount: 0 };
    }

    let aggTotalOrders = 0;
    let aggActiveOrders = 0;
    let aggDeliveredOrders = 0;
    let aggGrossSales = 0;
    let aggDeductions = 0;

    for (const order of orders) {
        // Critical: Exclude cancelled and refunded orders from all analytical totals
        if (isCancelledOrRefunded(order)) {
            continue;
        }

        const amount = Number(
            order.totalAmount || order.grandTotal || order.finalTotal || order.amount || order.total
        ) || 0;
        const dateObj = parseOrderDate(order);

        orderCount++;

        if (isActive(order)) {
            activeOrders++;
            if (dateObj) {
                const diffMins = (nowQatarMs - dateObj.getTime()) / (1000 * 60);
                if (diffMins >= 30) delayedOrders++;
            }
        }

        if (isDelivered(order)) {
            deliveredOrders++;
        }

        if (isBillable(order)) {
            totalRevenue += amount;
            if (dateObj) {
                const dt = DateTime.fromJSDate(dateObj, { zone: 'Asia/Qatar' });
                const hour = String(dt.hour).padStart(2, '0');
                if (hourlyMap[hour]) {
                    hourlyMap[hour].revenue += amount;
                    hourlyMap[hour].orderCount += 1;
                }
            }
        }

        const type = normalizeOrderType(order.Order_type || order.orderType);
        const isAgg = isAggregatorOrder(order);
        const source = normalizeOrderSource(order.orderSource || order.source || order.Order_source || order.platform || order.channel);

        if (type === 'takeaway') takeawayOrders++;

        if (!isAgg && (type === 'dine_in' || source === 'pos')) {
            walkInOrders++;
        }

        if (type !== 'dine_in' && type !== 'takeaway') {
            if (isAgg) onlineOrders++;
            else if (['website', 'app', 'qr', 'online', 'web'].includes(source)) {
                onlineOrders++;
            }
        }

        if (isAgg) {
            aggTotalOrders++;
            if (isActive(order)) aggActiveOrders++;
            if (isDelivered(order)) aggDeliveredOrders++;
            if (isBillable(order)) {
                aggGrossSales += amount;
                const orderDeduction = Number(
                    order.aggregatorTotalDeduction ||
                    order.aggregatorDeductionAmount ||
                    order.commissionAmount ||
                    order.aggregatorCommissionAmount ||
                    0
                );
                aggDeductions += orderDeduction;
            }
        }

        // Best seller tracking: ONLY count items from billable orders!
        if (isBillable(order)) {
            const rawItems = order.items || order.orderItems || order.cartItems;
            if (Array.isArray(rawItems)) {
                for (const item of rawItems) {
                    if (item && typeof item === 'object') {
                        const name = (item.name || item.itemName || item.menuItemName || item.dishName || item.title || '').toString().trim();
                        if (name) {
                            const qty = Number(item.quantity || item.qty) || 1;
                            quantities[name] = (quantities[name] || 0) + (qty <= 0 ? 1 : qty);
                        }
                    }
                }
            }
        }
    }

    let bestSeller = 'No sales';
    let maxQty = 0;
    for (const [name, qty] of Object.entries(quantities)) {
        if (qty > maxQty) {
            maxQty = qty;
            bestSeller = `${name} x${Number.isInteger(qty) ? qty : qty.toFixed(3)}`;
        }
    }

    const hourlyData = Object.values(hourlyMap).sort((a, b) => a.hour.localeCompare(b.hour));

    return {
        totalRevenue: Math.round(totalRevenue * 100) / 100,
        orderCount,
        activeOrders,
        deliveredOrders,
        delayedOrders,
        takeawayOrders,
        walkInOrders,
        onlineOrders,
        bestSeller,
        hourlyData,
        aggregatorSummary: {
            totalOrders: aggTotalOrders,
            activeOrders: aggActiveOrders,
            deliveredOrders: aggDeliveredOrders,
            grossSales: Math.round(aggGrossSales * 100) / 100,
            deductions: Math.round(aggDeductions * 100) / 100,
            netReceivable: Math.round((aggGrossSales - aggDeductions) * 100) / 100,
            companies: [],
        },
    };
}

function hasRelevantDashboardOrderChanges(beforeData, afterData) {
    if (!beforeData || !afterData) return true; // Creation or deletion always recalculates

    const beforeStatus = normalizeStatus(beforeData.status || beforeData.orderStatus);
    const afterStatus = normalizeStatus(afterData.status || afterData.orderStatus);
    if (beforeStatus !== afterStatus) return true;

    const beforeAmount = Number(beforeData.totalAmount || beforeData.grandTotal || beforeData.finalTotal || beforeData.amount || beforeData.total) || 0;
    const afterAmount = Number(afterData.totalAmount || afterData.grandTotal || afterData.finalTotal || afterData.amount || afterData.total) || 0;
    if (Math.abs(beforeAmount - afterAmount) > 0.001) return true;

    const beforeType = normalizeOrderType(beforeData.Order_type || beforeData.orderType || beforeData.type);
    const afterType = normalizeOrderType(afterData.Order_type || afterData.orderType || afterData.type);
    if (beforeType !== afterType) return true;

    const beforeDate = getQatarOperatingDayStr(parseOrderDate(beforeData));
    const afterDate = getQatarOperatingDayStr(parseOrderDate(afterData));
    if (beforeDate !== afterDate) return true;

    const beforeBranches = (Array.isArray(beforeData.branchIds) ? beforeData.branchIds : [beforeData.branchId]).filter(Boolean).map(String).sort().join(',');
    const afterBranches = (Array.isArray(afterData.branchIds) ? afterData.branchIds : [afterData.branchId]).filter(Boolean).map(String).sort().join(',');
    if (beforeBranches !== afterBranches) return true;

    if (isBillable(beforeData) !== isBillable(afterData)) return true;

    // Check items (names & quantities) for best seller calculation
    const beforeItems = beforeData.items || beforeData.orderItems || beforeData.cartItems || [];
    const afterItems = afterData.items || afterData.orderItems || afterData.cartItems || [];
    if (beforeItems.length !== afterItems.length) return true;
    for (let i = 0; i < beforeItems.length; i++) {
        const bi = beforeItems[i] || {};
        const ai = afterItems[i] || {};
        const bName = (bi.name || bi.itemName || bi.menuItemName || bi.dishName || bi.title || '').toString().trim();
        const aName = (ai.name || ai.itemName || ai.menuItemName || ai.dishName || ai.title || '').toString().trim();
        const bQty = Number(bi.quantity || bi.qty) || 1;
        const aQty = Number(ai.quantity || ai.qty) || 1;
        if (bName !== aName || Math.abs(bQty - aQty) > 0.0001) return true;
    }

    // Check aggregator changes
    if (isAggregatorOrder(beforeData) !== isAggregatorOrder(afterData)) return true;
    const beforeDeduction = Number(beforeData.commissionAmount || 0) + Number(beforeData.deliveryFeePaidByMerchant || 0);
    const afterDeduction = Number(afterData.commissionAmount || 0) + Number(afterData.deliveryFeePaidByMerchant || 0);
    if (Math.abs(beforeDeduction - afterDeduction) > 0.001) return true;

    return false;
}

async function recalculateDashboardStatsForBranchAndDate(branchId, dateStr, preloadedOrders = null) {
    const nowQatarMs = DateTime.now().setZone('Asia/Qatar').toMillis();
    let orders = preloadedOrders;

    if (!orders) {
        const { start, end } = getQatarWindowForDateStr(dateStr);
        let query = db.collection('Orders')
            .where('timestamp', '>=', start)
            .where('timestamp', '<', end);

        if (branchId !== 'all') {
            query = query.where('branchIds', 'array-contains', branchId);
        }

        const snap = await query.get();
        orders = snap.docs.map(d => ({ id: d.id, ...d.data() }));
    } else if (branchId !== 'all') {
        // Filter the preloaded day's orders in-memory without extra Firestore reads
        orders = orders.filter(o => {
            if (o.branchId && String(o.branchId) === String(branchId)) return true;
            if (Array.isArray(o.branchIds) && o.branchIds.map(String).includes(String(branchId))) return true;
            return false;
        });
    }

    const stats = calculateStatsFromOrders(orders, nowQatarMs);
    const cacheKey = branchId === 'all' ? `all_${dateStr}` : `branch_${branchId}_${dateStr}`;
    const ref = db.collection('DashboardStats').doc(cacheKey);

    await ref.set({
        branchId,
        dateStr,
        ...stats,
        lastUpdatedAt: FieldValue.serverTimestamp(),
    }, { merge: true });

    return stats;
}

exports.onOrderWritten = onDocumentWritten({
    document: "Orders/{orderId}",
    region: FIRESTORE_TRIGGER_REGION,
}, async (event) => {
    const beforeData = event.data?.before?.data();
    const afterData = event.data?.after?.data();
    const data = afterData || beforeData;
    if (!data) return;

    // Guard: Skip execution if none of the revenue/status/item fields changed
    if (!hasRelevantDashboardOrderChanges(beforeData, afterData)) {
        return;
    }

    const dateObj = parseOrderDate(data);
    const dateStr = getQatarOperatingDayStr(dateObj);

    const branchIds = new Set();
    const addBranches = (d) => {
        if (!d) return;
        if (Array.isArray(d.branchIds)) d.branchIds.forEach(b => b && branchIds.add(b.toString()));
        if (d.branchId) branchIds.add(d.branchId.toString());
    };
    addBranches(beforeData);
    addBranches(afterData);

    // Fetch all orders for this day ONCE to avoid duplicate reads across branch queries
    const { start, end } = getQatarWindowForDateStr(dateStr);
    const snap = await db.collection('Orders')
        .where('timestamp', '>=', start)
        .where('timestamp', '<', end)
        .get();
    const allDayOrders = snap.docs.map(d => ({ id: d.id, ...d.data() }));

    const promises = [];
    for (const bId of branchIds) {
        promises.push(recalculateDashboardStatsForBranchAndDate(bId, dateStr, allDayOrders));
    }
    // Also update overall stats for all branches using the exact same preloaded array
    promises.push(recalculateDashboardStatsForBranchAndDate('all', dateStr, allDayOrders));

    try {
        await Promise.all(promises);
        logger.info(`[DashboardStats] Recalculated stats for branches [${[...branchIds].join(', ')}] on ${dateStr}`);
    } catch (err) {
        logger.error(`[DashboardStats] Error recalculating stats:`, err);
    }
});

exports.backfillDashboardStats = onCall(async (request) => {
    if (!request.auth) {
        throw new HttpsError('unauthenticated', 'User must be authenticated.');
    }

    const callerUid = request.auth.uid;
    const staffDoc = await db.collection('staff').doc(callerUid).get();
    const staffData = staffDoc.exists ? staffDoc.data() : (request.auth.token || {});
    const role = (staffData.role || '').toLowerCase();
    const isSuperAdmin = role === 'superadmin' || role === 'admin' || request.auth.token?.admin === true;

    if (!isSuperAdmin) {
        throw new HttpsError('permission-denied', 'Only administrators can backfill dashboard statistics.');
    }

    const data = request.data || {};
    const startDateStr = data.startDate; // YYYY-MM-DD
    const endDateStr = data.endDate || startDateStr; // YYYY-MM-DD
    const targetBranchId = data.branchId || 'all';

    if (!startDateStr) {
        throw new HttpsError('invalid-argument', 'startDate is required (YYYY-MM-DD)');
    }

    let current = DateTime.fromISO(startDateStr, { zone: 'Asia/Qatar' });
    const end = DateTime.fromISO(endDateStr, { zone: 'Asia/Qatar' });

    if (!current.isValid || !end.isValid) {
        throw new HttpsError('invalid-argument', 'Invalid date format (use YYYY-MM-DD)');
    }

    const diffDays = end.diff(current, 'days').days;
    if (diffDays < 0) {
        throw new HttpsError('invalid-argument', 'endDate cannot be before startDate.');
    }
    if (diffDays > 90) {
        throw new HttpsError('invalid-argument', 'Date range cannot exceed 90 days per backfill request.');
    }

    let processedDays = 0;
    while (current <= end) {
        const dateStr = current.toISODate();
        await recalculateDashboardStatsForBranchAndDate(targetBranchId, dateStr);
        processedDays++;
        current = current.plus({ days: 1 });
    }

    return {
        success: true,
        processedDays,
        message: `Backfilled DashboardStats from ${startDateStr} to ${endDateStr} for branch ${targetBranchId}`,
    };
});

exports.getDashboardStats = onCall(async (request) => {
    if (!request.auth) {
        throw new HttpsError('unauthenticated', 'User must be authenticated.');
    }

    const data = request.data || {};
    const branchIds = data.branchIds || [];
    const dateStr = data.date; // YYYY-MM-DD
    
    if (!dateStr) {
        throw new HttpsError('invalid-argument', 'Missing date');
    }

    const callerUid = request.auth.uid;
    const staffDoc = await db.collection('staff').doc(callerUid).get();
    const staffData = staffDoc.exists ? staffDoc.data() : (request.auth.token || {});
    const role = (staffData.role || '').toLowerCase();
    const isSuperAdmin = role === 'superadmin' || role === 'admin' || request.auth.token?.admin === true;

    const branchId = (branchIds.length === 1) ? branchIds[0] : 'all';

    if (!isSuperAdmin && branchId !== 'all') {
        const staffBranches = Array.isArray(staffData.branchIds) ? staffData.branchIds : (staffData.branchId ? [staffData.branchId] : []);
        if (!staffBranches.includes(branchId) && !staffBranches.includes('all') && !staffBranches.includes('*')) {
            throw new HttpsError('permission-denied', 'You do not have access to this branch data.');
        }
    }

    const cacheKey = branchId === 'all' ? `all_${dateStr}` : `branch_${branchId}_${dateStr}`;
    const cacheRef = db.collection('DashboardStats').doc(cacheKey);

    const cacheSnap = await cacheRef.get();
    if (cacheSnap.exists) {
        return cacheSnap.data();
    }

    // Fallback recalculate
    return await recalculateDashboardStatsForBranchAndDate(branchId, dateStr);
});

exports.hasRelevantDashboardOrderChanges = hasRelevantDashboardOrderChanges;
exports.calculateStatsFromOrders = calculateStatsFromOrders;
