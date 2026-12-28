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
const OPERATING_DAY_CUTOFF_HOUR = 6;
const STATS_VERSION = 3;
const MAX_PROCESSED_EVENT_IDS = 1000;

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

const AGGREGATOR_SOURCES = new Set(['snoonu', 'talabat', 'rafeeq', 'rafeq', 'keeta', 'keta', 'sendit']);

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
    return ['cancelled', 'canceled', 'refunded', 'void', 'voided', 'rejected', 'failed'].includes(status);
}

function isActive(order) {
    if (!order) return false;
    const status = normalizeStatus(order.status || order.orderStatus);
    const inactive = new Set([
        'cancelled', 'canceled', 'refunded', 'void', 'voided', 'rejected', 'failed',
        'paid', 'collected', 'completed', 'delivered', 'closed', 'settled',
        'served', 'done', 'pickedup', 'picked_up',
    ]);
    return !inactive.has(status);
}

function isDelivered(order) {
    if (!order) return false;
    const status = normalizeStatus(order.status || order.orderStatus);
    const delivered = new Set([
        'delivered', 'completed', 'paid', 'collected', 'closed', 'settled',
        'served', 'done', 'pickedup', 'picked_up',
    ]);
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
    let parsedDate = null;
    if (dateObj instanceof Date) {
        parsedDate = Number.isNaN(dateObj.getTime()) ? null : dateObj;
    } else if (typeof dateObj === 'number' || typeof dateObj === 'string') {
        const d = new Date(dateObj);
        parsedDate = Number.isNaN(d.getTime()) ? null : d;
    } else if (typeof dateObj?.toDate === 'function') {
        const d = dateObj.toDate();
        parsedDate = (d instanceof Date && !Number.isNaN(d.getTime())) ? d : null;
    }
    if (!parsedDate) return DateTime.now().setZone('Asia/Qatar').toISODate();
    const dt = DateTime.fromJSDate(parsedDate, { zone: 'Asia/Qatar' });
    if (!dt.isValid) return DateTime.now().setZone('Asia/Qatar').toISODate();
    if (dt.hour < OPERATING_DAY_CUTOFF_HOUR) {
        return dt.minus({ days: 1 }).toISODate();
    }
    return dt.toISODate();
}

function getQatarWindowForDateStr(dateStr) {
    const start = DateTime.fromISO(dateStr, { zone: 'Asia/Qatar' }).set({ hour: OPERATING_DAY_CUTOFF_HOUR, minute: 0, second: 0, millisecond: 0 });
    const end = start.plus({ days: 1 });
    return { start: start.toJSDate(), end: end.toJSDate() };
}

function finiteOrZero(value) {
    const n = Number(value);
    return Number.isFinite(n) && n > 0 ? n : 0;
}

function firstPositive(...values) {
    for (const v of values) {
        const n = finiteOrZero(v);
        if (n > 0) return n;
    }
    return 0;
}

function getNetBillableAmount(order) {
    if (!order) return 0;
    const rawAmount = firstPositive(
        order.totalAmount,
        order.grandTotal,
        order.finalTotal,
        order.netTotal,
        order.amount,
        order.total
    );
    const parsedRefund = Math.max(finiteOrZero(order.refundAmount), finiteOrZero(order.refundedAmount));
    const refund = Math.min(rawAmount, parsedRefund);
    return Math.max(0, rawAmount - refund);
}

/**
 * Decomposes a single order into net billable, ex-tax/ex-tip net revenue,
 * stripped tax, stripped tip, and delivery fee (matching ProfitLossService).
 */
function computeOrderRevenueBreakdown(order) {
    if (!order) {
        return {
            rawAmount: 0,
            refund: 0,
            netBillable: 0,
            netRevenueExTax: 0,
            taxAmount: 0,
            tipAmount: 0,
            deliveryFeeAmount: 0,
        };
    }

    const rawAmount = firstPositive(
        order.totalAmount,
        order.grandTotal,
        order.finalTotal,
        order.netTotal,
        order.amount,
        order.total
    );
    const parsedRefund = Math.max(finiteOrZero(order.refundAmount), finiteOrZero(order.refundedAmount));
    const refund = Math.min(rawAmount, parsedRefund);
    const netBillable = Math.max(0, rawAmount - refund);

    const discount = Math.max(
        finiteOrZero(order.discountAmount),
        finiteOrZero(order.discount),
        finiteOrZero(order.totalDiscount)
    );
    const subtotal = firstPositive(order.subtotal, order.subTotal, order.itemsTotal);
    const deliveryFee = firstPositive(order.deliveryFee, order.deliveryCharge, order.delivery_fee);
    const orderTaxRecorded = firstPositive(order.taxAmount, order.vatAmount, order.tax);
    const exclusiveTax = finiteOrZero(order.exclusiveTaxAmount);
    const inclusiveTax = finiteOrZero(order.inclusiveTaxAmount);
    const tipRecorded = firstPositive(order.tipAmount, order.tip, order.tips);

    const taxInclusive = order.taxInclusive === true ||
        order.isTaxInclusive === true ||
        order.pricesIncludeTax === true;
    const taxExplicitlyIncluded = order.taxIncludedInTotal === true;
    const taxExplicitlyExcluded = order.taxIncludedInTotal === false;

    const exTaxNet = subtotal > 0
        ? Math.max(0, subtotal - discount + deliveryFee)
        : deliveryFee;

    let taxToStrip = 0;
    let exclusiveTaxStripped = 0;
    if (inclusiveTax > 0 || exclusiveTax > 0) {
        const inclusiveStrip = Math.min(rawAmount, inclusiveTax);
        if (exclusiveTax > 0 && !taxExplicitlyExcluded) {
            const maxExclusive = Math.max(0, rawAmount - inclusiveStrip);
            if (taxExplicitlyIncluded || rawAmount + 0.01 >= exTaxNet + exclusiveTax) {
                exclusiveTaxStripped = Math.min(maxExclusive, exclusiveTax);
            }
        }
        taxToStrip = Math.min(rawAmount, inclusiveStrip + exclusiveTaxStripped);
    } else if (orderTaxRecorded > 0) {
        if (taxInclusive) {
            taxToStrip = Math.min(rawAmount, orderTaxRecorded);
        } else if (
            !taxExplicitlyExcluded &&
            (taxExplicitlyIncluded || rawAmount + 0.01 >= exTaxNet + orderTaxRecorded)
        ) {
            exclusiveTaxStripped = Math.min(rawAmount, orderTaxRecorded);
            taxToStrip = exclusiveTaxStripped;
        }
    }

    let tipToStrip = 0;
    if (tipRecorded > 0 && order.tipIncludedInTotal !== false) {
        const maxTip = Math.max(0, rawAmount - taxToStrip);
        if (order.tipIncludedInTotal === true) {
            tipToStrip = Math.min(maxTip, tipRecorded);
        } else if (subtotal > 0) {
            const remainingExcess = Math.max(0, rawAmount - exTaxNet - exclusiveTaxStripped);
            if (remainingExcess >= tipRecorded - 0.01) {
                tipToStrip = Math.min(maxTip, tipRecorded);
            }
        }
    }

    const refundFactor = rawAmount > 0
        ? Math.min(1, Math.max(0, (rawAmount - refund) / rawAmount))
        : 0;
    const taxAmount = taxToStrip * refundFactor;
    const tipAmount = tipToStrip * refundFactor;
    const exTaxBasis = Math.max(0, rawAmount - taxToStrip - tipToStrip);
    const deliveryFeeAmount = Math.min(deliveryFee, exTaxBasis) * refundFactor;
    const netRevenueExTax = Math.max(0, netBillable - taxAmount - tipAmount);

    return {
        rawAmount,
        refund,
        netBillable,
        netRevenueExTax,
        taxAmount,
        tipAmount,
        deliveryFeeAmount,
    };
}

function getAggregatorCompanyInfo(order) {
    const rawSource = order?.aggregatorSource || order?.source || order?.Order_source || order?.orderSource || order?.platform || order?.channel || 'other';
    const sourceKey = normalizeOrderSource(rawSource) || 'other';
    const rawName = (order?.aggregatorName || '').toString().trim();
    const displayName = rawName || (sourceKey.charAt(0).toUpperCase() + sourceKey.slice(1).replace(/_/g, ' '));
    return { sourceKey, displayName };
}

function getAggregatorDeduction(order) {
    if (!order) return 0;
    const baseDeduction = finiteOrZero(
        order.aggregatorTotalDeduction ||
        order.aggregatorDeductionAmount ||
        order.commissionAmount ||
        order.aggregatorCommissionAmount ||
        0
    );
    const deliveryFeePaidByMerchant = finiteOrZero(order.deliveryFeePaidByMerchant);
    return baseDeduction + deliveryFeePaidByMerchant;
}

function getAggregatorOwnRiderCost(order) {
    if (!order) return 0;
    const riderMode = String(order.aggregatorRiderMode || order.riderMode || '').toLowerCase().trim();
    if (riderMode === 'aggregator' || order.usingAggregatorRider === true) return 0;
    return firstPositive(
        order.ownRiderDeliveryCost,
        order.ownRiderCost,
        order.aggregatorOwnRiderCost
    );
}

function formatAggregatorCompanies(companyMap) {
    return Object.values(companyMap || {})
        .map((c) => {
            const grossSales = roundTwo(c.grossSales);
            const deductions = roundTwo(c.deductions);
            const ownRiderCost = roundTwo(c.ownRiderCost);
            return {
                source: c.source,
                displayName: c.displayName || c.source,
                totalOrders: Math.max(0, Number(c.totalOrders) || 0),
                activeOrders: Math.max(0, Number(c.activeOrders) || 0),
                deliveredOrders: Math.max(0, Number(c.deliveredOrders) || 0),
                grossSales,
                deductions,
                ownRiderCost,
                netReceivable: roundTwo(grossSales - deductions),
                netAfterOwnRiderCost: roundTwo(grossSales - deductions - ownRiderCost),
            };
        })
        .sort((a, b) => (b.grossSales - a.grossSales) || a.source.localeCompare(b.source));
}

function calculateStatsFromOrders(orders, nowQatarMs) {
    let totalRevenue = 0;
    let netRevenueExTax = 0;
    let taxTotal = 0;
    let tipsTotal = 0;
    let deliveryFeesTotal = 0;
    let orderCount = 0;
    let billableOrderCount = 0;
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
    let aggOwnRiderCost = 0;
    const aggCompaniesMap = {};

    for (const order of orders) {
        // Critical: Exclude cancelled, refunded, void, voided, rejected, and failed orders from all analytical totals
        if (isCancelledOrRefunded(order)) {
            continue;
        }

        const breakdown = computeOrderRevenueBreakdown(order);
        const amount = breakdown.netBillable;
        const dateObj = parseOrderDate(order);

        orderCount++;

        const active = isActive(order);
        const delivered = isDelivered(order);
        const billable = isBillable(order);

        if (active) {
            activeOrders++;
            if (dateObj) {
                const diffMins = (nowQatarMs - dateObj.getTime()) / (1000 * 60);
                if (diffMins >= 30) delayedOrders++;
            }
        }

        if (delivered) {
            deliveredOrders++;
        }

        if (billable) {
            billableOrderCount++;
            totalRevenue += amount;
            netRevenueExTax += breakdown.netRevenueExTax;
            taxTotal += breakdown.taxAmount;
            tipsTotal += breakdown.tipAmount;
            deliveryFeesTotal += breakdown.deliveryFeeAmount;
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
            else if (['website', 'app', 'qr', 'qr_table', 'online', 'web'].includes(source)) {
                onlineOrders++;
            }
        }

        if (isAgg) {
            const { sourceKey, displayName } = getAggregatorCompanyInfo(order);
            if (!aggCompaniesMap[sourceKey]) {
                aggCompaniesMap[sourceKey] = {
                    source: sourceKey,
                    displayName,
                    totalOrders: 0,
                    activeOrders: 0,
                    deliveredOrders: 0,
                    grossSales: 0,
                    deductions: 0,
                    ownRiderCost: 0,
                };
            }
            const comp = aggCompaniesMap[sourceKey];
            aggTotalOrders++;
            comp.totalOrders++;
            if (active) {
                aggActiveOrders++;
                comp.activeOrders++;
            }
            if (delivered) {
                aggDeliveredOrders++;
                comp.deliveredOrders++;
            }
            if (billable) {
                const orderDeduction = getAggregatorDeduction(order);
                const ownRiderCost = getAggregatorOwnRiderCost(order);
                aggGrossSales += amount;
                aggDeductions += orderDeduction;
                aggOwnRiderCost += ownRiderCost;
                comp.grossSales += amount;
                comp.deductions += orderDeduction;
                comp.ownRiderCost += ownRiderCost;
            }
        }

        // Best seller tracking: ONLY count items from billable orders!
        if (billable) {
            const rawItems = order.items || order.orderItems || order.cartItems;
            if (Array.isArray(rawItems)) {
                for (const item of rawItems) {
                    if (item && typeof item === 'object') {
                        const iStatus = String(item.status || '').toLowerCase().trim();
                        if (item.isCancelled === true || ['cancelled', 'canceled', 'void', 'voided'].includes(iStatus)) {
                            continue;
                        }
                        const name = (item.name || item.itemName || item.menuItemName || item.dishName || item.title || '').toString().trim();
                        if (name) {
                            const rawQty = item.quantity !== undefined ? item.quantity : item.qty;
                            const qty = rawQty === undefined || rawQty === null ? 1 : Number(rawQty);
                            if (!Number.isFinite(qty) || qty <= 0) continue;
                            quantities[name] = (quantities[name] || 0) + qty;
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

    const hourlyData = Object.values(hourlyMap)
        .map((h) => ({ hour: h.hour, revenue: roundTwo(h.revenue), orderCount: h.orderCount }))
        .sort((a, b) => a.hour.localeCompare(b.hour));

    const roundedAggGross = roundTwo(aggGrossSales);
    const roundedAggDeductions = roundTwo(aggDeductions);
    const roundedAggOwnRider = roundTwo(aggOwnRiderCost);

    return {
        totalRevenue: roundTwo(totalRevenue),
        netRevenueExTax: roundTwo(netRevenueExTax),
        taxTotal: roundTwo(taxTotal),
        tipsTotal: roundTwo(tipsTotal),
        deliveryFeesTotal: roundTwo(deliveryFeesTotal),
        orderCount,
        billableOrderCount,
        activeOrders,
        deliveredOrders,
        delayedOrders,
        takeawayOrders,
        walkInOrders,
        onlineOrders,
        operatingDayCutoffHour: OPERATING_DAY_CUTOFF_HOUR,
        bestSeller,
        itemQuantities: quantities,
        hourlyData,
        aggregatorSummary: {
            totalOrders: aggTotalOrders,
            activeOrders: aggActiveOrders,
            deliveredOrders: aggDeliveredOrders,
            grossSales: roundedAggGross,
            deductions: roundedAggDeductions,
            ownRiderCost: roundedAggOwnRider,
            netReceivable: roundTwo(roundedAggGross - roundedAggDeductions),
            netAfterOwnRiderCost: roundTwo(roundedAggGross - roundedAggDeductions - roundedAggOwnRider),
            companies: formatAggregatorCompanies(aggCompaniesMap),
        },
    };
}

function createEmptyHourlyData() {
    const list = [];
    for (let i = 0; i < 24; i++) {
        list.push({ hour: String(i).padStart(2, '0'), revenue: 0, orderCount: 0 });
    }
    return list;
}

function roundTwo(val) {
    return Math.round((Number(val) || 0) * 100) / 100;
}

function computeBestSellerFromQuantities(quantities = {}) {
    let bestSeller = 'No sales';
    let maxQty = 0;
    for (const [name, rawQty] of Object.entries(quantities || {})) {
        const qty = Number(rawQty) || 0;
        if (qty > maxQty) {
            maxQty = qty;
            bestSeller = `${name} x${Number.isInteger(qty) ? qty : qty.toFixed(3)}`;
        }
    }
    return bestSeller;
}

function computeOrderContribution(order, nowQatarMs = Date.now()) {
    const empty = {
        totalRevenue: 0,
        netRevenueExTax: 0,
        taxTotal: 0,
        tipsTotal: 0,
        deliveryFeesTotal: 0,
        orderCount: 0,
        billableOrderCount: 0,
        activeOrders: 0,
        deliveredOrders: 0,
        delayedOrders: 0,
        takeawayOrders: 0,
        walkInOrders: 0,
        onlineOrders: 0,
        hourKey: null,
        hourRevenue: 0,
        hourOrderCount: 0,
        aggTotalOrders: 0,
        aggActiveOrders: 0,
        aggDeliveredOrders: 0,
        aggGrossSales: 0,
        aggDeductions: 0,
        aggOwnRiderCost: 0,
        aggCompany: null,
        itemQuantities: {},
    };
    if (!order || isCancelledOrRefunded(order)) return empty;

    const breakdown = computeOrderRevenueBreakdown(order);
    const amount = breakdown.netBillable;
    const dateObj = parseOrderDate(order);
    const active = isActive(order);
    const delivered = isDelivered(order);
    const billable = isBillable(order);
    const delayed = active && dateObj && ((nowQatarMs - dateObj.getTime()) / (1000 * 60) >= 30) ? 1 : 0;

    let hourKey = null;
    let hourRevenue = 0;
    let hourOrderCount = 0;
    if (billable && dateObj) {
        const dt = DateTime.fromJSDate(dateObj, { zone: 'Asia/Qatar' });
        hourKey = String(dt.hour).padStart(2, '0');
        hourRevenue = amount;
        hourOrderCount = 1;
    }

    const type = normalizeOrderType(order.Order_type || order.orderType);
    const isAgg = isAggregatorOrder(order);
    const source = normalizeOrderSource(order.orderSource || order.source || order.Order_source || order.platform || order.channel);

    const takeawayOrders = type === 'takeaway' ? 1 : 0;
    const walkInOrders = (!isAgg && (type === 'dine_in' || source === 'pos')) ? 1 : 0;
    const onlineOrders = (type !== 'dine_in' && type !== 'takeaway' && (isAgg || ['website', 'app', 'qr', 'online', 'web'].includes(source)))
        ? 1
        : 0;

    let aggTotalOrders = 0;
    let aggActiveOrders = 0;
    let aggDeliveredOrders = 0;
    let aggGrossSales = 0;
    let aggDeductions = 0;
    let aggOwnRiderCost = 0;
    let aggCompany = null;
    if (isAgg) {
        const { sourceKey, displayName } = getAggregatorCompanyInfo(order);
        aggTotalOrders = 1;
        if (active) aggActiveOrders = 1;
        if (delivered) aggDeliveredOrders = 1;
        if (billable) {
            aggGrossSales = amount;
            aggDeductions = getAggregatorDeduction(order);
            aggOwnRiderCost = getAggregatorOwnRiderCost(order);
        }
        aggCompany = {
            source: sourceKey,
            displayName,
            totalOrders: aggTotalOrders,
            activeOrders: aggActiveOrders,
            deliveredOrders: aggDeliveredOrders,
            grossSales: aggGrossSales,
            deductions: aggDeductions,
            ownRiderCost: aggOwnRiderCost,
        };
    }

    const itemQuantities = {};
    if (billable) {
        const rawItems = order.items || order.orderItems || order.cartItems;
        if (Array.isArray(rawItems)) {
            for (const item of rawItems) {
                if (item && typeof item === 'object') {
                    const iStatus = String(item.status || '').toLowerCase().trim();
                    if (item.isCancelled === true || ['cancelled', 'canceled', 'void', 'voided'].includes(iStatus)) {
                        continue;
                    }
                    const name = (item.name || item.itemName || item.menuItemName || item.dishName || item.title || '').toString().trim();
                    if (name) {
                        const rawQty = item.quantity !== undefined ? item.quantity : item.qty;
                        const qty = rawQty === undefined || rawQty === null ? 1 : Number(rawQty);
                        if (!Number.isFinite(qty) || qty <= 0) continue;
                        itemQuantities[name] = (itemQuantities[name] || 0) + qty;
                    }
                }
            }
        }
    }

    return {
        totalRevenue: billable ? amount : 0,
        netRevenueExTax: billable ? breakdown.netRevenueExTax : 0,
        taxTotal: billable ? breakdown.taxAmount : 0,
        tipsTotal: billable ? breakdown.tipAmount : 0,
        deliveryFeesTotal: billable ? breakdown.deliveryFeeAmount : 0,
        orderCount: 1,
        billableOrderCount: billable ? 1 : 0,
        activeOrders: active ? 1 : 0,
        deliveredOrders: delivered ? 1 : 0,
        delayedOrders: delayed,
        takeawayOrders,
        walkInOrders,
        onlineOrders,
        hourKey,
        hourRevenue,
        hourOrderCount,
        aggTotalOrders,
        aggActiveOrders,
        aggDeliveredOrders,
        aggGrossSales,
        aggDeductions,
        aggOwnRiderCost,
        aggCompany,
        itemQuantities,
    };
}

function applyDashboardOrderDelta(existingStats = {}, beforeOrder = null, afterOrder = null, nowQatarMs = Date.now()) {
    const beforeC = computeOrderContribution(beforeOrder, nowQatarMs);
    const afterC = computeOrderContribution(afterOrder, nowQatarMs);

    const clampNonNeg = (val) => Math.max(0, val);
    const totalRevenue = roundTwo(clampNonNeg((Number(existingStats.totalRevenue) || 0) + (afterC.totalRevenue - beforeC.totalRevenue)));
    const netRevenueExTax = roundTwo(clampNonNeg((Number(existingStats.netRevenueExTax) || 0) + (afterC.netRevenueExTax - beforeC.netRevenueExTax)));
    const taxTotal = roundTwo(clampNonNeg((Number(existingStats.taxTotal) || 0) + (afterC.taxTotal - beforeC.taxTotal)));
    const tipsTotal = roundTwo(clampNonNeg((Number(existingStats.tipsTotal) || 0) + (afterC.tipsTotal - beforeC.tipsTotal)));
    const deliveryFeesTotal = roundTwo(clampNonNeg((Number(existingStats.deliveryFeesTotal) || 0) + (afterC.deliveryFeesTotal - beforeC.deliveryFeesTotal)));
    const orderCount = clampNonNeg((Number(existingStats.orderCount) || 0) + (afterC.orderCount - beforeC.orderCount));
    const billableOrderCount = clampNonNeg((Number(existingStats.billableOrderCount) || 0) + (afterC.billableOrderCount - beforeC.billableOrderCount));
    const activeOrders = clampNonNeg((Number(existingStats.activeOrders) || 0) + (afterC.activeOrders - beforeC.activeOrders));
    const deliveredOrders = clampNonNeg((Number(existingStats.deliveredOrders) || 0) + (afterC.deliveredOrders - beforeC.deliveredOrders));
    const delayedOrders = clampNonNeg((Number(existingStats.delayedOrders) || 0) + (afterC.delayedOrders - beforeC.delayedOrders));
    const takeawayOrders = clampNonNeg((Number(existingStats.takeawayOrders) || 0) + (afterC.takeawayOrders - beforeC.takeawayOrders));
    const walkInOrders = clampNonNeg((Number(existingStats.walkInOrders) || 0) + (afterC.walkInOrders - beforeC.walkInOrders));
    const onlineOrders = clampNonNeg((Number(existingStats.onlineOrders) || 0) + (afterC.onlineOrders - beforeC.onlineOrders));

    const existingHourly = Array.isArray(existingStats.hourlyData) && existingStats.hourlyData.length === 24
        ? existingStats.hourlyData.map((h) => ({
            hour: String(h.hour || '00').padStart(2, '0'),
            revenue: Number(h.revenue) || 0,
            orderCount: Number(h.orderCount) || 0,
        }))
        : createEmptyHourlyData();

    const adjustHour = (hourKey, revDelta, countDelta) => {
        if (!hourKey) return;
        const idx = Number(hourKey);
        if (!Number.isInteger(idx) || idx < 0 || idx > 23) return;
        const entry = existingHourly[idx];
        entry.revenue = roundTwo(clampNonNeg(entry.revenue + revDelta));
        entry.orderCount = clampNonNeg(entry.orderCount + countDelta);
    };
    adjustHour(beforeC.hourKey, -beforeC.hourRevenue, -beforeC.hourOrderCount);
    adjustHour(afterC.hourKey, afterC.hourRevenue, afterC.hourOrderCount);

    const itemQuantities = { ...(existingStats.itemQuantities || {}) };
    for (const [name, qty] of Object.entries(beforeC.itemQuantities)) {
        const nextQty = (Number(itemQuantities[name]) || 0) - qty;
        if (nextQty <= 0.0001) {
            delete itemQuantities[name];
        } else {
            itemQuantities[name] = Math.round(nextQty * 1000) / 1000;
        }
    }
    for (const [name, qty] of Object.entries(afterC.itemQuantities)) {
        const nextQty = (Number(itemQuantities[name]) || 0) + qty;
        itemQuantities[name] = Math.round(nextQty * 1000) / 1000;
    }

    const prevAgg = existingStats.aggregatorSummary || {};
    const aggTotalOrders = clampNonNeg((Number(prevAgg.totalOrders) || 0) + (afterC.aggTotalOrders - beforeC.aggTotalOrders));
    const aggActiveOrders = clampNonNeg((Number(prevAgg.activeOrders) || 0) + (afterC.aggActiveOrders - beforeC.aggActiveOrders));
    const aggDeliveredOrders = clampNonNeg((Number(prevAgg.deliveredOrders) || 0) + (afterC.aggDeliveredOrders - beforeC.aggDeliveredOrders));
    const aggGrossSales = roundTwo(clampNonNeg((Number(prevAgg.grossSales) || 0) + (afterC.aggGrossSales - beforeC.aggGrossSales)));
    const aggDeductions = roundTwo(clampNonNeg((Number(prevAgg.deductions) || 0) + (afterC.aggDeductions - beforeC.aggDeductions)));
    const aggOwnRiderCost = roundTwo(clampNonNeg((Number(prevAgg.ownRiderCost) || 0) + (afterC.aggOwnRiderCost - beforeC.aggOwnRiderCost)));

    const companyMap = {};
    if (Array.isArray(prevAgg.companies)) {
        for (const c of prevAgg.companies) {
            if (!c || !c.source) continue;
            companyMap[c.source] = {
                source: String(c.source),
                displayName: String(c.displayName || c.source),
                totalOrders: Number(c.totalOrders) || 0,
                activeOrders: Number(c.activeOrders) || 0,
                deliveredOrders: Number(c.deliveredOrders) || 0,
                grossSales: Number(c.grossSales) || 0,
                deductions: Number(c.deductions) || 0,
                ownRiderCost: Number(c.ownRiderCost) || 0,
            };
        }
    }
    const adjustCompany = (comp, sign) => {
        if (!comp) return;
        const key = comp.source;
        if (!companyMap[key]) {
            companyMap[key] = {
                source: key,
                displayName: comp.displayName || key,
                totalOrders: 0,
                activeOrders: 0,
                deliveredOrders: 0,
                grossSales: 0,
                deductions: 0,
                ownRiderCost: 0,
            };
        }
        const entry = companyMap[key];
        if (sign > 0 && comp.displayName) entry.displayName = comp.displayName;
        entry.totalOrders = clampNonNeg(entry.totalOrders + sign * comp.totalOrders);
        entry.activeOrders = clampNonNeg(entry.activeOrders + sign * comp.activeOrders);
        entry.deliveredOrders = clampNonNeg(entry.deliveredOrders + sign * comp.deliveredOrders);
        entry.grossSales = clampNonNeg(entry.grossSales + sign * comp.grossSales);
        entry.deductions = clampNonNeg(entry.deductions + sign * comp.deductions);
        entry.ownRiderCost = clampNonNeg(entry.ownRiderCost + sign * comp.ownRiderCost);
        if (
            entry.totalOrders === 0 &&
            entry.grossSales <= 0.0001 &&
            entry.deductions <= 0.0001 &&
            entry.ownRiderCost <= 0.0001
        ) {
            delete companyMap[key];
        }
    };
    adjustCompany(beforeC.aggCompany, -1);
    adjustCompany(afterC.aggCompany, 1);

    return {
        totalRevenue,
        netRevenueExTax,
        taxTotal,
        tipsTotal,
        deliveryFeesTotal,
        orderCount,
        billableOrderCount,
        activeOrders,
        deliveredOrders,
        delayedOrders,
        takeawayOrders,
        walkInOrders,
        onlineOrders,
        operatingDayCutoffHour: OPERATING_DAY_CUTOFF_HOUR,
        bestSeller: computeBestSellerFromQuantities(itemQuantities),
        itemQuantities,
        hourlyData: existingHourly,
        aggregatorSummary: {
            totalOrders: aggTotalOrders,
            activeOrders: aggActiveOrders,
            deliveredOrders: aggDeliveredOrders,
            grossSales: aggGrossSales,
            deductions: aggDeductions,
            ownRiderCost: aggOwnRiderCost,
            netReceivable: roundTwo(aggGrossSales - aggDeductions),
            netAfterOwnRiderCost: roundTwo(aggGrossSales - aggDeductions - aggOwnRiderCost),
            companies: formatAggregatorCompanies(companyMap),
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

    // Check partial refund changes
    const beforeRefundAmount = Number(beforeData.refundAmount) || 0;
    const afterRefundAmount = Number(afterData.refundAmount) || 0;
    const beforeRefundedAmount = Number(beforeData.refundedAmount) || 0;
    const afterRefundedAmount = Number(afterData.refundedAmount) || 0;
    if (
        Math.abs(beforeRefundAmount - afterRefundAmount) > 0.001 ||
        Math.abs(beforeRefundedAmount - afterRefundedAmount) > 0.001
    ) {
        return true;
    }

    // Check tax, tip, delivery fee, and aggregator changes
    const numericWatchedFields = [
        'netTotal',
        'discount',
        'discountAmount',
        'totalDiscount',
        'manualDiscount',
        'promoDiscount',
        'couponDiscount',
        'taxAmount',
        'vatAmount',
        'tax',
        'exclusiveTaxAmount',
        'inclusiveTaxAmount',
        'tipAmount',
        'tip',
        'tips',
        'deliveryFee',
        'deliveryCharge',
        'delivery_fee',
        'aggregatorTotalDeduction',
        'aggregatorDeductionAmount',
        'commissionAmount',
        'aggregatorCommissionAmount',
        'aggregatorFixedCommission',
        'aggregatorRiderFee',
        'deliveryFeePaidByMerchant',
        'ownRiderDeliveryCost',
        'ownRiderCost',
        'aggregatorOwnRiderCost',
    ];
    if (isAggregatorOrder(beforeData) !== isAggregatorOrder(afterData)) return true;
    for (const field of numericWatchedFields) {
        const beforeVal = Number(beforeData[field]) || 0;
        const afterVal = Number(afterData[field]) || 0;
        if (Math.abs(beforeVal - afterVal) > 0.001) return true;
    }

    const booleanWatchedFields = [
        'taxInclusive',
        'isTaxInclusive',
        'pricesIncludeTax',
        'taxIncludedInTotal',
        'tipIncludedInTotal',
        'usingAggregatorRider',
    ];
    for (const field of booleanWatchedFields) {
        if (beforeData[field] !== afterData[field]) return true;
    }

    if (
        normalizeOrderSource(beforeData.aggregatorSource || beforeData.source || beforeData.Order_source || beforeData.orderSource) !==
        normalizeOrderSource(afterData.aggregatorSource || afterData.source || afterData.Order_source || afterData.orderSource)
    ) {
        return true;
    }
    if (String(beforeData.aggregatorRiderMode || beforeData.riderMode || '') !== String(afterData.aggregatorRiderMode || afterData.riderMode || '')) {
        return true;
    }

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
        statsVersion: STATS_VERSION,
        operatingDayCutoffHour: OPERATING_DAY_CUTOFF_HOUR,
        ...stats,
        lastUpdatedAt: FieldValue.serverTimestamp(),
    }, { merge: true });

    return stats;
}

function extractOrderBranchSet(orderData) {
    const set = new Set();
    if (!orderData) return set;
    if (Array.isArray(orderData.branchIds)) {
        orderData.branchIds.forEach((b) => {
            if (b) set.add(b.toString());
        });
    }
    if (orderData.branchId) {
        set.add(orderData.branchId.toString());
    }
    set.add('all');
    return set;
}

async function applyIncrementalDashboardDelta(branchId, dateStr, beforeOrder, afterOrder, nowQatarMs, eventId = null) {
    const cacheKey = branchId === 'all' ? `all_${dateStr}` : `branch_${branchId}_${dateStr}`;
    const ref = db.collection('DashboardStats').doc(cacheKey);
    return db.runTransaction(async (tx) => {
        const snap = await tx.get(ref);
        if (!snap.exists) {
            return { needsFullRecalc: true, branchId, dateStr };
        }
        const existing = snap.data() || {};
        if (eventId) {
            const processedIds = Array.isArray(existing.processedEventIds) ? existing.processedEventIds : [];
            if (existing.lastProcessedEventId === eventId || processedIds.includes(eventId)) {
                return { needsFullRecalc: false, skippedDuplicate: true, branchId, dateStr };
            }
        }
        if (existing.statsVersion !== STATS_VERSION || !existing.itemQuantities || !Array.isArray(existing.hourlyData)) {
            return { needsFullRecalc: true, branchId, dateStr };
        }
        const updated = applyDashboardOrderDelta(existing, beforeOrder, afterOrder, nowQatarMs);
        const eventMeta = {};
        if (eventId) {
            const prevIds = Array.isArray(existing.processedEventIds) ? existing.processedEventIds : [];
            eventMeta.lastProcessedEventId = eventId;
            eventMeta.processedEventIds = [...prevIds, eventId].slice(-MAX_PROCESSED_EVENT_IDS);
        }
        tx.set(ref, {
            branchId,
            dateStr,
            statsVersion: STATS_VERSION,
            operatingDayCutoffHour: OPERATING_DAY_CUTOFF_HOUR,
            ...updated,
            ...eventMeta,
            lastUpdatedAt: FieldValue.serverTimestamp(),
        }, { merge: true });
        return { needsFullRecalc: false, branchId, dateStr };
    });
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

    const nowQatarMs = DateTime.now().setZone('Asia/Qatar').toMillis();
    const beforeDateStr = beforeData ? getQatarOperatingDayStr(parseOrderDate(beforeData)) : null;
    const afterDateStr = afterData ? getQatarOperatingDayStr(parseOrderDate(afterData)) : null;

    const beforeBranches = extractOrderBranchSet(beforeData);
    const afterBranches = extractOrderBranchSet(afterData);

    const deltaTasks = [];
    if (!beforeDateStr || !afterDateStr || beforeDateStr === afterDateStr) {
        const dateStr = afterDateStr || beforeDateStr;
        const unionBranches = new Set([...beforeBranches, ...afterBranches]);
        for (const bId of unionBranches) {
            deltaTasks.push({
                branchId: bId,
                dateStr,
                beforeOrder: beforeBranches.has(bId) ? beforeData : null,
                afterOrder: afterBranches.has(bId) ? afterData : null,
            });
        }
    } else {
        for (const bId of beforeBranches) {
            deltaTasks.push({ branchId: bId, dateStr: beforeDateStr, beforeOrder: beforeData, afterOrder: null });
        }
        for (const bId of afterBranches) {
            deltaTasks.push({ branchId: bId, dateStr: afterDateStr, beforeOrder: null, afterOrder: afterData });
        }
    }

    const eventId = event.id ? String(event.id) : null;
    try {
        const results = await Promise.all(
            deltaTasks.map((t) =>
                applyIncrementalDashboardDelta(t.branchId, t.dateStr, t.beforeOrder, t.afterOrder, nowQatarMs, eventId)
            )
        );

        // One-time full scan fallback ONLY for uninitialized days or pre-v2 docs, grouped by dateStr
        const recalcByDate = new Map();
        for (const res of results) {
            if (res.needsFullRecalc) {
                if (!recalcByDate.has(res.dateStr)) recalcByDate.set(res.dateStr, new Set());
                recalcByDate.get(res.dateStr).add(res.branchId);
            }
        }

        for (const [dateStr, branchSet] of recalcByDate.entries()) {
            const { start, end } = getQatarWindowForDateStr(dateStr);
            const snap = await db.collection('Orders')
                .where('timestamp', '>=', start)
                .where('timestamp', '<', end)
                .get();
            const allDayOrders = snap.docs.map(d => ({ id: d.id, ...d.data() }));
            await Promise.all(
                [...branchSet].map((bId) => recalculateDashboardStatsForBranchAndDate(bId, dateStr, allDayOrders))
            );
        }

        logger.info(`[DashboardStats] Updated stats incrementally for ${deltaTasks.length} target(s)${recalcByDate.size ? ` (${recalcByDate.size} initialized)` : ''}`);
    } catch (err) {
        logger.error(`[DashboardStats] Error updating dashboard stats:`, err);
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
    const isSuperAdmin = role === 'super_admin' || role === 'superadmin' || role === 'admin' || request.auth.token?.admin === true;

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
    const isSuperAdmin = role === 'super_admin' || role === 'superadmin' || role === 'admin' || request.auth.token?.admin === true;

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
exports.computeOrderContribution = computeOrderContribution;
exports.applyDashboardOrderDelta = applyDashboardOrderDelta;
exports.isActive = isActive;
exports.isDelivered = isDelivered;
exports.isCancelledOrRefunded = isCancelledOrRefunded;
exports.isBillable = isBillable;
exports.getQatarOperatingDayStr = getQatarOperatingDayStr;
exports.computeOrderRevenueBreakdown = computeOrderRevenueBreakdown;
exports.OPERATING_DAY_CUTOFF_HOUR = OPERATING_DAY_CUTOFF_HOUR;
