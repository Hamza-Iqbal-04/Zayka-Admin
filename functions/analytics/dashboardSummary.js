const { DateTime } = require("luxon");
const {
    SERVER_FEATURE_GATES,
    normalizeServerFeatureMap,
    serverFeatureAllowsAll,
} = require("../featureGate");

const SCHEMA_VERSION = 2;
const QATAR_ZONE = "Asia/Qatar";
const OPERATING_DAY_CUTOFF_HOUR = 6;
const COGS_BASIS = "purchases_cash_basis";
const REFRESH_COOLDOWN_MS = 5 * 60 * 1000; // 5 min per-branch debounce

function safePercentage(numerator, denominator, decimals = 1) {
    const num = Number(numerator);
    const den = Number(denominator);
    if (!Number.isFinite(num) || !Number.isFinite(den) || den <= 0) return 0;
    const factor = Math.pow(10, decimals);
    const pct = Math.round(((num / den) * 100) * factor) / factor;
    return Number.isFinite(pct) ? pct : 0;
}

function normalizeExpenseFrequency(frequency) {
    return String(frequency || "monthly")
        .toLowerCase()
        .trim()
        .replace(/-/g, "_")
        .replace(/\s+/g, "_");
}

function computeRecurringExpenseAmount(data, period = "monthly", daysInMonth = 30) {
    if (!data || data.isActive === false) return 0;
    const rawAmt = sumExpenseDocAmount(data);
    if (rawAmt <= 0) return 0;

    const safeDays = Number.isFinite(Number(daysInMonth)) && Number(daysInMonth) > 0
        ? Number(daysInMonth)
        : 30;
    const freq = normalizeExpenseFrequency(data.frequency);

    if (period === "daily") {
        switch (freq) {
            case "daily":
                return rawAmt;
            case "weekly":
                return rawAmt / 7;
            case "biweekly":
            case "bi_weekly":
                return rawAmt / 14;
            case "quarterly":
                return rawAmt / 91.25;
            case "yearly":
            case "annual":
                return rawAmt / 365;
            case "one_time":
            case "onetime":
                return rawAmt;
            case "monthly":
            default:
                return rawAmt / safeDays;
        }
    }

    // Monthly period
    switch (freq) {
        case "daily":
            return rawAmt * safeDays;
        case "weekly":
            return rawAmt * (safeDays / 7);
        case "biweekly":
        case "bi_weekly":
            return rawAmt * (safeDays / 14);
        case "quarterly":
            return rawAmt / 3;
        case "yearly":
        case "annual":
            return rawAmt / 12;
        case "one_time":
        case "onetime":
            return rawAmt;
        case "monthly":
        default:
            return rawAmt;
    }
}

async function loadRecipeStockControlEnabled(db) {
    if (!db || typeof db.collection !== "function") return false;
    try {
        let snap = await db.collection("config").doc("app_features").get();
        if (!snap || !snap.exists) {
            snap = await db.collection("settings").doc("app_features").get();
        }
        if (!snap || !snap.exists) return false;
        const normalized = normalizeServerFeatureMap(snap.data() || {});
        return serverFeatureAllowsAll(normalized, SERVER_FEATURE_GATES.recipeStockControlAll);
    } catch (_) {
        return false;
    }
}

function roundMoney(value) {
    const num = Number(value);
    if (!Number.isFinite(num)) return 0;
    return Math.round(num * 100) / 100;
}

function pickFiniteNumber(...candidates) {
    for (const c of candidates) {
        if (c === null || c === undefined || c === "") continue;
        const n = Number(c);
        if (Number.isFinite(n)) return n;
    }
    return 0;
}

function getBranchShareFactor(data) {
    if (!data || !Array.isArray(data.branchIds)) return 1;
    const unique = [...new Set(
        data.branchIds
            .map((b) => String(b || "").trim())
            .filter((b) => b && b.toLowerCase() !== "all")
    )];
    return unique.length > 1 ? 1 / unique.length : 1;
}

function isPayrollExpense(data) {
    if (!data || typeof data !== "object") return false;
    const cat = String(data.category || "").toLowerCase();
    const sourceType = String(data.sourceType || "").toLowerCase().trim();
    // Post-payment payroll_correction expenses are NOT rolled into payroll_runs,
    // so let them flow into P&L labour/OpEx instead of vanishing.
    if (sourceType === "payroll_correction") return false;
    const payableSource = String(data.payableSource || "").toLowerCase().trim();
    return (
        sourceType === "payroll" ||
        payableSource === "payroll" ||
        Boolean(data.linkedPayrollRunId) ||
        cat.includes("salar") ||
        cat.includes("payroll")
    );
}

function isCogsExpense(data) {
    if (!data || typeof data !== "object") return false;
    const cat = String(data.category || "").toLowerCase();
    const sourceType = String(data.sourceType || "").toLowerCase().trim();
    const payableSource = String(data.payableSource || "").toLowerCase().trim();
    if (
        sourceType === "purchase_order" ||
        sourceType === "direct_receive" ||
        sourceType === "supplier_direct_receive" ||
        payableSource === "procurement" ||
        Boolean(data.linkedPurchaseOrderId) ||
        Boolean(data.linkedDirectReceiveId)
    ) {
        return true;
    }
    return (
        cat.includes("cogs") ||
        cat.includes("cost of goods") ||
        cat.includes("raw material") ||
        cat.includes("ingredient") ||
        cat.includes("purchase")
    );
}

function getQatarNow() {
    return DateTime.now().setZone(QATAR_ZONE);
}

function getOperatingDateStr(dt = getQatarNow()) {
    const qdt = dt.hour < OPERATING_DAY_CUTOFF_HOUR ? dt.minus({ days: 1 }) : dt;
    return qdt.toISODate();
}

function getMonthKey(dt = getQatarNow()) {
    return dt.toFormat("yyyy-MM");
}

function getMonthWindow(monthKey) {
    const start = DateTime.fromFormat(monthKey, "yyyy-MM", { zone: QATAR_ZONE })
        .startOf("month")
        .set({ hour: OPERATING_DAY_CUTOFF_HOUR, minute: 0, second: 0, millisecond: 0 });
    const end = start.plus({ months: 1 });
    return { start: start.toJSDate(), end: end.toJSDate() };
}

function getDayWindow(dateStr) {
    const start = DateTime.fromISO(dateStr, { zone: QATAR_ZONE })
        .set({ hour: OPERATING_DAY_CUTOFF_HOUR, minute: 0, second: 0, millisecond: 0 });
    const end = start.plus({ days: 1 });
    return { start: start.toJSDate(), end: end.toJSDate() };
}

function toJsDate(value) {
    if (!value) return null;
    if (typeof value.toDate === "function") return value.toDate();
    if (value instanceof Date) return Number.isNaN(value.getTime()) ? null : value;
    if (typeof value === "number") {
        const d = new Date(value);
        return Number.isNaN(d.getTime()) ? null : d;
    }
    if (typeof value === "string") {
        const d = new Date(value);
        return Number.isNaN(d.getTime()) ? null : d;
    }
    return null;
}

function extractBranchIds(data) {
    const ids = new Set();
    if (!data || typeof data !== "object") return [];
    if (Array.isArray(data.branchIds)) {
        for (const raw of data.branchIds) {
            const id = String(raw || "").trim();
            if (id && id.toLowerCase() !== "all") ids.add(id);
        }
    }
    for (const key of ["branchId", "fromBranchId", "toBranchId", "sourceBranchId", "destinationBranchId"]) {
        const val = data[key];
        if (typeof val === "string") {
            const id = val.trim();
            if (id && id.toLowerCase() !== "all") ids.add(id);
        }
    }
    return [...ids];
}

function numericMapValue(map, branchId) {
    if (!map || typeof map !== "object") return 0;
    const val = Number(map[branchId]);
    return Number.isFinite(val) ? val : 0;
}

function isIngredientLowOrOutForBranch(data, branchId, reservedOverrideMap = null) {
    if (!data || data.isActive === false) return false;
    const branchIds = Array.isArray(data.branchIds) ? data.branchIds.map(String) : [];
    if (!branchIds.includes(String(branchId))) return false;

    const stock = data.branchStocks && typeof data.branchStocks === "object"
        ? numericMapValue(data.branchStocks, branchId)
        : (branchIds[0] === String(branchId) ? Number(data.currentStock) || 0 : 0);

    const reserved = reservedOverrideMap && reservedOverrideMap[data.id] != null
        ? Number(reservedOverrideMap[data.id]) || 0
        : numericMapValue(data.branchReservedStocks, branchId);

    const threshold = data.branchMinThresholds && typeof data.branchMinThresholds === "object"
        ? numericMapValue(data.branchMinThresholds, branchId)
        : (branchIds[0] === String(branchId) ? Number(data.minStockThreshold) || 0 : 0);

    const available = stock - reserved;
    if (available <= 0) return true;
    return threshold > 0 && available <= threshold;
}

function sumExpenseDocAmount(data) {
    if (!data) return 0;
    const status = String(data.status || "").toLowerCase().trim();
    if ([
        "paused",
        "draft",
        "rejected",
        "cancelled",
        "canceled",
        "void",
        "voided",
        "deleted",
    ].includes(status)) {
        return 0;
    }
    const amt = Number(data.amount ?? data.totalAmount ?? 0);
    return Number.isFinite(amt) && amt > 0 ? amt : 0;
}

async function computeBranchLiveSummary(db, branchId) {
    const now = getQatarNow();
    const todayStr = getOperatingDateStr(now);
    const attendanceDateStr = now.toISODate();
    const monthKey = getMonthKey(now);
    const dayWindow = getDayWindow(todayStr);
    const monthWindow = getMonthWindow(monthKey);

    // 1. Pending transfers via server-side count() (1 read per 1,000 docs)
    const pendingTransfersAgg = await db
        .collection("stock_transfers")
        .where("branchIds", "array-contains", branchId)
        .where("status", "==", "pending")
        .count()
        .get();
    const pendingTransferCount = pendingTransfersAgg.data().count || 0;

    // 2. Clocked-in staff across yesterday & today so overnight shifts stay visible after midnight QAT
    const yesterdayDateStr = now.minus({ days: 1 }).toISODate();
    const attendanceSnap = await db
        .collection("attendance")
        .where("branchIds", "array-contains", branchId)
        .where("date", "in", [yesterdayDateStr, attendanceDateStr])
        .select("clockIn", "clockOut")
        .get();
    let clockedInStaffCount = 0;
    for (const doc of attendanceSnap.docs) {
        const d = doc.data();
        if (d.clockIn != null && d.clockOut == null) {
            clockedInStaffCount++;
        }
    }

    // 3. Low/out-of-stock active ingredients (projected minimal fields)
    const ingSnap = await db
        .collection("ingredients")
        .where("isActive", "==", true)
        .where("branchIds", "array-contains", branchId)
        .select(
            "isActive",
            "branchIds",
            "branchStocks",
            "branchMinThresholds",
            "branchReservedStocks",
            "currentStock",
            "minStockThreshold"
        )
        .get();

    let lowStockAlertCount = 0;
    for (const doc of ingSnap.docs) {
        if (isIngredientLowOrOutForBranch({ id: doc.id, ...doc.data() }, branchId)) {
            lowStockAlertCount++;
        }
    }

    // 4. Bounded MTD expenses + active recurring expenses started in prior months
    const daysInMonth = now.daysInMonth || 30;
    const liveExpFields = [
        "amount",
        "totalAmount",
        "status",
        "startDate",
        "endDate",
        "isRecurring",
        "frequency",
        "isActive",
        "branchIds",
    ];
    const [expensesSnap, recurringExpSnap, recipeStockControlEnabled] = await Promise.all([
        db
            .collection("expenses")
            .where("branchIds", "array-contains", branchId)
            .where("startDate", ">=", monthWindow.start)
            .where("startDate", "<", monthWindow.end)
            .select(...liveExpFields)
            .get(),
        db
            .collection("expenses")
            .where("branchIds", "array-contains", branchId)
            .where("isRecurring", "==", true)
            .select(...liveExpFields)
            .get(),
        loadRecipeStockControlEnabled(db),
    ]);

    const seenExpenseIds = new Set();
    let todayExpenseTotal = 0;
    let mtdExpenseTotal = 0;
    for (const doc of [...expensesSnap.docs, ...recurringExpSnap.docs]) {
        if (seenExpenseIds.has(doc.id)) continue;
        seenExpenseIds.add(doc.id);
        const d = doc.data();
        if (!d || d.isActive === false) continue;
        const shareFactor = getBranchShareFactor(d);

        const startDate = toJsDate(d.startDate);
        const endDate = toJsDate(d.endDate);
        const freq = normalizeExpenseFrequency(d.frequency);
        if (d.isRecurring === true && freq !== "one_time" && freq !== "onetime") {
            if (!startDate || startDate >= monthWindow.end) continue;
            if (endDate && endDate < monthWindow.start) continue;
            const monthlyAmt = computeRecurringExpenseAmount(d, "monthly", daysInMonth) * shareFactor;
            if (monthlyAmt > 0) mtdExpenseTotal += monthlyAmt;
            if (startDate < dayWindow.end && (!endDate || endDate >= dayWindow.start)) {
                const dailyAmt = computeRecurringExpenseAmount(d, "daily", daysInMonth) * shareFactor;
                if (dailyAmt > 0) todayExpenseTotal += dailyAmt;
            }
        } else {
            const amt = sumExpenseDocAmount(d) * shareFactor;
            if (amt <= 0) continue;
            if (startDate && startDate >= monthWindow.start && startDate < monthWindow.end) {
                mtdExpenseTotal += amt;
                if (startDate >= dayWindow.start && startDate < dayWindow.end) {
                    todayExpenseTotal += amt;
                }
            }
        }
    }

    const payload = {
        branchId,
        branchIds: [branchId],
        dateStr: todayStr,
        monthKey,
        operatingDayCutoffHour: OPERATING_DAY_CUTOFF_HOUR,
        cogsBasis: COGS_BASIS,
        recipeStockControlEnabled,
        clockedInStaffCount,
        lowStockAlertCount,
        pendingTransferCount,
        todayExpenseTotal: roundMoney(todayExpenseTotal),
        mtdExpenseTotal: roundMoney(mtdExpenseTotal),
        schemaVersion: SCHEMA_VERSION,
        updatedAt: new Date(),
    };

    return payload;
}

async function computeBranchMonthlyPnl(db, branchId, monthKey = getMonthKey()) {
    const monthWindow = getMonthWindow(monthKey);

    // 1. Revenue from pre-aggregated daily DashboardStats docs (max 31 reads!)
    const startDt = DateTime.fromFormat(monthKey, "yyyy-MM", { zone: QATAR_ZONE }).startOf("month");
    const daysInMonth = startDt.daysInMonth || 31;
    const statsRefs = [];
    for (let day = 1; day <= daysInMonth; day++) {
        const dateStr = startDt.set({ day }).toISODate();
        statsRefs.push(db.collection("DashboardStats").doc(`branch_${branchId}_${dateStr}`));
    }
    const statsDocs = await db.getAll(...statsRefs);
    let totalRevenue = 0;
    let totalOrders = 0;
    let totalAggregatorDeductions = 0;
    let totalAggregatorOwnRiderCost = 0;
    for (const doc of statsDocs) {
        if (!doc.exists) continue;
        const d = doc.data() || {};
        // Prefer ex-tax, ex-tip netRevenueExTax for P&L (fall back to totalRevenue for legacy docs).
        const rev = pickFiniteNumber(d.netRevenueExTax, d.totalRevenue);
        if (Number.isFinite(rev) && rev > 0) totalRevenue += rev;
        const ord = pickFiniteNumber(d.billableOrderCount, d.orderCount);
        if (Number.isFinite(ord) && ord > 0) totalOrders += ord;
        const aggDed = Number(d.aggregatorSummary?.deductions);
        if (Number.isFinite(aggDed) && aggDed > 0) {
            totalAggregatorDeductions += aggDed;
        }
        const ownRider = pickFiniteNumber(d.aggregatorSummary?.ownRiderCost, d.aggregatorOwnRiderCost);
        if (ownRider > 0) {
            totalAggregatorOwnRiderCost += ownRider;
        }
    }

    // 2. Operating expenses bounded strictly to this month + active recurring expenses
    const expFields = [
        "amount",
        "totalAmount",
        "status",
        "category",
        "sourceType",
        "payableSource",
        "linkedPayrollRunId",
        "linkedPurchaseOrderId",
        "linkedDirectReceiveId",
        "startDate",
        "endDate",
        "isRecurring",
        "frequency",
        "isActive",
        "branchIds",
    ];
    const [expSnap, recurringExpSnap, recipeStockControlEnabled] = await Promise.all([
        db
            .collection("expenses")
            .where("branchIds", "array-contains", branchId)
            .where("startDate", ">=", monthWindow.start)
            .where("startDate", "<", monthWindow.end)
            .select(...expFields)
            .get(),
        db
            .collection("expenses")
            .where("branchIds", "array-contains", branchId)
            .where("isRecurring", "==", true)
            .select(...expFields)
            .get(),
        loadRecipeStockControlEnabled(db),
    ]);
    const seenExpIds = new Set();
    let totalOperatingExpenses = 0;
    let totalCogs = 0;
    for (const doc of [...expSnap.docs, ...recurringExpSnap.docs]) {
        if (seenExpIds.has(doc.id)) continue;
        seenExpIds.add(doc.id);
        const d = doc.data();
        if (!d || d.isActive === false) continue;

        let amt = 0;
        const freq = normalizeExpenseFrequency(d.frequency);
        if (d.isRecurring === true && freq !== "one_time" && freq !== "onetime") {
            const startDate = toJsDate(d.startDate);
            const endDate = toJsDate(d.endDate);
            if (!startDate || startDate >= monthWindow.end) continue;
            if (endDate && endDate < monthWindow.start) continue;
            amt = computeRecurringExpenseAmount(d, "monthly", daysInMonth) * getBranchShareFactor(d);
        } else {
            const startDate = toJsDate(d.startDate);
            if (startDate && (startDate < monthWindow.start || startDate >= monthWindow.end)) continue;
            amt = sumExpenseDocAmount(d) * getBranchShareFactor(d);
        }
        if (amt <= 0) continue;

        // Exclude payroll expenses here so payroll is not double-counted against payroll_runs.
        if (isPayrollExpense(d)) continue;
        // Route PO/direct-receive/COGS items exclusively to totalCogs (never double-counted in OpEx).
        if (isCogsExpense(d)) {
            totalCogs += amt;
        } else {
            totalOperatingExpenses += amt;
        }
    }

    // Include aggregator commission/fee deductions + own rider cost in OpEx (matching ProfitLossService).
    totalOperatingExpenses += Math.max(0, totalAggregatorDeductions);
    totalOperatingExpenses += Math.max(0, totalAggregatorOwnRiderCost);

    // 3. Saved payroll runs for this month (deduplicated to latest non-void run per scopeKey, matching ProfitLossService)
    let totalLabourCost = 0;
    const yearNum = startDt.year;
    const monthNum = startDt.month;
    if (Number.isInteger(yearNum) && Number.isInteger(monthNum) && monthNum >= 1 && monthNum <= 12) {
        try {
            const payrollSnap = await db
                .collection("payroll_runs")
                .where("branchIds", "array-contains", branchId)
                .where("month", "==", monthNum)
                .where("year", "==", yearNum)
                .select(
                    "branchIds",
                    "scopeKey",
                    "runAt",
                    "adjustedTotalNetPay",
                    "totalNetPay",
                    "totalGrossPay",
                    "status"
                )
                .get();
            // Also fetch global payroll runs (branchIds: []), which array-contains never matches.
            let globalPayrollDocs = [];
            try {
                const globalSnap = await db
                    .collection("payroll_runs")
                    .where("scopeKey", "in", ["global", "all"])
                    .where("month", "==", monthNum)
                    .where("year", "==", yearNum)
                    .select(
                        "branchIds",
                        "scopeKey",
                        "runAt",
                        "adjustedTotalNetPay",
                        "totalNetPay",
                        "totalGrossPay",
                        "status"
                    )
                    .get();
                globalPayrollDocs = globalSnap.docs;
            } catch (_) {
                // Non-fatal if composite index is absent on scopeKey
            }
            const combinedPayrollDocs = [...payrollSnap.docs, ...globalPayrollDocs];
            const latestByScope = new Map();
            let latestGlobal = null;
            for (const doc of combinedPayrollDocs) {
                const d = doc.data() || {};
                const status = String(d.status || "").toLowerCase().trim();
                if (["draft", "cancelled", "canceled", "void", "voided", "rejected"].includes(status)) {
                    continue;
                }
                const runBranches = Array.isArray(d.branchIds)
                    ? [...new Set(d.branchIds.map((b) => String(b || "").trim()).filter((b) => b && b.toLowerCase() !== "all"))].sort()
                    : [];
                const scopeKey = typeof d.scopeKey === "string" && d.scopeKey.trim()
                    ? d.scopeKey.trim()
                    : (runBranches.length === 0 ? "global" : runBranches.join("::"));
                const runAtDate = toJsDate(d.runAt);
                const runAtMs = runAtDate ? runAtDate.getTime() : 0;

                if (runBranches.length === 0 || scopeKey === "global") {
                    if (!latestGlobal || runAtMs > latestGlobal.runAtMs) {
                        latestGlobal = { data: d, runAtMs };
                    }
                    continue;
                }

                const prev = latestByScope.get(scopeKey);
                if (!prev || runAtMs > prev.runAtMs) {
                    latestByScope.set(scopeKey, { data: d, runAtMs });
                }
            }

            const selectedRuns = latestGlobal ? [latestGlobal.data] : [...latestByScope.values()].map((e) => e.data);
            for (const d of selectedRuns) {
                const rawLabour = pickFiniteNumber(
                    d.adjustedTotalNetPay,
                    d.totalNetPay,
                    d.totalGrossPay
                );
                if (rawLabour > 0) {
                    totalLabourCost += rawLabour * getBranchShareFactor(d);
                }
            }
        } catch (err) {
            console.error(
                `[DashboardSummary] Failed to query payroll_runs for branch=${branchId} month=${monthKey}:`,
                err
            );
        }
    }

    totalRevenue = roundMoney(Math.max(0, totalRevenue));
    totalCogs = roundMoney(Math.max(0, totalCogs));
    totalAggregatorDeductions = roundMoney(Math.max(0, totalAggregatorDeductions));
    totalAggregatorOwnRiderCost = roundMoney(Math.max(0, totalAggregatorOwnRiderCost));
    totalOperatingExpenses = roundMoney(Math.max(0, totalOperatingExpenses));
    totalLabourCost = roundMoney(Math.max(0, totalLabourCost));

    const grossProfit = roundMoney(totalRevenue - totalCogs);
    const netProfit = roundMoney(
        grossProfit - totalOperatingExpenses - totalLabourCost
    );
    const foodCostPct = Math.max(0, safePercentage(totalCogs, totalRevenue, 1));
    const netMarginPct = safePercentage(netProfit, totalRevenue, 1);

    return {
        branchId,
        branchIds: [branchId],
        monthKey,
        operatingDayCutoffHour: OPERATING_DAY_CUTOFF_HOUR,
        cogsBasis: COGS_BASIS,
        recipeStockControlEnabled,
        totalRevenue,
        totalOrders: Math.max(0, Number.isFinite(totalOrders) ? totalOrders : 0),
        totalCogs,
        grossProfit,
        totalAggregatorDeductions,
        aggregatorOwnRiderCost: totalAggregatorOwnRiderCost,
        totalOperatingExpenses,
        totalLabourCost,
        netProfit,
        foodCostPct,
        netMarginPct,
        schemaVersion: SCHEMA_VERSION,
        updatedAt: new Date(),
    };
}

function registerDashboardSummaryFunctions(exportsTarget, deps) {
    const {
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
    } = deps;

    async function writeBranchSummary(branchId, { includePnl = false } = {}) {
        const cleanBranchId = String(branchId || "").trim();
        if (!cleanBranchId || cleanBranchId.toLowerCase() === "all") return null;

        const liveData = await computeBranchLiveSummary(db, cleanBranchId);
        await db.collection("branch_dashboard_live").doc(cleanBranchId).set(
            {
                ...liveData,
                updatedAt: FieldValue.serverTimestamp(),
            },
            { merge: true }
        );

        let pnlData = null;
        if (includePnl) {
            const monthKey = getMonthKey();
            pnlData = await computeBranchMonthlyPnl(db, cleanBranchId, monthKey);
            await db.collection("branch_pnl_monthly").doc(`${cleanBranchId}_${monthKey}`).set(
                {
                    ...pnlData,
                    updatedAt: FieldValue.serverTimestamp(),
                },
                { merge: true }
            );
        }
        return { liveData, pnlData };
    }

    // Event-driven lightweight count update on stock transfer status transitions
    exportsTarget.onStockTransferDashboardSync = onDocumentWritten(
        {
            document: "stock_transfers/{transferId}",
            region: FIRESTORE_TRIGGER_REGION,
        },
        async (event) => {
            const before = event.data?.before?.data();
            const after = event.data?.after?.data();
            const beforeStatus = String(before?.status || "").toLowerCase();
            const afterStatus = String(after?.status || "").toLowerCase();
            if (beforeStatus === afterStatus) return;
            if (beforeStatus !== "pending" && afterStatus !== "pending") return;

            const branchIds = new Set([
                ...extractBranchIds(before),
                ...extractBranchIds(after),
            ]);
            await Promise.all(
                [...branchIds].map(async (bId) => {
                    const agg = await db
                        .collection("stock_transfers")
                        .where("branchIds", "array-contains", bId)
                        .where("status", "==", "pending")
                        .count()
                        .get();
                    await db.collection("branch_dashboard_live").doc(bId).set(
                        {
                            branchId: bId,
                            branchIds: [bId],
                            pendingTransferCount: agg.data().count || 0,
                            schemaVersion: SCHEMA_VERSION,
                            updatedAt: FieldValue.serverTimestamp(),
                        },
                        { merge: true }
                    );
                })
            );
        }
    );

    // Event-driven clocked-in staff count update (tiny projection on today's attendance)
    exportsTarget.onAttendanceDashboardSync = onDocumentWritten(
        {
            document: "attendance/{attendanceId}",
            region: FIRESTORE_TRIGGER_REGION,
        },
        async (event) => {
            const before = event.data?.before?.data();
            const after = event.data?.after?.data();
            const now = getQatarNow();
            const attendanceDateStr = now.toISODate();
            const yesterdayDateStr = now.minus({ days: 1 }).toISODate();
            const todayStr = getOperatingDateStr(now);
            const activeDates = new Set([yesterdayDateStr, attendanceDateStr]);
            const affectedActiveWindow =
                activeDates.has(String(before?.date || "")) ||
                activeDates.has(String(after?.date || ""));
            if (!affectedActiveWindow) return;

            const beforeActive = before?.clockIn != null && before?.clockOut == null;
            const afterActive = after?.clockIn != null && after?.clockOut == null;
            if (beforeActive === afterActive && String(before?.date || "") === String(after?.date || "")) {
                return;
            }

            const branchIds = new Set([
                ...extractBranchIds(before),
                ...extractBranchIds(after),
            ]);
            await Promise.all(
                [...branchIds].map(async (bId) => {
                    const snap = await db
                        .collection("attendance")
                        .where("branchIds", "array-contains", bId)
                        .where("date", "in", [yesterdayDateStr, attendanceDateStr])
                        .select("clockIn", "clockOut")
                        .get();
                    let count = 0;
                    for (const doc of snap.docs) {
                        const d = doc.data();
                        if (d.clockIn != null && d.clockOut == null) count++;
                    }
                    await db.collection("branch_dashboard_live").doc(bId).set(
                        {
                            branchId: bId,
                            branchIds: [bId],
                            dateStr: todayStr,
                            clockedInStaffCount: count,
                            schemaVersion: SCHEMA_VERSION,
                            updatedAt: FieldValue.serverTimestamp(),
                        },
                        { merge: true }
                    );
                })
            );
        }
    );

    // Scheduled rollup: refreshes all active branch live & monthly P&L summaries every 30 min
    exportsTarget.refreshDashboardSummariesScheduled = onSchedule(
        {
            schedule: "every 30 minutes",
            timeZone: QATAR_ZONE,
            region: GCP_LOCATION,
            memory: "512MiB",
            timeoutSeconds: 120,
        },
        async () => {
            const branchesSnap = await db.collection("Branch").select("isActive").get();
            const branchIds = branchesSnap.docs
                .filter((d) => d.data()?.isActive !== false)
                .map((d) => d.id);
            for (const bId of branchIds) {
                try {
                    await writeBranchSummary(bId, { includePnl: true });
                } catch (err) {
                    logger.error(`[DashboardSummary] Failed scheduled rollup for branch ${bId}`, err);
                }
            }
            logger.info(`[DashboardSummary] Refreshed ${branchIds.length} branch summary doc(s).`);
        }
    );

    // Debounced on-demand refresh callable for managers/admins
    exportsTarget.refreshBranchDashboardSummary = onCall(
        { region: GCP_LOCATION, timeoutSeconds: 60 },
        async (request) => {
            if (!request.auth) {
                throw new HttpsError("unauthenticated", "Authentication required.");
            }
            const branchId = String(request.data?.branchId || "").trim();
            if (!branchId) {
                throw new HttpsError("invalid-argument", "branchId is required.");
            }

            const staff = await loadCallableStaffData(request.auth);
            const staffData = staff?.data;
            if (!staffData || staffData.isActive === false) {
                throw new HttpsError("permission-denied", "Active staff account required.");
            }
            const role = normalizeStaffRole(staffData.role || request.auth.token?.role || "");
            const isSuper =
                role === "admin" ||
                role === "superadmin" ||
                role === "super_admin" ||
                role === "devadmin" ||
                role === "dev_admin";
            const rawBranches = [];
            if (Array.isArray(staffData.branchIds)) rawBranches.push(...staffData.branchIds);
            if (Array.isArray(staffData.assignedBranchIds)) rawBranches.push(...staffData.assignedBranchIds);
            if (staffData.branchId) rawBranches.push(staffData.branchId);
            if (rawBranches.length === 0) {
                if (Array.isArray(request.auth.token?.branchIds)) rawBranches.push(...request.auth.token.branchIds);
                if (Array.isArray(request.auth.token?.assignedBranchIds)) rawBranches.push(...request.auth.token.assignedBranchIds);
                if (request.auth.token?.branchId) rawBranches.push(request.auth.token.branchId);
            }
            const allowedBranches = normalizeIdList(rawBranches);
            const hasWildcard = allowedBranches.some((b) => {
                const lower = String(b || "").trim().toLowerCase();
                return lower === "all" || lower === "*";
            });
            if (!isSuper && !hasWildcard && !allowedBranches.includes(branchId)) {
                throw new HttpsError("permission-denied", "No access to this branch.");
            }

            const liveRef = db.collection("branch_dashboard_live").doc(branchId);
            const existing = await liveRef.get();
            const lastUpdated = existing.exists ? existing.data()?.updatedAt?.toDate?.() : null;
            if (lastUpdated && Date.now() - lastUpdated.getTime() < REFRESH_COOLDOWN_MS && !request.data?.force) {
                return {
                    branchId,
                    cached: true,
                    message: "Summary was refreshed recently.",
                };
            }

            const res = await writeBranchSummary(branchId, { includePnl: true });
            return {
                branchId,
                cached: false,
                live: res?.liveData || null,
                pnl: res?.pnlData || null,
            };
        }
    );
}

module.exports = {
    registerDashboardSummaryFunctions,
    computeBranchLiveSummary,
    computeBranchMonthlyPnl,
    isIngredientLowOrOutForBranch,
    sumExpenseDocAmount,
    computeRecurringExpenseAmount,
    normalizeExpenseFrequency,
    safePercentage,
    loadRecipeStockControlEnabled,
    OPERATING_DAY_CUTOFF_HOUR,
    COGS_BASIS,
};
