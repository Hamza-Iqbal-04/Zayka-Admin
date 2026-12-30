const crypto = require("crypto");
const { getNextScheduleTransition, evaluateBranchSchedule, validateTimezone } = require("./scheduleUtils");

let _recoveredCloudTasksClient = null;
function getRecoveredCloudTasksClient() {
    if (!_recoveredCloudTasksClient) {
        const { CloudTasksClient } = require("@google-cloud/tasks");
        _recoveredCloudTasksClient = new CloudTasksClient();
    }
    return _recoveredCloudTasksClient;
}

const ACTIVE_ORDER_STATUSES = new Set([
    "pending",
    "preparing",
    "prepared",
    "served",
    "rider_assigned",
    "needs_rider_assignment",
    "pickedup",
    "pickedUp",
]);

const TERMINAL_ORDER_STATUSES = new Set([
    "cancelled",
    "canceled",
    "voided",
    "rejected",
    "refunded",
    "delivered",
    "collected",
    "closed",
]);

const CK_STATUS = Object.freeze({
    pending: "pending",
    inTransit: "in_transit",
    received: "received",
    cancelled: "cancelled",
});

const TRANSFER_ITEM_TYPE = Object.freeze({
    ingredient: "ingredient",
    dish: "dish",
});

const REPORT_SECTION_LABELS = Object.freeze({
    sales_summary: "Sales Summary",
    order_details: "Order Details",
    revenue_by_source: "Revenue by Source",
    aggregator_summary: "Aggregator Summary",
    aggregator_commission: "Aggregator Commission",
    aggregator_sales_history: "Aggregator Sales History",
    revenue_by_branch: "Revenue by Branch",
    item_wise_sales: "Item-wise Sales",
    customer_summary: "Customer Summary",
    expense_summary: "Expense Summary",
    supplier_summary: "Supplier Purchases",
    profit_margin: "Profit Margin",
    cash_flow: "Income & Cash Flow",
    balance_sheet: "Balance Sheet",
    inventory_stock: "Inventory Stock",
    staff_summary: "Staff Summary",
    ck_transfers: "CK Transfers",
    payroll_summary: "Payroll & Salaries",
    promotions_performance: "Promotions",
});

const SALES_REPORT_SECTIONS = new Set([
    "sales_summary",
    "order_details",
    "revenue_by_source",
    "aggregator_summary",
    "aggregator_commission",
    "aggregator_sales_history",
    "revenue_by_branch",
    "item_wise_sales",
    "customer_summary",
]);

const FINANCE_REPORT_SECTIONS = new Set([
    "expense_summary",
    "supplier_summary",
    "profit_margin",
    "cash_flow",
    "balance_sheet",
]);

const OPERATIONS_REPORT_SECTIONS = new Set([
    "inventory_stock",
    "staff_summary",
    "ck_transfers",
]);

function cleanString(value, maxLength = 240) {
    return String(value ?? "")
        .replace(/[\u0000-\u001F\u007F]/g, " ")
        .replace(/\s+/g, " ")
        .trim()
        .slice(0, maxLength);
}

function lower(value) {
    return cleanString(value).toLowerCase();
}

function asMap(value) {
    return value && typeof value === "object" && !Array.isArray(value) ? value : {};
}

function asArray(value) {
    return Array.isArray(value) ? value : [];
}

function safeNumber(value, fallback = 0) {
    const parsed = typeof value === "number"
        ? value
        : Number.parseFloat(String(value ?? "").replace(/,/g, "").trim());
    return Number.isFinite(parsed) ? parsed : fallback;
}

function safePositiveNumber(value, fallback = 0) {
    return Math.max(0, safeNumber(value, fallback));
}

function roundMoney(value) {
    return Math.round(safeNumber(value) * 100) / 100;
}

function toDate(value) {
    if (!value) return null;
    if (value instanceof Date) return value;
    if (typeof value.toDate === "function") return value.toDate();
    if (typeof value === "number") return new Date(value);
    const parsed = new Date(String(value));
    return Number.isNaN(parsed.getTime()) ? null : parsed;
}

function toTimestamp(admin, value) {
    const date = toDate(value);
    return date ? admin.firestore.Timestamp.fromDate(date) : null;
}

function safeDocId(value, fallback = "doc") {
    const cleaned = cleanString(value, 180)
        .replace(/[^A-Za-z0-9_.-]/g, "_")
        .replace(/_+/g, "_")
        .replace(/^_+|_+$/g, "");
    return cleaned || fallback;
}

function normalizeStatus(value) {
    const raw = cleanString(value, 60);
    const normalized = raw.toLowerCase().replace(/[\s-]+/g, "_");
    if (normalized === "pickedup") return "pickedUp";
    if (normalized === "ready") return "prepared";
    if (normalized === "placed") return "pending";
    return raw || "pending";
}

function isTerminalOrder(data) {
    const status = lower(data.status);
    const orderStatus = lower(data.orderStatus);
    return TERMINAL_ORDER_STATUSES.has(status) || TERMINAL_ORDER_STATUSES.has(orderStatus);
}

function primaryBranchFromData(data, normalizeIdList) {
    const ids = normalizeIdList([
        ...normalizeIdList(data.branchIds),
        ...normalizeIdList(data.branchId),
        ...normalizeIdList(data.branchID),
    ]);
    return ids[0] || "";
}

function staffRole(staffData, normalizeStaffRole) {
    return normalizeStaffRole(staffData.role || staffData.staffType || "");
}

function staffCanBypassBranch(role) {
    return [
        "dev_admin",
        "devadmin",
        "super_admin",
        "superadmin",
        "admin",
        "branch_admin",
        "branchadmin",
        "branch_manager",
        "branchmanager",
        "manager",
    ].includes(role);
}

function staffCanApprove(role) {
    return staffCanBypassBranch(role);
}

function staffCanManage(role) {
    return staffCanBypassBranch(role);
}

function staffBranchIds(staffData, normalizeIdList) {
    return normalizeIdList([
        ...normalizeIdList(staffData.branchIds),
        ...normalizeIdList(staffData.assignedBranchIds),
        ...normalizeIdList(staffData.branchId),
    ]);
}

function actorSummary(request, staff, normalizeStaffRole) {
    const data = staff?.data || {};
    return {
        uid: request.auth?.uid || "",
        id: staff?.id || request.auth?.uid || "",
        name: cleanString(data.name || data.displayName || data.fullName || data.email || request.auth?.token?.email || "Staff", 160),
        email: cleanString(data.email || request.auth?.token?.email || "", 180),
        role: normalizeStaffRole(data.role || data.staffType || ""),
    };
}

function branchAccessAllowed(staffData, branchIds, normalizeStaffRole, normalizeIdList) {
    const role = staffRole(staffData, normalizeStaffRole);
    if (staffCanBypassBranch(role)) return true;
    const assigned = new Set(staffBranchIds(staffData, normalizeIdList));
    const requested = normalizeIdList(branchIds);
    return requested.length > 0 && requested.some((branchId) => assigned.has(branchId));
}

function unitKey(value) {
    return cleanString(value, 40).toLowerCase().replace(/\./g, "");
}

const UNIT_FACTORS = Object.freeze({
    g: { kg: 0.001, gram: 1, grams: 1, g: 1 },
    gram: { kg: 0.001, gram: 1, grams: 1, g: 1 },
    grams: { kg: 0.001, gram: 1, grams: 1, g: 1 },
    kg: { kg: 1, g: 1000, gram: 1000, grams: 1000 },
    ml: { l: 0.001, liter: 0.001, litre: 0.001, ml: 1 },
    l: { l: 1, liter: 1, litre: 1, ml: 1000 },
    liter: { l: 1, liter: 1, litre: 1, ml: 1000 },
    litre: { l: 1, liter: 1, litre: 1, ml: 1000 },
    piece: { piece: 1, pieces: 1, pcs: 1, pc: 1, unit: 1, units: 1 },
    pieces: { piece: 1, pieces: 1, pcs: 1, pc: 1, unit: 1, units: 1 },
    pcs: { piece: 1, pieces: 1, pcs: 1, pc: 1, unit: 1, units: 1 },
    pc: { piece: 1, pieces: 1, pcs: 1, pc: 1, unit: 1, units: 1 },
    unit: { piece: 1, pieces: 1, pcs: 1, pc: 1, unit: 1, units: 1 },
    units: { piece: 1, pieces: 1, pcs: 1, pc: 1, unit: 1, units: 1 },
});

function convertUnit(quantity, fromUnit, toUnit) {
    const from = unitKey(fromUnit);
    const to = unitKey(toUnit);
    if (!from || !to || from === to) return quantity;
    const factor = UNIT_FACTORS[from]?.[to];
    return Number.isFinite(factor) ? quantity * factor : null;
}

function batchDate(value) {
    return toDate(value);
}

function normalizeBatchList(rawList, ingredientData, branchId) {
    const unit = cleanString(ingredientData.unit, 80);
    const costPerUnit = safePositiveNumber(ingredientData.costPerUnit);
    const fallbackExpiry = batchDate(ingredientData.expiryDate);
    const rows = asArray(rawList)
        .filter((row) => row && typeof row === "object")
        .map((row, index) => {
            const expiryDate = batchDate(row.expiryDate) || fallbackExpiry;
            const receivedAt = batchDate(row.receivedAt || row.createdAt || row.receivedDate) || new Date();
            return {
                ...row,
                batchId: cleanString(row.batchId || `legacy_${branchId}_${index}_${expiryDate ? expiryDate.getTime() : "unknown"}`, 180),
                quantity: safePositiveNumber(row.quantity),
                initialQuantity: Math.max(safePositiveNumber(row.initialQuantity), safePositiveNumber(row.quantity)),
                receivedAt,
                ...(expiryDate ? { expiryDate } : {}),
                unit: cleanString(row.unit || unit, 80),
                costPerUnit: safePositiveNumber(row.costPerUnit, costPerUnit),
                status: cleanString(row.status || (expiryDate ? "active" : "unknown_expiry"), 80),
            };
        })
        .filter((row) => row.quantity > 0);
    rows.sort((a, b) => {
        const ad = batchDate(a.expiryDate);
        const bd = batchDate(b.expiryDate);
        if (!ad && !bd) return cleanString(a.batchId).localeCompare(cleanString(b.batchId));
        if (!ad) return 1;
        if (!bd) return -1;
        return ad.getTime() - bd.getTime();
    });
    return rows;
}

function batchesForBranch(ingredientData, branchId) {
    const rawMap = asMap(ingredientData.branchExpiryBatches);
    const branchStocks = asMap(ingredientData.branchStocks);
    const stock = safePositiveNumber(branchStocks[branchId]);
    const rows = normalizeBatchList(asArray(rawMap[branchId]), ingredientData, branchId);
    const total = rows.reduce((sum, row) => sum + safePositiveNumber(row.quantity), 0);
    if (stock > total + 0.0001) {
        rows.push({
            batchId: `legacy_${branchId}_${rows.length}_unknown`,
            quantity: stock - total,
            initialQuantity: stock - total,
            receivedAt: new Date(),
            unit: cleanString(ingredientData.unit, 80),
            costPerUnit: safePositiveNumber(ingredientData.costPerUnit),
            status: "unknown_expiry",
            warning: "Expiry date is unknown. This stock is not orderable.",
        });
    }
    return rows;
}

function formatBatch(admin, row) {
    const expiryDate = batchDate(row.expiryDate);
    const receivedAt = batchDate(row.receivedAt);
    return {
        ...row,
        quantity: safePositiveNumber(row.quantity),
        initialQuantity: safePositiveNumber(row.initialQuantity),
        ...(receivedAt ? { receivedAt: admin.firestore.Timestamp.fromDate(receivedAt) } : {}),
        ...(expiryDate ? { expiryDate: admin.firestore.Timestamp.fromDate(expiryDate) } : {}),
    };
}

function formatAllocation(admin, row, quantity) {
    const expiryDate = batchDate(row.expiryDate);
    const receivedAt = batchDate(row.receivedAt);
    const vendorBatchNumber = cleanString(row.vendorBatchNumber || row.lotNumber, 180);
    return {
        batchId: cleanString(row.batchId, 180),
        ...(vendorBatchNumber ? { vendorBatchNumber } : {}),
        quantity,
        ...(expiryDate ? { expiryDate: admin.firestore.Timestamp.fromDate(expiryDate) } : {}),
        ...(receivedAt ? { receivedAt: admin.firestore.Timestamp.fromDate(receivedAt) } : {}),
        ...(row.shelfLifeDaysSnapshot != null ? { shelfLifeDaysSnapshot: Math.round(Number(row.shelfLifeDaysSnapshot)) } : {}),
        sourceType: row.sourceType || "legacy",
        sourceId: row.sourceId || "",
        unit: row.unit || "",
        costPerUnit: safePositiveNumber(row.costPerUnit),
        status: row.status || "",
    };
}

function usableBatchQuantity(rows) {
    const now = Date.now();
    return rows.reduce((sum, row) => {
        const quantity = safePositiveNumber(row.quantity);
        const status = lower(row.status);
        const expiryDate = batchDate(row.expiryDate);
        if (quantity <= 0 || status === "unknown_expiry" || !expiryDate || expiryDate.getTime() < now) return sum;
        return sum + quantity;
    }, 0);
}

function consumeFifo(admin, rows, quantity) {
    let remaining = safePositiveNumber(quantity);
    const allocations = [];
    const now = Date.now();
    // Strict FEFO: Sort batches so earliest expiring batch is consumed first
    const next = rows.map((row) => ({ ...row })).sort((a, b) => {
        const ad = batchDate(a.expiryDate);
        const bd = batchDate(b.expiryDate);
        if (!ad && !bd) return cleanString(a.batchId).localeCompare(cleanString(b.batchId));
        if (!ad) return 1;
        if (!bd) return -1;
        return ad.getTime() - bd.getTime();
    });
    for (const row of next) {
        if (remaining <= 0) break;
        const expiryDate = batchDate(row.expiryDate);
        const status = lower(row.status);
        if (!expiryDate || expiryDate.getTime() < now || status === "unknown_expiry") continue;
        const available = safePositiveNumber(row.quantity);
        if (available <= 0) continue;
        const take = Math.min(available, remaining);
        row.quantity = available - take;
        remaining -= take;
        allocations.push(formatAllocation(admin, row, take));
    }
    // Return remaining batches sorted by FEFO
    return {
        batches: next
            .filter((row) => safePositiveNumber(row.quantity) > 0)
            .sort((a, b) => {
                const ad = batchDate(a.expiryDate);
                const bd = batchDate(b.expiryDate);
                if (!ad && !bd) return cleanString(a.batchId).localeCompare(cleanString(b.batchId));
                if (!ad) return 1;
                if (!bd) return -1;
                return ad.getTime() - bd.getTime();
            })
            .map((row) => formatBatch(admin, row)),
        allocations,
        appliedQuantity: quantity - remaining,
        clamped: remaining > 0.0001,
    };
}

function restoreAllocations(admin, rows, allocations, fallbackQuantity, branchId, ingredientData, sourceType, sourceId) {
    const next = rows.map((row) => ({ ...row }));
    const restored = [];
    const shelfLifeDays = Number(ingredientData.shelfLifeDays) > 0 ? Math.round(Number(ingredientData.shelfLifeDays)) : null;

    for (const raw of asArray(allocations)) {
        const allocation = asMap(raw);
        const quantity = safePositiveNumber(allocation.quantity);
        if (quantity <= 0) continue;
        const batchId = cleanString(allocation.batchId, 180);
        const existing = next.find((row) => batchId && cleanString(row.batchId) === batchId);
        if (existing) {
            existing.quantity = safePositiveNumber(existing.quantity) + quantity;
            existing.initialQuantity = Math.max(safePositiveNumber(existing.initialQuantity), existing.quantity);
            restored.push(formatAllocation(admin, existing, quantity));
        } else {
            const receivedAt = batchDate(allocation.receivedAt) || new Date();
            let expiryDate = batchDate(allocation.expiryDate);
            const batchShelfLife = allocation.shelfLifeDaysSnapshot != null && Number(allocation.shelfLifeDaysSnapshot) > 0
                ? Math.round(Number(allocation.shelfLifeDaysSnapshot))
                : shelfLifeDays;
            if (!expiryDate && batchShelfLife) {
                expiryDate = new Date(receivedAt.getTime() + batchShelfLife * 86400000);
            }
            const vendorBatchNumber = cleanString(allocation.vendorBatchNumber || allocation.lotNumber, 180);
            const row = {
                batchId: batchId || `${branchId}_${sourceType}_${sourceId || Date.now()}`,
                ...(vendorBatchNumber ? { vendorBatchNumber } : {}),
                quantity,
                initialQuantity: quantity,
                receivedAt,
                ...(expiryDate ? { expiryDate } : {}),
                ...(batchShelfLife ? { shelfLifeDaysSnapshot: batchShelfLife } : {}),
                sourceType: allocation.sourceType || sourceType,
                sourceId: allocation.sourceId || sourceId || "",
                unit: allocation.unit || ingredientData.unit || "",
                costPerUnit: safePositiveNumber(allocation.costPerUnit, safePositiveNumber(ingredientData.costPerUnit)),
                status: allocation.status || (expiryDate ? "active" : "unknown_expiry"),
            };
            next.push(row);
            restored.push(formatAllocation(admin, row, quantity));
        }
    }
    if (restored.length === 0 && fallbackQuantity > 0) {
        const receivedAt = new Date();
        const fallbackExpiry = batchDate(ingredientData.expiryDate) || (shelfLifeDays ? new Date(receivedAt.getTime() + shelfLifeDays * 86400000) : null);
        const row = {
            batchId: `${branchId}_${sourceType}_${sourceId || Date.now()}`,
            quantity: fallbackQuantity,
            initialQuantity: fallbackQuantity,
            receivedAt,
            ...(fallbackExpiry ? { expiryDate: fallbackExpiry } : {}),
            ...(shelfLifeDays ? { shelfLifeDaysSnapshot: shelfLifeDays } : {}),
            sourceType,
            sourceId: sourceId || "",
            unit: ingredientData.unit || "",
            costPerUnit: safePositiveNumber(ingredientData.costPerUnit),
            status: fallbackExpiry ? "active" : "unknown_expiry",
            ...(fallbackExpiry ? {} : { warning: "Expiry date is unknown. This stock is not orderable." }),
        };
        next.push(row);
        restored.push(formatAllocation(admin, row, fallbackQuantity));
    }
    // Strict FEFO: Destination batches must always be sorted by earliest expiry
    next.sort((a, b) => {
        const ad = batchDate(a.expiryDate);
        const bd = batchDate(b.expiryDate);
        if (!ad && !bd) return cleanString(a.batchId).localeCompare(cleanString(b.batchId));
        if (!ad) return 1;
        if (!bd) return -1;
        return ad.getTime() - bd.getTime();
    });
    return {
        batches: next.filter((row) => safePositiveNumber(row.quantity) > 0).map((row) => formatBatch(admin, row)),
        allocations: restored,
        appliedQuantity: restored.reduce((sum, row) => sum + safePositiveNumber(row.quantity), 0),
    };
}

function allowedReportSectionsForFeatures(features) {
    const reports = asMap(features.reports);
    const allowed = new Set();
    if (reports.enabled === true && reports.sales_report === true) SALES_REPORT_SECTIONS.forEach((key) => allowed.add(key));
    if (reports.enabled === true && reports.finance_report === true) FINANCE_REPORT_SECTIONS.forEach((key) => allowed.add(key));
    if (reports.enabled === true && reports.operations_report === true) OPERATIONS_REPORT_SECTIONS.forEach((key) => allowed.add(key));
    return allowed;
}

function assertKnownReportSections(sectionKeys) {
    const valid = new Set(Object.keys(REPORT_SECTION_LABELS));
    return sectionKeys.filter((key) => valid.has(key));
}

function makeHttpsError(ctx, code, message, reason, extra = {}) {
    return new ctx.HttpsError(code, message, { reason, ...extra });
}

function toHttpsError(ctx, error, fallbackReason = "operation_failed") {
    if (error instanceof ctx.HttpsError) return error;
    if (error?.code && error?.details) return error;
    const message = cleanString(error?.message || error, 500) || "The action could not be completed. Please retry.";
    ctx.logger.error("[RecoveredFunction] Unhandled error", { reason: fallbackReason, message });
    return new ctx.HttpsError("internal", message, { reason: fallbackReason });
}

async function requireStaff(ctx, request, action) {
    if (!request.auth) {
        throw makeHttpsError(ctx, "unauthenticated", "Authentication required.", "auth_required", { action });
    }
    const staff = await ctx.loadCallableStaffData(request.auth);
    const data = staff?.data || {};
    if (!staff || data.isActive === false || lower(data.status || "active") === "inactive") {
        throw makeHttpsError(ctx, "permission-denied", "Active staff profile required.", "staff_inactive", { action });
    }
    return {
        staff,
        staffData: data,
        actor: actorSummary(request, staff, ctx.normalizeStaffRole),
    };
}

function assertBranchAccess(ctx, staffData, branchIds, action) {
    const cleanBranchIds = ctx.normalizeIdList(branchIds);
    if (cleanBranchIds.length === 0) {
        throw makeHttpsError(ctx, "invalid-argument", "Select a branch and try again.", "missing_branch", { action });
    }
    if (!branchAccessAllowed(staffData, cleanBranchIds, ctx.normalizeStaffRole, ctx.normalizeIdList)) {
        throw makeHttpsError(ctx, "permission-denied", "You can only work with assigned branches.", "branch_denied", { action });
    }
    return cleanBranchIds;
}

function callable(ctx, exports, name, handler, options = {}) {
    const opts = { region: ctx.GCP_LOCATION, maxInstances: options.maxInstances || 2 };
    if (process.env.COMPUTE_SERVICE_ACCOUNT) {
        opts.serviceAccount = process.env.COMPUTE_SERVICE_ACCOUNT;
    }
    exports[name] = ctx.onCall(opts, async (request) => {
        await ctx.requireServerFunctionFeature(name);
        try {
            return await handler(request);
        } catch (error) {
            throw toHttpsError(ctx, error, `${name}_failed`);
        }
    });
}

function lowCpuOptions(ctx, overrides = {}) {
    // If a 'document' is specified this is a Firestore trigger.
    // The trigger region must match the Firestore database region (me-central1),
    // NOT the function runtime region (us-central1).
    const region = overrides.document
        ? (ctx.FIRESTORE_TRIGGER_REGION || ctx.GCP_LOCATION)
        : ctx.GCP_LOCATION;
    const base = {
        region,
        maxInstances: 1,
        cpu: "gcf_gen1",
    };
    if (process.env.COMPUTE_SERVICE_ACCOUNT) {
        base.serviceAccount = process.env.COMPUTE_SERVICE_ACCOUNT;
    }
    return {
        ...base,
        ...overrides,
    };
}

let _recoveredTaskOAuthClient = null;
function getRecoveredTaskOAuthClient() {
    if (!_recoveredTaskOAuthClient) {
        const { OAuth2Client } = require("google-auth-library");
        _recoveredTaskOAuthClient = new OAuth2Client();
    }
    return _recoveredTaskOAuthClient;
}

async function verifyRecoveredTaskAuth(ctx, req, res, functionName) {
    if (req.method !== "POST") {
        res.status(405).json({ error: "method_not_allowed" });
        return false;
    }
    const authHeader = String(req.headers?.authorization || req.get?.("authorization") || "").trim();
    if (!authHeader.startsWith("Bearer ")) {
        if (process.env.FUNCTIONS_EMULATOR === "true") {
            ctx.logger?.warn?.(`[DEV] ${functionName} called without auth in emulator`);
            return true;
        }
        ctx.logger?.error?.(`🔒 SECURITY: Unauthorized access attempt to ${functionName}`, {
            ip: req.ip || req.headers?.["x-forwarded-for"],
        });
        res.status(401).json({ error: "unauthorized" });
        return false;
    }
    const token = authHeader.substring(7).trim();
    if (token.split(".").length !== 3) {
        res.status(401).json({ error: "invalid_token_format" });
        return false;
    }
    if (process.env.FUNCTIONS_EMULATOR === "true") {
        return true;
    }
    try {
        const location = ctx.GCP_LOCATION;
        const expectedAudience = `https://${location}-${ctx.GCP_PROJECT_ID}.cloudfunctions.net/${functionName}`;
        const expectedEmail = String(
            process.env.SERVICE_ACCOUNT_EMAIL || `${ctx.GCP_PROJECT_ID}@appspot.gserviceaccount.com`
        ).trim().toLowerCase();
        const ticket = await getRecoveredTaskOAuthClient().verifyIdToken({
            idToken: token,
            audience: expectedAudience,
        });
        const payload = ticket.getPayload() || {};
        const tokenEmail = String(payload.email || "").trim().toLowerCase();
        if (payload.email_verified !== true || (expectedEmail && tokenEmail !== expectedEmail)) {
            ctx.logger?.error?.(`🔒 SECURITY: OIDC identity mismatch for ${functionName}`, {
                tokenEmail,
                emailVerified: payload.email_verified === true,
            });
            res.status(403).json({ error: "forbidden" });
            return false;
        }
        return true;
    } catch (err) {
        ctx.logger?.error?.(`🔒 SECURITY: OIDC verification failed for ${functionName}`, {
            error: err?.message || String(err),
        });
        res.status(401).json({ error: "unauthorized" });
        return false;
    }
}

async function enqueueHttpTask(ctx, functionName, body, delaySeconds = 0) {
    const client = getRecoveredCloudTasksClient();
    const queueName = process.env.RECOVERED_FUNCTIONS_QUEUE_NAME || process.env.ASSIGNMENT_QUEUE_NAME || "assignment-timeout-queue";
    const location = ctx.GCP_LOCATION;
    const url = `https://${location}-${ctx.GCP_PROJECT_ID}.cloudfunctions.net/${functionName}`;
    const serviceAccountEmail = process.env.SERVICE_ACCOUNT_EMAIL || `${ctx.GCP_PROJECT_ID}@appspot.gserviceaccount.com`;
    const parent = client.queuePath(ctx.GCP_PROJECT_ID, location, queueName);
    await client.createTask({
        parent,
        task: {
            httpRequest: {
                httpMethod: "POST",
                url,
                headers: { "Content-Type": "application/json" },
                body: Buffer.from(JSON.stringify(body || {})).toString("base64"),
                oidcToken: { serviceAccountEmail, audience: url },
            },
            scheduleTime: { seconds: Math.floor(Date.now() / 1000) + Math.max(0, delaySeconds) },
        },
    });
}

async function resolveFallbackRecipeId(ctx, menuItemId) {
    if (!menuItemId) return "";
    const snap = await ctx.db.collection("recipes")
        .where("linkedMenuItemId", "==", menuItemId)
        .limit(1)
        .get();
    return snap.empty ? "" : snap.docs[0].id;
}

async function processInventoryOperation(ctx, orderId, operationId) {
    const orderRef = ctx.db.collection("Orders").doc(orderId);
    const operationRef = orderRef.collection("inventoryOperations").doc(operationId);
    const opSnap = await operationRef.get();
    if (!opSnap.exists) return { skipped: true, reason: "operation_not_found" };
    const opData = opSnap.data() || {};
    if (["applied", "skipped"].includes(lower(opData.status))) return { alreadyHandled: true, status: opData.status };

    if (!(await ctx.serverFunctionFeatureEnabled("processOrderInventoryDeductionTask"))) {
        await operationRef.set({
            status: "skipped",
            skipReason: "recipe_stock_control_disabled",
            updatedAt: ctx.FieldValue.serverTimestamp(),
        }, { merge: true });
        return { skipped: true, reason: "recipe_stock_control_disabled" };
    }

    await operationRef.set({
        status: "running",
        startedAt: ctx.FieldValue.serverTimestamp(),
        updatedAt: ctx.FieldValue.serverTimestamp(),
    }, { merge: true });

    const orderSnap = await orderRef.get();
    if (!orderSnap.exists) {
        await operationRef.set({
            status: "failed",
            errorMessage: "Order was not found.",
            updatedAt: ctx.FieldValue.serverTimestamp(),
        }, { merge: true });
        return { failed: true, reason: "order_not_found" };
    }

    const order = orderSnap.data() || {};
    if (order.inventoryDeducted === true && opData.isAdjustment !== true) {
        await operationRef.set({
            status: "skipped",
            skipReason: "order_already_deducted",
            updatedAt: ctx.FieldValue.serverTimestamp(),
        }, { merge: true });
        return { skipped: true, reason: "order_already_deducted" };
    }

    const preOrderData = orderSnap.data() || {};
    const branchId = cleanString(opData.branchId || primaryBranchFromData(preOrderData, ctx.normalizeIdList), 120);
    const lineIds = new Set(ctx.normalizeIdList(opData.lineIds));
    const preRawItems = asArray(preOrderData.items || preOrderData.orderItems).filter((item) => {
        if (!lineIds.size) return true;
        return lineIds.has(cleanString(asMap(item).lineId, 180));
    });

    // Resolve fallback recipe IDs outside the transaction (query reads).
    const fallbackRecipeByMenuId = new Map();
    const candidateMenuIds = new Set();
    const candidateRecipeIds = new Set();
    for (const rawItem of preRawItems) {
        const item = asMap(rawItem);
        const menuItemId = cleanString(item.menuItemId || item.itemId || item.productId, 180);
        if (menuItemId) candidateMenuIds.add(menuItemId);
        const itemRecipeId = cleanString(item.recipeId, 180);
        if (itemRecipeId) candidateRecipeIds.add(itemRecipeId);
        const rawAddons = asArray(item.addons || item.addOns || item.modifiers || item.extras || item.selectedAddOns);
        for (const rawAddon of rawAddons) {
            const addon = asMap(rawAddon);
            const addonId = cleanString(addon.id || addon.addonId || addon.menuItemId, 180);
            const addonRecipeId = cleanString(addon.recipeId, 180);
            if (addonRecipeId) candidateRecipeIds.add(addonRecipeId);
            else if (addonId && !fallbackRecipeByMenuId.has(addonId)) {
                const resolved = await resolveFallbackRecipeId(ctx, addonId);
                if (resolved) {
                    fallbackRecipeByMenuId.set(addonId, resolved);
                    candidateRecipeIds.add(resolved);
                }
            }
        }
        if (menuItemId && !itemRecipeId && !fallbackRecipeByMenuId.has(menuItemId)) {
            const resolved = await resolveFallbackRecipeId(ctx, menuItemId);
            if (resolved) {
                fallbackRecipeByMenuId.set(menuItemId, resolved);
                candidateRecipeIds.add(resolved);
            }
        }
    }

    let finalResult = { applied: false, movementCount: 0, warnings: [] };
    await ctx.db.runTransaction(async (tx) => {
        // ── PHASE 1: ALL READS INSIDE TRANSACTION (eliminates TOCTOU race) ──
        const freshOp = await tx.get(operationRef);
        const freshStatus = lower(freshOp.data()?.status);
        if (freshStatus === "applied" || freshStatus === "skipped") {
            finalResult = { skipped: true, reason: freshStatus };
            return;
        }

        const freshOrder = await tx.get(orderRef);
        if (!freshOrder.exists) {
            tx.set(operationRef, { status: "failed", errorMessage: "Order was not found.", updatedAt: ctx.FieldValue.serverTimestamp() }, { merge: true });
            finalResult = { failed: true, reason: "order_not_found" };
            return;
        }
        const orderData = freshOrder.data() || {};
        if (orderData.inventoryDeducted === true && opData.isAdjustment !== true) {
            tx.set(operationRef, {
                status: "skipped",
                skipReason: "order_already_deducted",
                updatedAt: ctx.FieldValue.serverTimestamp(),
            }, { merge: true });
            finalResult = { skipped: true, reason: "order_already_deducted" };
            return;
        }

        const rawItems = asArray(orderData.items || orderData.orderItems).filter((item) => {
            if (!lineIds.size) return true;
            return lineIds.has(cleanString(asMap(item).lineId, 180));
        });
        for (const rawItem of rawItems) {
            const item = asMap(rawItem);
            const mid = cleanString(item.menuItemId || item.itemId || item.productId, 180);
            if (mid) candidateMenuIds.add(mid);
            const rid = cleanString(item.recipeId, 180);
            if (rid) candidateRecipeIds.add(rid);
        }

        const menuSnaps = new Map();
        for (const mid of candidateMenuIds) {
            const snap = await tx.get(ctx.db.collection("menu_items").doc(mid));
            menuSnaps.set(mid, snap);
            const mRecipeId = snap.exists ? cleanString(snap.data()?.recipeId, 180) : "";
            if (mRecipeId) candidateRecipeIds.add(mRecipeId);
        }

        const recipeSnaps = new Map();
        const candidateIngredientIds = new Set();
        for (const rid of candidateRecipeIds) {
            const rSnap = await tx.get(ctx.db.collection("recipes").doc(rid));
            recipeSnaps.set(rid, rSnap);
            if (rSnap.exists) {
                for (const rawLine of asArray(rSnap.data()?.ingredients)) {
                    const ingId = cleanString(asMap(rawLine).ingredientId, 180);
                    if (ingId) candidateIngredientIds.add(ingId);
                }
            }
        }

        const ingredientSnaps = new Map();
        for (const ingId of candidateIngredientIds) {
            ingredientSnaps.set(ingId, await tx.get(ctx.db.collection("ingredients").doc(ingId)));
        }

        // ── PHASE 2: PURE COMPUTATION ON FRESH TRANSACTIONAL SNAPSHOTS ──
        const warnings = [];
        const movementWrites = [];
        const ingredientUpdates = new Map();
        const operationBatchAllocations = {};

        function deductFromRecipe(recipeId, multiplier, itemMeta) {
            if (!recipeId) return;
            const recipeSnap = recipeSnaps.get(recipeId);
            if (!recipeSnap || !recipeSnap.exists) {
                warnings.push(`Recipe ${recipeId} was not found.`);
                return;
            }
            const recipe = recipeSnap.data() || {};
            for (const rawLine of asArray(recipe.ingredients)) {
                const line = asMap(rawLine);
                const ingredientId = cleanString(line.ingredientId, 180);
                const recipeQty = safePositiveNumber(line.quantity);
                if (!ingredientId || recipeQty <= 0) continue;
                const ingSnap = ingredientSnaps.get(ingredientId);
                if (!ingSnap || !ingSnap.exists) {
                    warnings.push(`Ingredient ${ingredientId} was not found.`);
                    continue;
                }
                const ing = ingSnap.data() || {};
                const ingUnit = cleanString(ing.unit, 80);
                let requiredQty = recipeQty * multiplier;
                const converted = convertUnit(requiredQty, cleanString(line.unit, 80), ingUnit);
                if (converted === null) {
                    warnings.push(`Cannot convert ${line.unit || "-"} to ${ingUnit || "-"} for ${ing.name || ingredientId}.`);
                    continue;
                }
                requiredQty = converted;
                const rawYield = Number(line.yieldPercent ?? ing.yieldPercent ?? 100);
                const effectiveYield = rawYield > 0 && rawYield <= 100 ? rawYield / 100.0 : 1.0;
                requiredQty = requiredQty / effectiveYield;
                if (requiredQty <= 0) continue;

                const existing = ingredientUpdates.get(ingredientId) || {
                    ref: ingSnap.ref,
                    data: ing,
                    before: safePositiveNumber(asMap(ing.branchStocks)[branchId]),
                    after: safePositiveNumber(asMap(ing.branchStocks)[branchId]),
                    batches: ing.isPerishable === true ? batchesForBranch(ing, branchId) : null,
                };

                let effectiveQty = requiredQty;
                let batchAllocations = [];
                if (ing.isPerishable === true) {
                    const mutation = consumeFifo(ctx.admin, existing.batches || [], requiredQty);
                    effectiveQty = mutation.appliedQuantity;
                    existing.batches = mutation.batches;
                    batchAllocations = mutation.allocations;
                    if (mutation.clamped || effectiveQty + 0.0001 < requiredQty) {
                        warnings.push(`Perishable stock for ${ing.name || ingredientId} was clamped to usable batches.`);
                    }
                    if (batchAllocations.length) {
                        operationBatchAllocations[ingredientId] = [
                            ...(operationBatchAllocations[ingredientId] || []),
                            ...batchAllocations,
                        ];
                    }
                }

                const after = Math.max(0, existing.after - effectiveQty);
                movementWrites.push({
                    branchIds: [branchId],
                    ingredientId,
                    ingredientName: cleanString(ing.name || ingredientId, 180),
                    movementType: "order_deduction",
                    operationId: `${operationId}_${itemMeta.index}_${itemMeta.addonKey || "base"}_${ingredientId}`,
                    sourceType: "order_inventory",
                    sourceScreen: "qr_order",
                    quantity: -effectiveQty,
                    unit: ingUnit,
                    balanceBefore: existing.after,
                    balanceAfter: after,
                    referenceId: orderId,
                    batchKey: cleanString(opData.batchKey || operationId, 120),
                    itemIndex: itemMeta.index,
                    menuItemId: itemMeta.menuItemId,
                    recipeId,
                    reason: itemMeta.isAddon ? "Order addon deduction" : "Order inventory deduction",
                    ...(requiredQty !== effectiveQty ? { requestedQuantity: requiredQty } : {}),
                    ...(batchAllocations.length ? { batchAllocations } : {}),
                    recordedBy: cleanString(opData.source || orderData.source || "order", 120),
                    createdAt: ctx.FieldValue.serverTimestamp(),
                });
                existing.after = after;
                ingredientUpdates.set(ingredientId, existing);
            }
        }

        for (let index = 0; index < rawItems.length; index += 1) {
            const item = asMap(rawItems[index]);
            const menuItemId = cleanString(item.menuItemId || item.itemId || item.productId, 180);
            const itemQty = item.quantity === undefined || item.quantity === null || item.quantity === ""
                ? 1
                : safePositiveNumber(item.quantity, 0);
            if (!menuItemId) {
                warnings.push(`Line ${index + 1}: missing menu item id.`);
                continue;
            }
            if (itemQty <= 0) continue;
            const menuSnap = menuSnaps.get(menuItemId);
            const menu = menuSnap?.exists ? menuSnap.data() || {} : {};
            const recipeId = cleanString(item.recipeId, 180) ||
                cleanString(menu.recipeId, 180) ||
                fallbackRecipeByMenuId.get(menuItemId) || "";
            if (!recipeId) {
                warnings.push(`${cleanString(item.name || item.itemName || menu.name || menuItemId, 120)} has no recipe.`);
            } else {
                deductFromRecipe(recipeId, itemQty, { index, menuItemId, isAddon: false });
            }

            const rawAddons = asArray(item.addons || item.addOns || item.modifiers || item.extras || item.selectedAddOns);
            for (let aIdx = 0; aIdx < rawAddons.length; aIdx += 1) {
                const addon = asMap(rawAddons[aIdx]);
                const addonId = cleanString(addon.id || addon.addonId || addon.menuItemId, 180);
                const addonRecipeId = cleanString(addon.recipeId, 180) ||
                    (addonId ? (fallbackRecipeByMenuId.get(addonId) || "") : "");
                if (!addonRecipeId) continue;
                const addonQty = safePositiveNumber(addon.count || addon.quantity || addon.qty || 1, 1);
                if (addonQty <= 0) continue;
                deductFromRecipe(addonRecipeId, itemQty * addonQty, {
                    index,
                    menuItemId: addonId || menuItemId,
                    addonKey: `addon_${aIdx}_${addonId || "item"}`,
                    isAddon: true,
                });
            }
        }

        // ── PHASE 3: SINGLE UPDATE PER INGREDIENT DOC ──
        for (const entry of ingredientUpdates.values()) {
            const update = {
                [`branchStocks.${branchId}`]: entry.after,
                updatedAt: ctx.FieldValue.serverTimestamp(),
            };
            if (entry.batches) update[`branchExpiryBatches.${branchId}`] = entry.batches;
            tx.update(entry.ref, update);
        }
        for (const movement of movementWrites) {
            tx.set(ctx.db.collection("stock_movements").doc(), movement);
            tx.set(ctx.db.collection("ingredient_usage_history").doc(), {
                ingredientId: movement.ingredientId,
                ingredientName: movement.ingredientName,
                menuItemId: movement.menuItemId,
                menuItemName: cleanString(asMap(rawItems[movement.itemIndex]).name || asMap(rawItems[movement.itemIndex]).itemName, 180),
                quantity: -movement.quantity,
                unit: movement.unit,
                orderId,
                branchIds: [branchId],
                movementType: "order_deduction",
                recordedBy: movement.recordedBy,
                recipeId: movement.recipeId,
                createdAt: ctx.FieldValue.serverTimestamp(),
            });
        }
        tx.set(operationRef, {
            status: warnings.length ? "applied_with_warnings" : "applied",
            applied: true,
            movementCount: movementWrites.length,
            warnings,
            batchAllocationsByIngredient: operationBatchAllocations,
            appliedAt: ctx.FieldValue.serverTimestamp(),
            updatedAt: ctx.FieldValue.serverTimestamp(),
        }, { merge: true });
        tx.set(orderRef, {
            inventoryDeductionStatus: warnings.length ? "applied_with_warnings" : "applied",
            inventoryDeductedAt: ctx.FieldValue.serverTimestamp(),
            inventoryDeducted: true,
            inventoryDeductionWarnings: warnings,
        }, { merge: true });
        finalResult = { applied: true, movementCount: movementWrites.length, warnings };
    });

    return finalResult;
}

async function processReportJob(ctx, jobId) {
    const jobRef = ctx.db.collection("report_export_jobs").doc(jobId);
    const jobSnap = await jobRef.get();
    if (!jobSnap.exists) return { missing: true };
    const job = jobSnap.data() || {};
    if (lower(job.status) === "completed") return { alreadyHandled: true };

    await jobRef.set({
        status: "running",
        progressLabel: "Collecting report data...",
        startedAt: ctx.FieldValue.serverTimestamp(),
        updatedAt: ctx.FieldValue.serverTimestamp(),
    }, { merge: true });

    try {
        const dateRange = asMap(job.dateRange);
        const start = toDate(dateRange.start);
        const end = toDate(dateRange.end);
        if (!start || !end || end < start) throw new Error("Invalid report date range.");
        const branchIds = ctx.normalizeIdList(job.branchIds);
        const sectionKeys = assertKnownReportSections(ctx.normalizeIdList(job.sectionKeys));
        if (!sectionKeys.length) throw new Error("No valid report sections were selected.");

        const orderSnap = await ctx.db.collection("Orders")
            .where("timestamp", ">=", ctx.admin.firestore.Timestamp.fromDate(start))
            .where("timestamp", "<=", ctx.admin.firestore.Timestamp.fromDate(end))
            .limit(5000)
            .get();
        const orderTypeFilter = lower(job.orderTypeFilter || "all");
        const statusFilter = lower(job.statusFilter || "all");
        const orders = orderSnap.docs
            .map((doc) => ({ id: doc.id, ...doc.data() }))
            .filter((order) => {
                if (!branchIds.length) return true;
                const orderBranches = ctx.normalizeIdList(order.branchIds);
                return orderBranches.some((branchId) => branchIds.includes(branchId));
            })
            .filter((order) => {
                if (!orderTypeFilter || orderTypeFilter === "all") return true;
                const type = lower(order.orderType || order.Order_type || order.type).replace(/[-\s]+/g, "_");
                return type === orderTypeFilter.replace(/[-\s]+/g, "_");
            })
            .filter((order) => {
                if (!statusFilter || statusFilter === "all") return true;
                const st = lower(order.status || order.orderStatus).replace(/[-\s]+/g, "_");
                return st === statusFilter.replace(/[-\s]+/g, "_");
            });

        const format = lower(job.format) === "xlsx" || lower(job.format) === "excel" ? "xlsx" : "pdf";
        const fileName = `report_exports/${jobId}.${format}`;
        const bucket = ctx.admin.storage().bucket();
        let buffer;
        let contentType;
        if (format === "xlsx") {
            buffer = await buildReportWorkbookBuffer(sectionKeys, orders, job, start, end);
            contentType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";
        } else {
            buffer = await buildReportPdfBuffer(sectionKeys, orders, job, start, end);
            contentType = "application/pdf";
        }
        const file = bucket.file(fileName);
        await file.save(buffer, {
            resumable: false,
            metadata: { contentType },
        });
        let downloadUrl = "";
        try {
            const [signedUrl] = await file.getSignedUrl({
                action: "read",
                expires: Date.now() + 7 * 24 * 60 * 60 * 1000,
            });
            downloadUrl = signedUrl;
        } catch (error) {
            await jobRef.set({
                status: "failed",
                progressLabel: "Report file was generated, but the download link could not be created.",
                errorMessage: "Report download link could not be created. Retry the export after link signing is restored.",
                storagePath: fileName,
                updatedAt: ctx.FieldValue.serverTimestamp(),
                failedAt: ctx.FieldValue.serverTimestamp(),
            }, { merge: true });
            return { failed: true, reason: "signed_url_failed" };
        }
        await jobRef.set({
            status: "completed",
            progressLabel: "Report ready.",
            storagePath: fileName,
            downloadUrl,
            expiresAt: ctx.admin.firestore.Timestamp.fromDate(new Date(Date.now() + 7 * 24 * 60 * 60 * 1000)),
            completedAt: ctx.FieldValue.serverTimestamp(),
            updatedAt: ctx.FieldValue.serverTimestamp(),
        }, { merge: true });
        return { completed: true, jobId };
    } catch (error) {
        await jobRef.set({
            status: "failed",
            progressLabel: "Report failed.",
            errorMessage: "Report failed. Retry with fewer sections or a shorter date range.",
            internalError: cleanString(error?.message || error, 500),
            failedAt: ctx.FieldValue.serverTimestamp(),
            updatedAt: ctx.FieldValue.serverTimestamp(),
        }, { merge: true });
        return { failed: true };
    }
}

function buildReportPdfBuffer(sectionKeys, orders, job, start, end) {
    const PDFDocument = require("pdfkit");
    return new Promise((resolve, reject) => {
        const doc = new PDFDocument({ margin: 36, size: "A4" });
        const chunks = [];
        doc.on("data", (chunk) => chunks.push(chunk));
        doc.on("end", () => resolve(Buffer.concat(chunks)));
        doc.on("error", reject);

        doc.fillColor("#4527A0").fontSize(22).text("Chowking Report Export", { align: "left" });
        doc.moveDown(0.3);
        doc.fillColor("#4B5563").fontSize(10).text(`Range: ${start.toISOString().slice(0, 10)} to ${end.toISOString().slice(0, 10)}`);
        doc.text(`Sections: ${sectionKeys.map((key) => REPORT_SECTION_LABELS[key] || key).join(", ")}`);
        doc.text(`Orders scanned: ${orders.length}`);
        doc.moveDown();

        const billable = orders.filter((o) => !["cancelled", "refunded", "voided"].includes(lower(o.status || o.orderStatus)));
        const totalRevenue = billable.reduce((sum, o) => sum + safePositiveNumber(o.totalAmount || o.total || o.subtotal), 0);
        const paidCount = billable.filter((o) => lower(o.paymentStatus) === "paid" || o.isPaid === true || lower(o.status) === "paid").length;
        const kpis = [
            ["Revenue", `QAR ${roundMoney(totalRevenue).toFixed(2)}`],
            ["Orders", String(orders.length)],
            ["Billable", String(billable.length)],
            ["Paid", String(paidCount)],
        ];
        const startY = doc.y;
        kpis.forEach(([label, value], index) => {
            const x = 36 + index * 125;
            doc.roundedRect(x, startY, 112, 52, 8).stroke("#E5E7EB");
            doc.fillColor("#6B7280").fontSize(8).text(label, x + 10, startY + 10, { width: 92 });
            doc.fillColor("#111827").fontSize(12).text(value, x + 10, startY + 27, { width: 92 });
        });
        doc.y = startY + 72;

        for (const sectionKey of sectionKeys) {
            if (doc.y > 700) doc.addPage();
            doc.fillColor("#4527A0").fontSize(14).text(REPORT_SECTION_LABELS[sectionKey] || sectionKey);
            doc.moveDown(0.4);
            const rows = orders.slice(0, 40).map((o) => [
                cleanString(o.orderNumber || o.dailyOrderNumber || o.id, 30),
                cleanString(o.tableName || o.orderType || o.Order_type || "-", 28),
                cleanString(o.status || o.orderStatus || "-", 22),
                `QAR ${roundMoney(o.totalAmount || o.total || o.subtotal).toFixed(2)}`,
            ]);
            drawPdfTable(doc, ["Order", "Type/Table", "Status", "Total"], rows);
            if (orders.length > 40) {
                doc.fillColor("#6B7280").fontSize(9).text(`Showing first 40 rows of ${orders.length}. Use Excel for the full detail export.`);
            }
            doc.moveDown();
        }
        doc.fillColor("#9CA3AF").fontSize(8).text("Generated by Chowking Admin", 36, 790, { align: "center" });
        doc.end();
    });
}

function drawPdfTable(doc, headers, rows) {
    const widths = [120, 150, 120, 100];
    let y = doc.y;
    doc.roundedRect(36, y, 500, 22, 4).fill("#4527A0");
    let x = 42;
    doc.fillColor("#FFFFFF").fontSize(8);
    headers.forEach((header, index) => {
        doc.text(header, x, y + 7, { width: widths[index] - 6 });
        x += widths[index];
    });
    y += 24;
    doc.fillColor("#111827").fontSize(8);
    for (const row of rows) {
        if (y > 760) {
            doc.addPage();
            y = 36;
        }
        x = 42;
        doc.rect(36, y - 2, 500, 20).stroke("#EEF2F7");
        row.forEach((cell, index) => {
            doc.text(cell, x, y + 3, { width: widths[index] - 6, ellipsis: true });
            x += widths[index];
        });
        y += 20;
    }
    doc.y = y + 4;
}

async function buildReportWorkbookBuffer(sectionKeys, orders, job, start, end) {
    const ExcelJS = require("exceljs");
    const workbook = new ExcelJS.Workbook();
    workbook.creator = "Chowking Admin";
    workbook.created = new Date();
    const summary = workbook.addWorksheet("Summary");
    summary.addRows([
        ["Chowking Report Export"],
        ["Range", `${start.toISOString().slice(0, 10)} to ${end.toISOString().slice(0, 10)}`],
        ["Sections", sectionKeys.join(", ")],
        ["Orders", orders.length],
    ]);
    for (const sectionKey of sectionKeys) {
        const sheet = workbook.addWorksheet((REPORT_SECTION_LABELS[sectionKey] || sectionKey).slice(0, 31));
        sheet.columns = [
            { header: "Order", key: "order", width: 18 },
            { header: "Branch", key: "branch", width: 20 },
            { header: "Type/Table", key: "type", width: 20 },
            { header: "Status", key: "status", width: 16 },
            { header: "Payment", key: "payment", width: 16 },
            { header: "Total", key: "total", width: 14 },
        ];
        orders.forEach((o) => sheet.addRow({
            order: o.orderNumber || o.dailyOrderNumber || o.id,
            branch: asArray(o.branchIds).join(", "),
            type: o.tableName || o.orderType || o.Order_type || "-",
            status: o.status || o.orderStatus || "-",
            payment: o.paymentStatus || (o.isPaid ? "paid" : "unpaid"),
            total: roundMoney(o.totalAmount || o.total || o.subtotal),
        }));
    }
    return workbook.xlsx.writeBuffer();
}

function normalizeTransferItems(items) {
    return asArray(items).map((item, index) => {
        const row = asMap(item);
        const itemType = cleanString(row.itemType || TRANSFER_ITEM_TYPE.ingredient, 40);
        const quantity = safePositiveNumber(row.quantity);
        if (quantity <= 0) throw new Error(`Item ${index + 1}: quantity must be greater than 0.`);
        if (itemType === TRANSFER_ITEM_TYPE.dish) {
            const menuItemId = cleanString(row.menuItemId, 180);
            if (!menuItemId) throw new Error(`Item ${index + 1}: menu item is required.`);
            return {
                itemType: TRANSFER_ITEM_TYPE.dish,
                menuItemId,
                itemName: cleanString(row.itemName || row.menuItemName || row.name, 180),
                quantity,
                unit: cleanString(row.unit || "portions", 80),
                pricePerUnit: safePositiveNumber(row.pricePerUnit || row.costPerUnit),
            };
        }
        const ingredientId = cleanString(row.ingredientId, 180);
        if (!ingredientId) throw new Error(`Item ${index + 1}: ingredient is required.`);
        return {
            itemType: TRANSFER_ITEM_TYPE.ingredient,
            ingredientId,
            ingredientName: cleanString(row.ingredientName || row.name, 180),
            quantity,
            unit: cleanString(row.unit || "pieces", 80),
            costPerUnit: safePositiveNumber(row.costPerUnit),
        };
    });
}

function ingredientQuantities(items) {
    const totals = new Map();
    for (const item of items) {
        if (item.itemType !== TRANSFER_ITEM_TYPE.ingredient) continue;
        totals.set(item.ingredientId, (totals.get(item.ingredientId) || 0) + safePositiveNumber(item.quantity));
    }
    return totals;
}

function transferBranchIds(data) {
    return [cleanString(data.sourceBranchId, 120), cleanString(data.destinationBranchId, 120)].filter(Boolean);
}

async function createStockTransfer(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "ckCreateTransfer");
    const data = request.data || {};
    const sourceBranchId = cleanString(data.sourceBranchId, 120);
    const destinationBranchId = cleanString(data.destinationBranchId, 120);
    assertBranchAccess(ctx, staffData, [sourceBranchId, destinationBranchId], "ckCreateTransfer");
    if (!sourceBranchId || !destinationBranchId || sourceBranchId === destinationBranchId) {
        throw makeHttpsError(ctx, "invalid-argument", "Choose different source and destination branches.", "invalid_transfer_branches");
    }
    const items = normalizeTransferItems(data.items);
    if (!items.length) throw makeHttpsError(ctx, "invalid-argument", "Transfer must contain at least one item.", "missing_transfer_items");

    const transferRef = ctx.db.collection("stock_transfers").doc();
    const [sourceSnap, destSnap] = await Promise.all([
        ctx.db.collection("Branch").doc(sourceBranchId).get(),
        ctx.db.collection("Branch").doc(destinationBranchId).get(),
    ]);
    if (!sourceSnap.exists || !destSnap.exists) {
        throw makeHttpsError(ctx, "not-found", "One of the selected branches was not found.", "branch_not_found");
    }
    const sourceBranch = sourceSnap.data() || {};
    const destBranch = destSnap.data() || {};
    const transferType = cleanString(data.transferType || "ingredient_transfer", 80);
    if (transferType === "branch_request") {
        if (sourceBranch.isCentralKitchen !== true) {
            throw makeHttpsError(ctx, "invalid-argument", "Branch requests must be sourced from a central kitchen.", "invalid_branch_request_source");
        }
        if (destBranch.isCentralKitchen === true) {
            throw makeHttpsError(ctx, "invalid-argument", "Branch requests must be sent to a regular branch.", "invalid_branch_request_destination");
        }
    }
    const transferNumber = `TR-${new Date().toISOString().slice(0, 10).replace(/-/g, "")}-${transferRef.id.slice(0, 5).toUpperCase()}`;
    const totalCost = roundMoney(items.reduce((sum, item) => sum + item.quantity * (item.costPerUnit || item.pricePerUnit || 0), 0));
    await transferRef.set({
        transferNumber,
        sourceBranchId,
        sourceBranchName: cleanString(data.sourceBranchName || sourceBranch.name || sourceBranchId, 180),
        sourceIsCentralKitchen: sourceBranch.isCentralKitchen === true,
        destinationBranchId,
        destinationBranchName: cleanString(data.destinationBranchName || destBranch.name || destinationBranchId, 180),
        destinationIsCentralKitchen: destBranch.isCentralKitchen === true,
        transferType,
        status: CK_STATUS.pending,
        items,
        totalCost,
        notes: cleanString(data.notes, 1000),
        branchIds: [sourceBranchId, destinationBranchId],
        createdBy: cleanString(data.createdBy || actor.email || actor.name, 180),
        createdByUid: actor.uid,
        createdAt: ctx.FieldValue.serverTimestamp(),
        updatedAt: ctx.FieldValue.serverTimestamp(),
        lastStatusChangedAt: ctx.FieldValue.serverTimestamp(),
    });
    return { transferId: transferRef.id, transferNumber, status: CK_STATUS.pending };
}

async function approveDispatchTransfer(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "ckApproveDispatchTransfer");
    const transferId = cleanString(request.data?.transferId, 180);
    if (!transferId) throw makeHttpsError(ctx, "invalid-argument", "Transfer id is required.", "missing_transfer_id");
    const transferRef = ctx.db.collection("stock_transfers").doc(transferId);
    let result = {};
    await ctx.db.runTransaction(async (tx) => {
        const transferSnap = await tx.get(transferRef);
        if (!transferSnap.exists) throw makeHttpsError(ctx, "not-found", "Transfer was not found.", "transfer_not_found");
        const transfer = transferSnap.data() || {};
        assertBranchAccess(ctx, staffData, transferBranchIds(transfer), "ckApproveDispatchTransfer");
        const status = cleanString(transfer.status, 80);
        if (status === CK_STATUS.inTransit || status === CK_STATUS.received) {
            result = { alreadyHandled: true, status };
            return;
        }
        if (status !== CK_STATUS.pending) {
            throw makeHttpsError(ctx, "failed-precondition", "Only pending transfers can be dispatched.", "invalid_transfer_status");
        }
        const sourceBranchId = cleanString(transfer.sourceBranchId, 120);
        const destBranchId = cleanString(transfer.destinationBranchId, 120);
        const items = normalizeTransferItems(transfer.items);
        const qtyByIngredient = ingredientQuantities(items);
        const ingredientSnaps = new Map();
        for (const ingredientId of qtyByIngredient.keys()) {
            ingredientSnaps.set(ingredientId, await tx.get(ctx.db.collection("ingredients").doc(ingredientId)));
        }
        const batchAllocationsByIngredient = {};
        for (const [ingredientId, quantity] of qtyByIngredient.entries()) {
            const ingSnap = ingredientSnaps.get(ingredientId);
            if (!ingSnap?.exists) throw makeHttpsError(ctx, "not-found", "Ingredient was not found.", "ingredient_not_found", { ingredientId });
            const ing = ingSnap.data() || {};
            const branchStocks = asMap(ing.branchStocks);
            const sourceStock = safePositiveNumber(branchStocks[sourceBranchId]);
            const destStock = safePositiveNumber(branchStocks[destBranchId]);
            const isBatchManaged = ing.isPerishable === true ||
                Number(ing.shelfLifeDays) > 0 ||
                Boolean(ing.expiryDate) ||
                asArray(asMap(ing.branchExpiryBatches)[sourceBranchId]).length > 0;
            const usable = isBatchManaged ? usableBatchQuantity(batchesForBranch(ing, sourceBranchId)) : sourceStock;
            if (usable + 0.0001 < quantity) {
                throw makeHttpsError(ctx, "failed-precondition", `Insufficient stock for transfer (${cleanString(ing.name || ingredientId, 80)}). Available: ${usable.toFixed(2)}, requested: ${quantity.toFixed(2)}`, "insufficient_stock", { ingredientId });
            }
            const update = {
                [`branchStocks.${sourceBranchId}`]: Math.max(0, sourceStock - quantity),
                [`branchInTransitStocks.${destBranchId}`]: ctx.FieldValue.increment(quantity),
                updatedAt: ctx.FieldValue.serverTimestamp(),
            };
            let allocations = [];
            if (isBatchManaged) {
                const mutation = consumeFifo(ctx.admin, batchesForBranch(ing, sourceBranchId), quantity);
                if (mutation.appliedQuantity + 0.0001 < quantity) {
                    throw makeHttpsError(ctx, "failed-precondition", `Insufficient usable perishable stock for transfer (${cleanString(ing.name || ingredientId, 80)}).`, "insufficient_stock", { ingredientId });
                }
                update[`branchExpiryBatches.${sourceBranchId}`] = mutation.batches;
                allocations = mutation.allocations;
                batchAllocationsByIngredient[ingredientId] = allocations;
            }
            tx.update(ctx.db.collection("ingredients").doc(ingredientId), update);
            tx.set(ctx.db.collection("stock_movements").doc(), {
                branchIds: [sourceBranchId],
                relatedBranchIds: [sourceBranchId, destBranchId],
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName,
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName,
                ingredientId,
                ingredientName: cleanString(ing.name || ingredientId, 180),
                movementType: "transfer_out",
                itemType: TRANSFER_ITEM_TYPE.ingredient,
                quantity: -quantity,
                balanceBefore: sourceStock,
                balanceAfter: Math.max(0, sourceStock - quantity),
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber,
                counterpartBranchId: destBranchId,
                counterpartBranchName: transfer.destinationBranchName,
                reason: `Stock transfer to ${transfer.destinationBranchName || destBranchId}`,
                ...(allocations.length ? { batchAllocations: allocations } : {}),
                recordedBy: cleanString(request.data?.approvedBy || actor.email || actor.name, 180),
                createdAt: ctx.FieldValue.serverTimestamp(),
            });
            tx.set(ctx.db.collection("stock_movements").doc(), {
                branchIds: [destBranchId],
                relatedBranchIds: [sourceBranchId, destBranchId],
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName,
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName,
                ingredientId,
                ingredientName: cleanString(ing.name || ingredientId, 180),
                movementType: "transfer_in_transit",
                itemType: TRANSFER_ITEM_TYPE.ingredient,
                quantity,
                balanceBefore: destStock,
                balanceAfter: destStock,
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber,
                counterpartBranchId: sourceBranchId,
                counterpartBranchName: transfer.sourceBranchName,
                reason: `Stock dispatched from ${transfer.sourceBranchName || sourceBranchId}`,
                ...(allocations.length ? { batchAllocations: allocations } : {}),
                recordedBy: cleanString(request.data?.approvedBy || actor.email || actor.name, 180),
                createdAt: ctx.FieldValue.serverTimestamp(),
            });
        }
        for (const item of items.filter((row) => row.itemType === TRANSFER_ITEM_TYPE.dish)) {
            tx.set(ctx.db.collection("stock_movements").doc(), {
                branchIds: [sourceBranchId],
                relatedBranchIds: [sourceBranchId, destBranchId],
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName,
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName,
                menuItemId: item.menuItemId,
                ingredientName: item.itemName,
                movementType: "dish_transfer_out",
                itemType: TRANSFER_ITEM_TYPE.dish,
                quantity: -item.quantity,
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber,
                recordedBy: cleanString(request.data?.approvedBy || actor.email || actor.name, 180),
                createdAt: ctx.FieldValue.serverTimestamp(),
            });
        }
        tx.update(transferRef, {
            status: CK_STATUS.inTransit,
            approvedBy: cleanString(request.data?.approvedBy || actor.email || actor.name, 180),
            approvedAt: ctx.FieldValue.serverTimestamp(),
            dispatchedAt: ctx.FieldValue.serverTimestamp(),
            batchAllocationsByIngredient,
            updatedAt: ctx.FieldValue.serverTimestamp(),
            lastStatusChangedAt: ctx.FieldValue.serverTimestamp(),
        });
        result = { transferId, status: CK_STATUS.inTransit };
    });
    return result;
}

async function receiveTransfer(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "ckReceiveTransfer");
    const transferId = cleanString(request.data?.transferId, 180);
    if (!transferId) throw makeHttpsError(ctx, "invalid-argument", "Transfer id is required.", "missing_transfer_id");
    const transferRef = ctx.db.collection("stock_transfers").doc(transferId);
    let result = {};
    await ctx.db.runTransaction(async (tx) => {
        const transferSnap = await tx.get(transferRef);
        if (!transferSnap.exists) throw makeHttpsError(ctx, "not-found", "Transfer was not found.", "transfer_not_found");
        const transfer = transferSnap.data() || {};
        assertBranchAccess(ctx, staffData, transferBranchIds(transfer), "ckReceiveTransfer");
        const status = cleanString(transfer.status, 80);
        if (status === CK_STATUS.received) {
            result = { alreadyHandled: true, status };
            return;
        }
        if (status !== CK_STATUS.inTransit) {
            throw makeHttpsError(ctx, "failed-precondition", "Only in-transit transfers can be received.", "invalid_transfer_status");
        }
        const sourceBranchId = cleanString(transfer.sourceBranchId, 120);
        const destBranchId = cleanString(transfer.destinationBranchId, 120);
        const items = normalizeTransferItems(transfer.items);
        const qtyByIngredient = ingredientQuantities(items);
        for (const [ingredientId, quantity] of qtyByIngredient.entries()) {
            const ingRef = ctx.db.collection("ingredients").doc(ingredientId);
            const ingSnap = await tx.get(ingRef);
            if (!ingSnap.exists) throw makeHttpsError(ctx, "not-found", "Ingredient was not found.", "ingredient_not_found", { ingredientId });
            const ing = ingSnap.data() || {};
            const branchStocks = asMap(ing.branchStocks);
            const branchInTransit = asMap(ing.branchInTransitStocks);
            const destStock = safePositiveNumber(branchStocks[destBranchId]);
            const inTransit = safePositiveNumber(branchInTransit[destBranchId]);
            if (inTransit + 0.0001 < quantity) {
                throw makeHttpsError(ctx, "failed-precondition", "In-transit stock is lower than the received quantity.", "in_transit_stock_mismatch", { ingredientId });
            }
            const update = {
                [`branchInTransitStocks.${destBranchId}`]: Math.max(0, inTransit - quantity),
                [`branchStocks.${destBranchId}`]: destStock + quantity,
                updatedAt: ctx.FieldValue.serverTimestamp(),
            };
            let allocations = [];
            const transferAllocations = asArray(asMap(transfer.batchAllocationsByIngredient)[ingredientId]);
            const isBatchManaged = ing.isPerishable === true ||
                Number(ing.shelfLifeDays) > 0 ||
                Boolean(ing.expiryDate) ||
                transferAllocations.length > 0;
            if (isBatchManaged) {
                const restored = restoreAllocations(
                    ctx.admin,
                    batchesForBranch(ing, destBranchId),
                    transferAllocations,
                    quantity,
                    destBranchId,
                    ing,
                    "transfer_in",
                    transferId,
                );
                update[`branchExpiryBatches.${destBranchId}`] = restored.batches;
                allocations = restored.allocations;
            }
            tx.update(ingRef, update);
            tx.set(ctx.db.collection("stock_movements").doc(), {
                branchIds: [destBranchId],
                relatedBranchIds: [sourceBranchId, destBranchId],
                sourceBranchId,
                sourceBranchName: transfer.sourceBranchName,
                destinationBranchId: destBranchId,
                destinationBranchName: transfer.destinationBranchName,
                ingredientId,
                ingredientName: cleanString(ing.name || ingredientId, 180),
                movementType: "transfer_in",
                itemType: TRANSFER_ITEM_TYPE.ingredient,
                quantity,
                balanceBefore: destStock,
                balanceAfter: destStock + quantity,
                referenceId: transferId,
                transferId,
                transferNumber: transfer.transferNumber,
                counterpartBranchId: sourceBranchId,
                counterpartBranchName: transfer.sourceBranchName,
                reason: `Stock received from ${transfer.sourceBranchName || sourceBranchId}`,
                ...(allocations.length ? { batchAllocations: allocations } : {}),
                recordedBy: cleanString(request.data?.receivedBy || actor.email || actor.name, 180),
                createdAt: ctx.FieldValue.serverTimestamp(),
            });
        }
        tx.update(transferRef, {
            status: CK_STATUS.received,
            receivedBy: cleanString(request.data?.receivedBy || actor.email || actor.name, 180),
            receivedAt: ctx.FieldValue.serverTimestamp(),
            receiveNotes: cleanString(request.data?.notes, 1000),
            updatedAt: ctx.FieldValue.serverTimestamp(),
            lastStatusChangedAt: ctx.FieldValue.serverTimestamp(),
        });
        result = { transferId, status: CK_STATUS.received };
    });
    return result;
}

async function cancelTransfer(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "ckCancelTransfer");
    const transferId = cleanString(request.data?.transferId, 180);
    if (!transferId) throw makeHttpsError(ctx, "invalid-argument", "Transfer id is required.", "missing_transfer_id");
    const transferRef = ctx.db.collection("stock_transfers").doc(transferId);
    let result = {};
    await ctx.db.runTransaction(async (tx) => {
        const transferSnap = await tx.get(transferRef);
        if (!transferSnap.exists) throw makeHttpsError(ctx, "not-found", "Transfer was not found.", "transfer_not_found");
        const transfer = transferSnap.data() || {};
        assertBranchAccess(ctx, staffData, transferBranchIds(transfer), "ckCancelTransfer");
        const status = cleanString(transfer.status, 80);
        if (status === CK_STATUS.cancelled) {
            result = { alreadyHandled: true, status };
            return;
        }
        if (status === CK_STATUS.received) {
            throw makeHttpsError(ctx, "failed-precondition", "Received transfers cannot be cancelled.", "transfer_already_received");
        }
        const sourceBranchId = cleanString(transfer.sourceBranchId, 120);
        const destBranchId = cleanString(transfer.destinationBranchId, 120);
        const items = normalizeTransferItems(transfer.items);
        const qtyByIngredient = ingredientQuantities(items);
        if (status === CK_STATUS.inTransit) {
            for (const [ingredientId, quantity] of qtyByIngredient.entries()) {
                const ingRef = ctx.db.collection("ingredients").doc(ingredientId);
                const ingSnap = await tx.get(ingRef);
                if (!ingSnap.exists) continue;
                const ing = ingSnap.data() || {};
                const sourceStock = safePositiveNumber(asMap(ing.branchStocks)[sourceBranchId]);
                const destInTransit = safePositiveNumber(asMap(ing.branchInTransitStocks)[destBranchId]);
                const update = {
                    [`branchStocks.${sourceBranchId}`]: sourceStock + quantity,
                    [`branchInTransitStocks.${destBranchId}`]: Math.max(0, destInTransit - quantity),
                    updatedAt: ctx.FieldValue.serverTimestamp(),
                };
                let allocations = [];
                if (ing.isPerishable === true) {
                    const restored = restoreAllocations(
                        ctx.admin,
                        batchesForBranch(ing, sourceBranchId),
                        asArray(asMap(transfer.batchAllocationsByIngredient)[ingredientId]),
                        quantity,
                        sourceBranchId,
                        ing,
                        "transfer_cancel_rollback",
                        transferId,
                    );
                    update[`branchExpiryBatches.${sourceBranchId}`] = restored.batches;
                    allocations = restored.allocations;
                }
                tx.update(ingRef, update);
                tx.set(ctx.db.collection("stock_movements").doc(), {
                    branchIds: [sourceBranchId],
                    relatedBranchIds: [sourceBranchId, destBranchId],
                    sourceBranchId,
                    sourceBranchName: transfer.sourceBranchName,
                    destinationBranchId: destBranchId,
                    destinationBranchName: transfer.destinationBranchName,
                    ingredientId,
                    ingredientName: cleanString(ing.name || ingredientId, 180),
                    movementType: "transfer_rollback",
                    itemType: TRANSFER_ITEM_TYPE.ingredient,
                    quantity,
                    balanceBefore: sourceStock,
                    balanceAfter: sourceStock + quantity,
                    referenceId: transferId,
                    transferId,
                    transferNumber: transfer.transferNumber,
                    reason: `Transfer ${transfer.transferNumber || transferId} cancelled - stock restored`,
                    ...(allocations.length ? { batchAllocations: allocations } : {}),
                    recordedBy: cleanString(request.data?.cancelledBy || actor.email || actor.name, 180),
                    createdAt: ctx.FieldValue.serverTimestamp(),
                });
            }
        }
        tx.update(transferRef, {
            status: CK_STATUS.cancelled,
            cancelledBy: cleanString(request.data?.cancelledBy || actor.email || actor.name, 180),
            cancelledByUid: actor.uid,
            cancelledAt: ctx.FieldValue.serverTimestamp(),
            cancelReason: cleanString(request.data?.reason || "Cancelled by staff", 500),
            updatedAt: ctx.FieldValue.serverTimestamp(),
            lastStatusChangedAt: ctx.FieldValue.serverTimestamp(),
        });
        result = { transferId, status: CK_STATUS.cancelled };
    });
    return result;
}

function emailRegexValid(value) {
    return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(cleanString(value, 260));
}

function buildSupplierMail(supplier, subject, body, senderName) {
    const supplierName = cleanString(supplier.companyName || supplier.name || "Supplier", 180);
    const contactName = cleanString(supplier.contactPerson || supplierName, 180);
    const escapeHtml = (v) => String(v || "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    const escapedBody = escapeHtml(cleanString(body, 6000)).replace(/\n/g, "<br>");
    const safeSubject = escapeHtml(cleanString(subject, 180));
    const safeSender = escapeHtml(cleanString(senderName, 160));
    const safeSupplier = escapeHtml(supplierName);
    const safeContact = escapeHtml(contactName);
    return {
        html: `<!doctype html><html lang="en"><body style="margin:0;padding:0;background:#F3F4F6;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Arial,Helvetica,sans-serif;color:#111827;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#F3F4F6;padding:28px 12px;"><tr><td align="center"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:640px;background:#FFFFFF;border:1px solid #E5E7EB;border-radius:8px;border-collapse:separate;overflow:hidden;"><tr><td style="height:4px;background:#B91C1C;font-size:0;line-height:0;">&nbsp;</td></tr><tr><td style="padding:22px 26px 16px 26px;border-bottom:1px solid #E5E7EB;"><div style="font-size:11px;font-weight:700;letter-spacing:1.1px;text-transform:uppercase;color:#B91C1C;">Procurement</div><h1 style="margin:4px 0 0 0;font-size:20px;line-height:1.3;color:#111827;">${safeSubject}</h1></td></tr><tr><td style="padding:22px 26px;"><p style="margin:0 0 14px 0;font-size:15px;color:#111827;">Dear <strong>${safeContact}</strong>,</p><div style="font-size:14px;line-height:1.65;color:#374151;margin:0 0 20px 0;">${escapedBody}</div><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#F9FAFB;border:1px solid #E5E7EB;border-radius:6px;border-collapse:collapse;"><tr><td style="padding:10px 14px;font-size:12px;color:#6B7280;">Supplier: <strong style="color:#111827;">${safeSupplier}</strong></td></tr></table></td></tr><tr><td style="padding:13px 26px;background:#F9FAFB;border-top:1px solid #E5E7EB;font-size:12px;color:#6B7280;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;"><tr><td>Sent by ${safeSender}</td><td align="right" style="white-space:nowrap;">Powered by Qore ERP</td></tr></table></td></tr></table></td></tr></table></body></html>`,
        text: `Dear ${contactName},\n\n${cleanString(body, 6000)}\n\nSupplier: ${supplierName}\nSent by ${cleanString(senderName, 160)}\nPowered by Qore ERP`,
    };
}

async function createMailDoc(ctx, mailPayload, meta = {}) {
    const ref = ctx.db.collection("mail").doc();
    const base = asMap(mailPayload);
    const branchIds = ctx.normalizeIdList(meta.branchIds?.length ? meta.branchIds : base.branchIds);
    const requestedByEmail = cleanString(meta.requestedByEmail || base.requestedByEmail || "", 260).toLowerCase();
    const replyTo = cleanString(meta.replyTo || base.replyTo || requestedByEmail || "", 260).toLowerCase();
    const branchName = cleanString(meta.branchName || base.branchName || "", 120);
    const fromName = cleanString(meta.fromName || base.fromName || "", 120);
    await ref.set({
        ...base,
        ...(branchIds.length ? { branchIds } : {}),
        ...(requestedByEmail && emailRegexValid(requestedByEmail) ? { requestedByEmail } : {}),
        ...(replyTo && emailRegexValid(replyTo) ? { replyTo } : {}),
        ...(branchName ? { branchName } : {}),
        ...(fromName ? { fromName } : {}),
        createdAt: ctx.FieldValue.serverTimestamp(),
        source: "qore_admin",
    }, { merge: true });
    return ref.id;
}

async function supplierSendOrRequestEmail(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "supplierSendOrRequestEmail");
    const data = request.data || {};
    const supplierId = cleanString(data.supplierId, 180);
    const to = cleanString(data.to, 260).toLowerCase();
    const subject = cleanString(data.subject, 180);
    const body = cleanString(data.body, 6000);
    if (!supplierId || !emailRegexValid(to) || !subject || !body) {
        throw makeHttpsError(ctx, "invalid-argument", "Email details are incomplete.", "invalid_email_payload");
    }
    const supplierSnap = await ctx.db.collection("suppliers").doc(supplierId).get();
    if (!supplierSnap.exists) throw makeHttpsError(ctx, "not-found", "Supplier was not found.", "supplier_not_found");
    const supplier = supplierSnap.data() || {};
    const branchIds = ctx.normalizeIdList(supplier.branchIds);
    if (branchIds.length) assertBranchAccess(ctx, staffData, branchIds, "supplierSendOrRequestEmail");
    const mail = buildSupplierMail(supplier, subject, body, actor.name);
    const replyTo = emailRegexValid(data.replyTo) ? cleanString(data.replyTo, 260).toLowerCase() : actor.email;
    const branchName = cleanString(data.branchName || "", 120);
    const fromName = cleanString(data.fromName || "", 120);
    const payload = {
        to,
        message: { subject, html: mail.html, text: mail.text },
        ...(branchIds.length ? { branchIds } : {}),
        ...(replyTo ? { replyTo } : {}),
        ...(actor.email ? { requestedByEmail: actor.email } : {}),
        ...(branchName ? { branchName } : {}),
        ...(fromName ? { fromName } : {}),
    };
    const direct = staffCanApprove(actor.role);
    const requestRef = ctx.db.collection("supplier_email_requests").doc();
    let mailDocumentId = "";
    if (direct) {
        mailDocumentId = await createMailDoc(ctx, payload, {
            branchIds,
            replyTo,
            requestedByEmail: actor.email,
            branchName,
            fromName,
        });
    }
    await requestRef.set({
        supplierId,
        supplierName: cleanString(supplier.companyName || supplier.name || "", 180),
        branchIds,
        to,
        subject,
        bodyText: body,
        htmlPreview: mail.html,
        textPreview: mail.text,
        mailPayload: payload,
        status: direct ? "sent" : "pending_approval",
        requestedByName: actor.name,
        requestedByEmail: actor.email,
        requestedByUid: actor.uid,
        ...(direct ? { reviewedByName: actor.name, reviewedByEmail: actor.email, sentAt: ctx.FieldValue.serverTimestamp(), mailDocumentId } : {}),
        createdAt: ctx.FieldValue.serverTimestamp(),
        updatedAt: ctx.FieldValue.serverTimestamp(),
    });
    return { requestId: requestRef.id, status: direct ? "sent" : "pending_approval", mailDocumentId };
}

async function reviewEmailRequest(ctx, request, kind, approved) {
    const name = kind === "po" ? (approved ? "poApproveEmailRequest" : "poRejectEmailRequest") : (approved ? "supplierApproveEmailRequest" : "supplierRejectEmailRequest");
    const { staffData, actor } = await requireStaff(ctx, request, name);
    if (!staffCanApprove(actor.role)) {
        throw makeHttpsError(ctx, "permission-denied", "Only admins or managers can review email requests.", "email_review_denied");
    }
    const collection = kind === "po" ? "po_email_requests" : "supplier_email_requests";
    const requestId = cleanString(request.data?.requestId, 180);
    if (!requestId) throw makeHttpsError(ctx, "invalid-argument", "Request id is required.", "missing_request_id");
    const ref = ctx.db.collection(collection).doc(requestId);
    const snap = await ref.get();
    if (!snap.exists) throw makeHttpsError(ctx, "not-found", "Email request was not found.", "email_request_not_found");
    const row = snap.data() || {};
    const branchIds = ctx.normalizeIdList(row.branchIds);
    if (branchIds.length) assertBranchAccess(ctx, staffData, branchIds, name);
    if (lower(row.status) === "sent" || lower(row.status) === "rejected") {
        return { requestId, status: row.status, alreadyHandled: true, mailDocumentId: row.mailDocumentId || "" };
    }
    if (!approved) {
        const reason = cleanString(request.data?.reason || "Rejected by admin", 500);
        await ref.set({
            status: "rejected",
            reviewedByName: actor.name,
            reviewedByEmail: actor.email,
            rejectionReason: reason,
            rejectedAt: ctx.FieldValue.serverTimestamp(),
            updatedAt: ctx.FieldValue.serverTimestamp(),
        }, { merge: true });
        return { requestId, status: "rejected" };
    }
    const payload = asMap(row.mailPayload);
    if (!payload.to || !asMap(payload.message).subject) {
        throw makeHttpsError(ctx, "failed-precondition", "Stored email request is incomplete.", "invalid_email_payload");
    }
    const mailDocumentId = await createMailDoc(ctx, payload, {
        branchIds,
        replyTo: cleanString(row.replyTo || row.requestedByEmail || actor.email || "", 260).toLowerCase(),
        requestedByEmail: cleanString(row.requestedByEmail || actor.email || "", 260).toLowerCase(),
        branchName: cleanString(row.branchName || "", 120),
        fromName: cleanString(row.fromName || "", 120),
    });
    await ref.set({
        status: "sent",
        reviewedByName: actor.name,
        reviewedByEmail: actor.email,
        sentAt: ctx.FieldValue.serverTimestamp(),
        mailDocumentId,
        updatedAt: ctx.FieldValue.serverTimestamp(),
    }, { merge: true });
    return { requestId, status: "sent", mailDocumentId };
}

async function poSendOrRequestEmail(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "poSendOrRequestEmail");
    const data = request.data || {};
    const poId = cleanString(data.poId, 180);
    const to = cleanString(data.to, 260).toLowerCase();
    const subject = cleanString(data.subject, 180);
    if (!poId || !emailRegexValid(to) || !subject) {
        throw makeHttpsError(ctx, "invalid-argument", "Purchase order email details are incomplete.", "invalid_email_payload");
    }
    const poSnap = await ctx.db.collection("purchase_orders").doc(poId).get();
    const poData = poSnap.exists ? poSnap.data() || {} : {};
    const branchIds = ctx.normalizeIdList(poData.branchIds?.length ? poData.branchIds : data.branchIds);
    if (branchIds.length) assertBranchAccess(ctx, staffData, branchIds, "poSendOrRequestEmail");
    const mailPayload = asMap(data.mailPayload);
    if (!mailPayload.to || !asMap(mailPayload.message).subject) {
        throw makeHttpsError(ctx, "invalid-argument", "Mail payload is incomplete.", "invalid_email_payload");
    }
    const direct = staffCanApprove(actor.role);
    const requestedByEmail = cleanString(data.requestedByEmail || actor.email, 260).toLowerCase();
    const replyTo = cleanString(data.replyTo || mailPayload.replyTo || requestedByEmail, 260).toLowerCase();
    const branchName = cleanString(data.branchName || poData.branchName || "", 120);
    const fromName = cleanString(data.fromName || mailPayload.fromName || "", 120);
    const ref = ctx.db.collection("po_email_requests").doc();
    let mailDocumentId = "";
    if (direct) {
        mailDocumentId = await createMailDoc(ctx, mailPayload, {
            branchIds,
            replyTo,
            requestedByEmail,
            branchName,
            fromName,
        });
    }
    await ref.set({
        poId,
        poNumber: cleanString(data.poNumber || poData.poNumber || poId, 120),
        branchIds,
        supplierId: cleanString(data.supplierId || poData.supplierId, 180),
        supplierName: cleanString(data.supplierName || poData.supplierName, 180),
        to,
        subject,
        htmlPreview: cleanString(data.htmlPreview || asMap(mailPayload.message).html || "", 20000),
        textPreview: cleanString(data.textPreview || asMap(mailPayload.message).text || "", 12000),
        mailPayload,
        attachmentUrls: asArray(data.attachmentUrls).map((url) => cleanString(url, 1000)).filter(Boolean),
        attachments: asArray(data.attachments).map(asMap),
        includePdf: data.includePdf === true,
        status: direct ? "sent" : "pending_approval",
        requestedById: cleanString(data.requestedById || actor.id, 180),
        requestedByUid: cleanString(data.requestedByUid || actor.uid, 180),
        requestedByName: cleanString(data.requestedByName || actor.name, 180),
        requestedByEmail: cleanString(data.requestedByEmail || actor.email, 180),
        ...(direct ? { reviewedByName: actor.name, reviewedByEmail: actor.email, sentAt: ctx.FieldValue.serverTimestamp(), mailDocumentId } : {}),
        createdAt: ctx.FieldValue.serverTimestamp(),
        updatedAt: ctx.FieldValue.serverTimestamp(),
    });
    return { requestId: ref.id, status: direct ? "sent" : "pending_approval", mailDocumentId };
}

async function writeOffExpiredBatch(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "inventoryWriteOffExpiredBatch");
    const ingredientId = cleanString(request.data?.ingredientId, 180);
    const branchId = cleanString(request.data?.branchId, 120);
    const batchId = cleanString(request.data?.batchId, 180);
    if (!ingredientId || !branchId || !batchId) throw makeHttpsError(ctx, "invalid-argument", "Expired stock row is incomplete.", "missing_expired_stock_row");
    assertBranchAccess(ctx, staffData, [branchId], "inventoryWriteOffExpiredBatch");
    const operationId = safeDocId(`expired_${ingredientId}_${branchId}_${batchId}`, "expired_writeoff");
    const wasteRef = ctx.db.collection("waste_entries").doc(operationId);
    let alreadyHandled = false;
    await ctx.db.runTransaction(async (tx) => {
        const existingWaste = await tx.get(wasteRef);
        if (existingWaste.exists) {
            alreadyHandled = true;
            return;
        }
        const ingRef = ctx.db.collection("ingredients").doc(ingredientId);
        const ingSnap = await tx.get(ingRef);
        if (!ingSnap.exists) throw makeHttpsError(ctx, "not-found", "Ingredient was not found.", "ingredient_not_found");
        const ing = ingSnap.data() || {};
        const branchStocks = asMap(ing.branchStocks);
        const stockBefore = safePositiveNumber(branchStocks[branchId]);
        const batches = batchesForBranch(ing, branchId);
        const target = batches.find((row) => cleanString(row.batchId) === batchId);
        const requestedQty = target
            ? safePositiveNumber(target?.quantity)
            : safePositiveNumber(request.data?.quantity);
        const actualDeducted = Math.min(stockBefore, requestedQty);

        // Robust multi-tier unit cost resolution:
        const clientUnitCost = safePositiveNumber(request.data?.unitCost);
        const batchUnitCost = target
            ? safePositiveNumber(target.costPerUnit || target.unitCost || target.cost || target.pricePerUnit)
            : 0;
        const ingDefaultUnitCost = safePositiveNumber(
            ing.costPerUnit || ing.unitCost || ing.cost || ing.costPrice || ing.purchasePrice
        );
        const unitCost = clientUnitCost > 0
            ? clientUnitCost
            : (batchUnitCost > 0 ? batchUnitCost : ingDefaultUnitCost);

        const clientEstimatedLoss = safePositiveNumber(request.data?.estimatedLoss);
        const calculatedLoss = requestedQty * unitCost;
        const estimatedLoss = calculatedLoss > 0
            ? calculatedLoss
            : (clientEstimatedLoss > 0 ? clientEstimatedLoss : 0);

        const isVirtualMissingBatch = batchId.startsWith("expiry_review_batch_") || batchId.endsWith("_missing");
        let wroteOffVirtual = false;
        const nextBatches = batches
            .map((row) => {
                const rowId = cleanString(row.batchId);
                const matches = rowId === batchId || (isVirtualMissingBatch && !wroteOffVirtual && (row.status === "unknown_expiry" || !row.expiryDate));
                if (matches) {
                    wroteOffVirtual = true;
                    return { ...row, quantity: 0 };
                }
                return row;
            })
            .filter((row) => safePositiveNumber(row.quantity) > 0)
            .map((row) => formatBatch(ctx.admin, row));
        tx.update(ingRef, {
            [`branchStocks.${branchId}`]: Math.max(0, stockBefore - actualDeducted),
            [`branchExpiryBatches.${branchId}`]: nextBatches,
            updatedAt: ctx.FieldValue.serverTimestamp(),
        });
        tx.set(wasteRef, {
            itemType: "ingredient",
            itemId: ingredientId,
            ingredientId,
            itemName: cleanString(ing.name || ingredientId, 180),
            branchId,
            branchIds: [branchId],
            targetBranch: branchId,
            batchId,
            quantity: requestedQty,
            actualDeducted,
            unit: cleanString(ing.unit, 80),
            unitCost,
            totalCost: estimatedLoss,
            estimatedLoss,
            reason: "expired",
            reasonNote: "Expired batch write-off",
            wasteDate: ctx.FieldValue.serverTimestamp(),
            recordedBy: cleanString(request.data?.recordedBy || actor.email || actor.name, 180),
            recordedByName: cleanString(request.data?.recordedByName || actor.name, 180),
            recordedByEmail: cleanString(request.data?.recordedByEmail || actor.email, 180),
            recordedByUid: cleanString(request.data?.recordedByUid || actor.uid, 180),
            createdAt: ctx.FieldValue.serverTimestamp(),
            updatedAt: ctx.FieldValue.serverTimestamp(),
            inventoryDeducted: actualDeducted > 0,
            operationId,
            sourceType: "expired_batch_writeoff",
        });
        tx.set(ctx.db.collection("stock_movements").doc(operationId), {
            branchIds: [branchId],
            ingredientId,
            ingredientName: cleanString(ing.name || ingredientId, 180),
            movementType: "waste_writeoff",
            quantity: -actualDeducted,
            unit: cleanString(ing.unit, 80),
            unitCost,
            estimatedLoss,
            balanceBefore: stockBefore,
            balanceAfter: Math.max(0, stockBefore - actualDeducted),
            referenceId: wasteRef.id,
            batchId,
            reason: "Expired stock write-off",
            recordedBy: cleanString(request.data?.recordedBy || actor.email || actor.name, 180),
            createdAt: ctx.FieldValue.serverTimestamp(),
        });
    });
    return { alreadyHandled, operationId };
}

async function resolveExpiryReviewStock(ctx, request) {
    const action = cleanString(request.data?.action, 80);
    if (action === "write_off") return writeOffExpiredBatch(ctx, request);
    const { staffData, actor } = await requireStaff(ctx, request, "inventoryResolveExpiryReviewStock");
    const ingredientId = cleanString(request.data?.ingredientId, 180);
    const branchId = cleanString(request.data?.branchId, 120);
    const batchId = cleanString(request.data?.batchId, 180);
    const expiryDate = toTimestamp(ctx.admin, request.data?.expiryDate);
    if (action !== "assign_expiry" || !ingredientId || !branchId || !batchId || !expiryDate) {
        throw makeHttpsError(ctx, "invalid-argument", "Choose a valid expiry resolution.", "invalid_expiry_review_action");
    }
    assertBranchAccess(ctx, staffData, [branchId], "inventoryResolveExpiryReviewStock");
    await ctx.db.runTransaction(async (tx) => {
        const ingRef = ctx.db.collection("ingredients").doc(ingredientId);
        const ingSnap = await tx.get(ingRef);
        if (!ingSnap.exists) throw makeHttpsError(ctx, "not-found", "Ingredient was not found.", "ingredient_not_found");
        const ing = ingSnap.data() || {};
        const batches = batchesForBranch(ing, branchId);
        const isVirtualMissingBatch = batchId.startsWith("expiry_review_batch_") || batchId.endsWith("_missing");
        let matched = false;
        const next = batches.map((row) => {
            const rowId = cleanString(row.batchId);
            const isMatch = rowId === batchId || (isVirtualMissingBatch && !matched && (row.status === "unknown_expiry" || !row.expiryDate));
            if (!isMatch) return formatBatch(ctx.admin, row);
            matched = true;
            return formatBatch(ctx.admin, { ...row, expiryDate: expiryDate.toDate(), status: "active", warning: "" });
        });
        if (!matched) {
            const qty = safePositiveNumber(request.data?.quantity) || safePositiveNumber(asMap(ing.branchStocks)[branchId]) || 1;
            next.push(formatBatch(ctx.admin, {
                batchId: isVirtualMissingBatch ? `batch_${branchId}_${Date.now()}` : batchId,
                quantity: qty,
                initialQuantity: qty,
                receivedAt: new Date(),
                expiryDate: expiryDate.toDate(),
                unit: cleanString(ing.unit, 80),
                costPerUnit: safePositiveNumber(ing.costPerUnit),
                status: "active",
                warning: "",
            }));
        }
        tx.update(ingRef, {
            [`branchExpiryBatches.${branchId}`]: next,
            expiryDate: expiryDate,
            updatedAt: ctx.FieldValue.serverTimestamp(),
        });
        tx.set(ctx.db.collection("stock_movements").doc(safeDocId(`expiry_assign_${ingredientId}_${branchId}_${batchId}`, "expiry_assign")), {
            branchIds: [branchId],
            ingredientId,
            ingredientName: cleanString(ing.name || ingredientId, 180),
            movementType: "expiry_assigned",
            quantity: safePositiveNumber(request.data?.quantity),
            unit: cleanString(ing.unit, 80),
            referenceId: batchId,
            reason: "Expiry date assigned to reviewed stock",
            recordedBy: cleanString(request.data?.recordedBy || actor.email || actor.name, 180),
            createdAt: ctx.FieldValue.serverTimestamp(),
        }, { merge: true });
    });
    return { alreadyHandled: false, status: "resolved" };
}

function computeBranchOpenStatusPayload({
    data = {},
    isOpen = false,
    actorName = "",
    operationId = "",
    Timestamp,
    FieldValue,
}) {
    const schedule = evaluateBranchSchedule({
        timezone: data.timezone,
        workingHours: data.workingHours,
        holidayClosures: data.holidayClosures,
    });
    const isScheduleOpen = schedule.isScheduledOpen;

    let manuallyOpened = false;
    let manuallyClosed = false;
    let statusReason = "";

    if (isScheduleOpen) {
        if (!isOpen) {
            manuallyClosed = true;
            manuallyOpened = false;
            statusReason = "Manually Closed (Override)";
        } else {
            manuallyClosed = false;
            manuallyOpened = false;
            statusReason = schedule.openReason || "Opened (Schedule Active)";
        }
    } else {
        if (isOpen) {
            manuallyOpened = true;
            manuallyClosed = false;
            statusReason = "Manually Opened (Override)";
        } else {
            manuallyClosed = false;
            manuallyOpened = false;
            statusReason = schedule.closedReason || "Closed (Schedule Active)";
        }
    }

    const merged = {
        ...data,
        isOpen,
        manuallyOpened,
        manuallyClosed,
    };
    const transition = getNextScheduleTransition({
        timezone: merged.timezone,
        workingHours: merged.workingHours,
        holidayClosures: merged.holidayClosures,
    });

    const nextTransitionAt = transition?.at?.toJSDate
        ? (Timestamp ? Timestamp.fromDate(transition.at.toJSDate()) : transition.at.toJSDate())
        : (Timestamp ? Timestamp.fromDate(new Date("9999-12-31T23:59:59Z")) : new Date("9999-12-31T23:59:59Z"));

    const updatePayload = {
        isOpen,
        manuallyOpened,
        manuallyClosed,
        isScheduledOpen: isScheduleOpen,
        statusReason,
        lastStatusUpdate: FieldValue?.serverTimestamp ? FieldValue.serverTimestamp() : new Date(),
        statusRevision: FieldValue?.increment ? FieldValue.increment(1) : 1,
        updatedAt: FieldValue?.serverTimestamp ? FieldValue.serverTimestamp() : new Date(),
        statusUpdatedBy: cleanString(actorName, 180),
        statusOperationId: cleanString(operationId, 180),
        nextStatusTransitionAt: nextTransitionAt,
        nextStatusTransitionOpen: transition?.scheduledOpen ?? null,
    };

    return {
        updatePayload,
        isScheduleOpen,
        statusReason,
        nextStatusTransitionAtIso: transition?.at?.toISO?.() || null,
        transition,
    };
}

function registerRecoveredFunctions(exports, ctx) {
    callable(ctx, exports, "branchSetOpenStatus", async (request) => {
        const { staffData, actor } = await requireStaff(ctx, request, "branchSetOpenStatus");
        const branchId = cleanString(request.data?.branchId, 120);
        const isOpen = request.data?.isOpen === true;
        assertBranchAccess(ctx, staffData, [branchId], "branchSetOpenStatus");
        const branchRef = ctx.db.collection("Branch").doc(branchId);
        let previousOpen = false;
        let finalStatusReason = "";
        let finalScheduleOpen = false;
        let finalNextTransitionAtIso = null;

        await ctx.db.runTransaction(async (tx) => {
            const snap = await tx.get(branchRef);
            if (!snap.exists) throw makeHttpsError(ctx, "not-found", "Branch was not found.", "branch_not_found");
            const data = snap.data() || {};
            previousOpen = data.isOpen === true;

            const computed = computeBranchOpenStatusPayload({
                data,
                isOpen,
                actorName: actor.email || actor.name,
                operationId: request.data?.operationId,
                Timestamp: ctx.admin.firestore.Timestamp,
                FieldValue: ctx.FieldValue,
            });

            finalStatusReason = computed.statusReason;
            finalScheduleOpen = computed.isScheduleOpen;
            finalNextTransitionAtIso = computed.nextStatusTransitionAtIso;

            tx.set(branchRef, computed.updatePayload, { merge: true });
        });

        if (previousOpen !== isOpen && ctx.logStatusChange) {
            await ctx.logStatusChange(
                branchRef,
                branchId,
                previousOpen,
                isOpen,
                finalStatusReason,
                actor.email || actor.name
            );
        }

        return {
            branchId,
            isOpen,
            previousOpen,
            isScheduledOpen: finalScheduleOpen,
            statusReason: finalStatusReason,
            nextStatusTransitionAt: finalNextTransitionAtIso,
        };
    });

    callable(ctx, exports, "branchUpdateTimingConfig", async (request) => {
        const { staffData, actor } = await requireStaff(ctx, request, "branchUpdateTimingConfig");
        const branchId = cleanString(request.data?.branchId, 120);
        assertBranchAccess(ctx, staffData, [branchId], "branchUpdateTimingConfig");
        const updates = asMap(request.data?.updates);
        const allowed = {};
        if (updates.timezone !== undefined) allowed.timezone = validateTimezone(cleanString(updates.timezone, 80));
        if (updates.workingHours !== undefined) allowed.workingHours = asMap(updates.workingHours);
        if (updates.holidayClosures !== undefined) allowed.holidayClosures = asArray(updates.holidayClosures).map(asMap).slice(0, 180);
        if (updates.prepTimeMinutes !== undefined || updates.estimatedTime !== undefined) {
            const prepVal = Math.min(240, safePositiveNumber(updates.prepTimeMinutes ?? updates.estimatedTime));
            allowed.prepTimeMinutes = prepVal;
            allowed.estimatedTime = prepVal;
            allowed.estimatedTimeUpdatedAt = ctx.FieldValue.serverTimestamp();
        }
        if (updates.rushMode !== undefined || updates.rushModeEnabled !== undefined) {
            const rushVal = (updates.rushMode ?? updates.rushModeEnabled) === true;
            allowed.rushMode = rushVal;
            allowed.rushModeEnabled = rushVal;
        }
        if (updates.throttleRules !== undefined) {
            allowed.throttleRules = asArray(updates.throttleRules)
                .map(asMap)
                .map((rule) => {
                    const threshold = safePositiveNumber(rule.threshold ?? rule.orderCount);
                    const extraTime = Math.min(240, safePositiveNumber(rule.extraTime ?? rule.extraMinutes ?? rule.prepTimeMinutes));
                    return {
                        threshold,
                        orderCount: threshold,
                        prepTimeMinutes: extraTime,
                        extraTime,
                        extraMinutes: extraTime,
                        label: cleanString(rule.label, 80),
                    };
                })
                .filter((rule) => rule.threshold > 0)
                .sort((a, b) => a.threshold - b.threshold)
                .slice(0, 20);
        }
        if (Object.keys(allowed).length === 0) {
            throw makeHttpsError(ctx, "invalid-argument", "No timing settings were provided.", "missing_timing_updates");
        }
        const branchRef = ctx.db.collection("Branch").doc(branchId);
        const snap = await branchRef.get();
        if (!snap.exists) throw makeHttpsError(ctx, "not-found", "Branch was not found.", "branch_not_found");
        const existingData = snap.data() || {};
        const previousOpen = existingData.isOpen === true;
        const merged = { ...existingData, ...allowed };
        const transition = getNextScheduleTransition({
            timezone: merged.timezone,
            workingHours: merged.workingHours,
            holidayClosures: merged.holidayClosures,
        });
        const schedule = evaluateBranchSchedule({
            timezone: merged.timezone,
            workingHours: merged.workingHours,
            holidayClosures: merged.holidayClosures,
        });
        const nextTransitionAt = transition?.at?.toJSDate 
            ? ctx.admin.firestore.Timestamp.fromDate(transition.at.toJSDate()) 
            : ctx.admin.firestore.Timestamp.fromDate(new Date("9999-12-31T23:59:59Z"));

        const scheduleStatusReason = schedule.isScheduledOpen 
            ? (schedule.openReason || "Opened (Schedule Active)") 
            : (schedule.closedReason || "Closed (Schedule Active)");

        const previousSchedule = evaluateBranchSchedule({
            timezone: existingData.timezone,
            workingHours: existingData.workingHours,
            holidayClosures: existingData.holidayClosures,
        });
        const effectiveNowChanged =
            previousSchedule.isScheduledOpen !== schedule.isScheduledOpen ||
            JSON.stringify(previousSchedule.holidayOverride?.activeHoliday || null) !==
                JSON.stringify(schedule.holidayOverride?.activeHoliday || null);

        const branchUpdatePayload = {
            ...allowed,
            normalizedScheduleTimezone: schedule.timezone,
            scheduleIssues: schedule.issues || [],
            nextStatusTransitionAt: nextTransitionAt,
            nextStatusTransitionOpen: transition?.scheduledOpen ?? null,
            isScheduledOpen: schedule.isScheduledOpen,
            timingUpdatedAt: ctx.FieldValue.serverTimestamp(),
            timingUpdatedBy: actor.email || actor.name,
            statusRevision: ctx.FieldValue.increment(1),
            updatedAt: ctx.FieldValue.serverTimestamp(),
        };

        let newIsOpen = previousOpen;
        const timingScheduleChanged =
            allowed.workingHours !== undefined || allowed.holidayClosures !== undefined;
        // Only overwrite live isOpen & clear manual overrides if today's active schedule
        // actually changed — adding a future holiday must NOT disrupt today's override.
        if (timingScheduleChanged && effectiveNowChanged) {
            newIsOpen = schedule.isScheduledOpen;
            branchUpdatePayload.isOpen = newIsOpen;
            branchUpdatePayload.manuallyOpened = false;
            branchUpdatePayload.manuallyClosed = false;
            branchUpdatePayload.statusReason = scheduleStatusReason;
            branchUpdatePayload.lastStatusUpdate = ctx.FieldValue.serverTimestamp();
            branchUpdatePayload.statusUpdatedBy = actor.email || actor.name;
        } else if (!existingData.manuallyOpened && !existingData.manuallyClosed) {
            branchUpdatePayload.statusReason = scheduleStatusReason;
        }

        await branchRef.set(branchUpdatePayload, { merge: true });

        // Record audit change log in subcollection 'changeLogs'
        const logDescription = cleanString(request.data?.description, 250) || "Updated timing configuration";
        const logActor = actor.name || actor.email || "Staff";
        try {
            await branchRef.collection("changeLogs").add({
                description: logDescription,
                user: logActor,
                usedBy: logActor,
                actorEmail: actor.email || "",
                timestamp: ctx.FieldValue.serverTimestamp(),
                updates: allowed,
                isOpen: newIsOpen,
                isScheduledOpen: schedule.isScheduledOpen,
                statusReason: scheduleStatusReason,
            });
        } catch (logErr) {
            ctx.logger?.warn?.(`[branchUpdateTimingConfig] Could not write to changeLogs: ${logErr.message}`);
        }

        // Record status transition in statusHistory if open status changed
        if (previousOpen !== newIsOpen && ctx.logStatusChange) {
            await ctx.logStatusChange(
                branchRef,
                branchId,
                previousOpen,
                newIsOpen,
                scheduleStatusReason,
                actor.email || actor.name || "Schedule Update"
            );
        }

        return { 
            branchId, 
            updated: true, 
            isOpen: newIsOpen,
            isScheduledOpen: schedule.isScheduledOpen,
            nextStatusTransitionAt: transition?.at?.toISO?.() || null 
        };
    });

    callable(ctx, exports, "orderLifecycleAction", async (request) => {
        const { staffData, actor } = await requireStaff(ctx, request, "orderLifecycleAction");
        const action = cleanString(request.data?.action, 80);
        const orderId = cleanString(request.data?.orderId, 180);
        if (!orderId || !action) throw makeHttpsError(ctx, "invalid-argument", "Order action is incomplete.", "invalid_order_action");
        const orderRef = ctx.db.collection("Orders").doc(orderId);
        let response = {};
        await ctx.db.runTransaction(async (tx) => {
            const snap = await tx.get(orderRef);
            if (!snap.exists) throw makeHttpsError(ctx, "not-found", "This order was not found.", "order_not_found");
            const order = snap.data() || {};
            const branchId = primaryBranchFromData(order, ctx.normalizeIdList);
            assertBranchAccess(ctx, staffData, [branchId], "orderLifecycleAction");
            const currentStatus = normalizeStatus(order.status || order.orderStatus);
            const update = {
                lastUpdated: ctx.FieldValue.serverTimestamp(),
                lastUpdatedAt: ctx.FieldValue.serverTimestamp(),
                updatedBy: actor.email || actor.name,
                // ✅ FIX: Clear the cloud-function-self-write guard so that any
                // Firestore trigger (e.g. startAssignmentWorkflowV2) fired by
                // THIS admin-initiated write will not be blocked by Guard 4.
                _cloudFunctionUpdate: ctx.FieldValue.delete(),
            };
            let newStatus = "";
            let shouldReleaseRider = false;
            if (action === "update_status") {
                newStatus = normalizeStatus(request.data?.newStatus);
                if (!newStatus) throw makeHttpsError(ctx, "invalid-argument", "Choose a valid order status.", "missing_status");
                if (isTerminalOrder(order) && newStatus !== "refunded" && newStatus !== currentStatus) {
                    throw makeHttpsError(ctx, "failed-precondition", "This order is already closed.", "order_already_closed");
                }
                update.status = newStatus;
                update.orderStatus = newStatus;
                update[`timestamps.${newStatus}`] = ctx.FieldValue.serverTimestamp();
                if (newStatus === "cancelled") {
                    update.cancelledAt = ctx.FieldValue.serverTimestamp();
                    update.cancelledBy = actor.email || actor.name;
                    update.cancellationReason = cleanString(request.data?.reason, 500);
                    update.riderId = ctx.FieldValue.delete();
                    shouldReleaseRider = true;
                } else if (newStatus === "delivered") {
                    update.deliveredAt = ctx.FieldValue.serverTimestamp();
                    shouldReleaseRider = true;
                    if (request.data?.cashCollected === true || request.data?.isCashCollected === true) {
                        update.paymentStatus = "paid";
                        update.isPaid = true;
                        update.cashCollected = true;
                        update.cashCollectedAt = ctx.FieldValue.serverTimestamp();
                        update.cashCollectedBy = actor.email || actor.name;
                        const total = Number(request.data?.collectedAmount || order.totalAmount || order.grandTotal || order.total || 0);
                        if (total > 0) {
                            update.paidAmount = total;
                            update.amountPaid = total;
                            update.collectedAmount = total;
                        }
                    }
                }
            } else if (action === "acknowledge_cancelled") {
                update.cancellationAcknowledged = true;
                update.cancellationAcknowledgedAt = ctx.FieldValue.serverTimestamp();
                update.cancellationAcknowledgedBy = actor.email || actor.name;
            } else if (action === "accept_popup" || action === "auto_accept_popup") {
                update.kitchenDecisionStatus = "accepted";
                update.kitchenDecisionAt = ctx.FieldValue.serverTimestamp();
                update.kitchenDecisionBy = actor.email || actor.name;
                update.acceptedAt = ctx.FieldValue.serverTimestamp();
                update.acceptedBy = actor.email || actor.name;
                if (currentStatus === "pending") {
                    update.status = "preparing";
                    update.orderStatus = "preparing";
                    newStatus = "preparing";
                }
            } else if (action === "reject_popup") {
                if (isTerminalOrder(order)) {
                    response = { alreadyHandled: true, status: currentStatus };
                    return;
                }
                update.status = "cancelled";
                update.orderStatus = "cancelled";
                update.kitchenDecisionStatus = "rejected";
                update.kitchenDecisionAt = ctx.FieldValue.serverTimestamp();
                update.kitchenDecisionBy = actor.email || actor.name;
                update.cancelledAt = ctx.FieldValue.serverTimestamp();
                update.cancelledBy = actor.email || actor.name;
                update.cancellationReason = cleanString(request.data?.reason || "Rejected by kitchen", 500);
                update.riderId = ctx.FieldValue.delete();
                newStatus = "cancelled";
                shouldReleaseRider = true;
            } else if (action === "handle_refund") {
                const approved = request.data?.approved === true;
                update.refundRequest = { ...(asMap(order.refundRequest)), status: approved ? "approved" : "rejected", reviewedAt: new Date(), reviewedBy: actor.email || actor.name };
                update.refundStatus = approved ? "approved" : "rejected";
                if (approved) {
                    update.status = "refunded";
                    update.orderStatus = "refunded";
                    update.refundedAt = ctx.FieldValue.serverTimestamp();
                    update.refundReason = cleanString(request.data?.reason, 500);
                    newStatus = "refunded";
                }
            } else if (action === "process_exchange") {
                update.status = "preparing";
                update.orderStatus = "preparing";
                update.isExchange = true;
                update.exchangeDetails = {
                    reason: cleanString(request.data?.reason, 500),
                    timestamp: new Date(),
                    adminId: actor.email || actor.name,
                };
                newStatus = "preparing";
            } else {
                throw makeHttpsError(ctx, "invalid-argument", "Unsupported order action.", "unsupported_order_action");
            }
            update.statusHistory = ctx.FieldValue.arrayUnion({
                status: newStatus || currentStatus,
                action,
                timestamp: new Date(),
                by: actor.email || actor.name,
                reason: cleanString(request.data?.reason, 500),
            });
            tx.update(orderRef, update);
            if (shouldReleaseRider && order.riderId) {
                tx.set(ctx.db.collection("staff").doc(cleanString(order.riderId, 180)), {
                    assignedOrderId: "",
                    currentOrderId: ctx.FieldValue.delete(),
                    currentOfferOrderId: ctx.FieldValue.delete(),
                    isAvailable: true,
                    status: "online",
                    driverStatus: "online",
                    updatedAt: ctx.FieldValue.serverTimestamp(),
                }, { merge: true });
            }
            if (order.qrSessionId) {
                tx.set(ctx.db.collection("qr_sessions").doc(cleanString(order.qrSessionId, 180)), {
                    lastOrderUpdateAt: ctx.FieldValue.serverTimestamp(),
                    lastActivityAt: ctx.FieldValue.serverTimestamp(),
                    qrSessionRevision: ctx.FieldValue.increment(1),
                }, { merge: true });
            }
            response = { orderId, status: newStatus || currentStatus, action };
        });
        return response;
    });

    callable(ctx, exports, "riderAssignmentAction", async (request) => {
        const { staffData, actor } = await requireStaff(ctx, request, "riderAssignmentAction");
        const action = cleanString(request.data?.action, 80);
        const orderId = cleanString(request.data?.orderId, 180);
        if (!orderId || !action) throw makeHttpsError(ctx, "invalid-argument", "Rider action is incomplete.", "invalid_assignment_action");
        const orderRef = ctx.db.collection("Orders").doc(orderId);
        const assignmentRef = ctx.db.collection("rider_assignments").doc(orderId);
        let response = {};

        await ctx.db.runTransaction(async (tx) => {
            const orderSnap = await tx.get(orderRef);
            if (!orderSnap.exists) throw makeHttpsError(ctx, "not-found", "Order was not found.", "order_not_found");
            const order = orderSnap.data() || {};
            const branchId = primaryBranchFromData(order, ctx.normalizeIdList);
            assertBranchAccess(ctx, staffData, [branchId], "riderAssignmentAction");
            if (isTerminalOrder(order)) throw makeHttpsError(ctx, "failed-precondition", "This order is already closed.", "order_already_closed");

            const update = {
                lastAssignmentUpdate: ctx.FieldValue.serverTimestamp(),
                assignmentUpdatedBy: actor.email || actor.name,
                // ✅ FIX: Always clear this flag so Guard 4 in startAssignmentWorkflowV2
                // does not silently block the workflow triggered by this admin action.
                _cloudFunctionUpdate: ctx.FieldValue.delete(),
            };

            // Whether to write/merge a rider_assignments tracking doc.
            // Auto-assignment actions (start/restart) must NOT create this doc here
            // because startAssignmentWorkflowV2 creates it with a proper createdAt
            // and a stale-merge would either block the dedup check or race-clobber it.
            let writeAssignmentDoc = true;

            // Extract custom rider assignment settings if provided by client request payload
            if (request.data?.assignmentTimeoutSeconds !== undefined || request.data?.maxTriedRiders !== undefined || request.data?.timeoutSeconds !== undefined) {
                const reqTimeout = parseInt(request.data.assignmentTimeoutSeconds ?? request.data.timeoutSeconds ?? request.data.timeout, 10);
                const reqMax = parseInt(request.data.maxTriedRiders ?? request.data.maxRiders ?? request.data.maxAttempts, 10);
                update.riderAssignmentConfig = {
                    assignmentTimeoutSeconds: !isNaN(reqTimeout) && reqTimeout >= 10 ? reqTimeout : 45,
                    maxTriedRiders: !isNaN(reqMax) && reqMax > 0 ? reqMax : 5,
                    useRafeeqPrimary: request.data?.useRafeeqPrimary === true || request.data?.use_rafeeq_primary === true,
                    triggerPoint: (request.data?.triggerPoint ?? request.data?.trigger_point ?? "on_accept").toString().toLowerCase().trim(),
                    fallbackToManual: request.data?.fallbackToManual !== false && request.data?.fallback_to_manual !== false,
                };
            }

            if (action === "manual_assign") {
                const riderId = cleanString(request.data?.riderId, 180);
                if (!riderId) throw makeHttpsError(ctx, "invalid-argument", "Choose a rider.", "rider_not_found");
                const riderRef = ctx.db.collection("staff").doc(riderId);
                const riderSnap = await tx.get(riderRef);
                if (!riderSnap.exists) throw makeHttpsError(ctx, "not-found", "Rider was not found.", "rider_not_found");
                const rider = riderSnap.data() || {};
                if (request.data?.forceAssign !== true && (rider.isAvailable === false || lower(rider.status) === "on_delivery")) {
                    throw makeHttpsError(ctx, "failed-precondition", "This rider is not available.", "rider_unavailable");
                }
                tx.set(riderRef, {
                    assignedOrderId: orderId,
                    isAvailable: false,
                    status: "assigned",
                    lastAssignedAt: ctx.FieldValue.serverTimestamp(),
                }, { merge: true });
                update.riderId = riderId;
                update.status = "rider_assigned";
                update.orderStatus = "rider_assigned";
                update.manualAssignedAt = ctx.FieldValue.serverTimestamp();
                update.manualAssignedBy = actor.email || actor.name;

            } else if (action === "start_auto") {
                // Only set autoAssignStarted (triggers manualTrigger in startAssignmentWorkflowV2).
                // Do NOT change the order status here; the workflow owns that transition.
                // Do NOT write a rider_assignments doc; the workflow creates one with a
                // correct createdAt so that the 5-minute dedup window works as designed.
                update.autoAssignStarted = ctx.FieldValue.serverTimestamp();
                update.assignmentStatus = "searching";
                writeAssignmentDoc = false;

            } else if (action === "restart_auto") {
                // ── Restart: force a brand-new assignment cycle ──────────────────────
                // (a) Use a dedicated restart token so startAssignmentWorkflowV2
                //     detects the change even when autoAssignStarted was already set.
                // (b) Unlock any previously-locked rider inside this transaction.
                // (c) Delete the stale rider_assignments doc so the dedup guard passes.
                update.autoAssignStarted = ctx.FieldValue.serverTimestamp();
                // ✅ FIX: autoAssignRestartAt is a monotonically-changing token.
                // startAssignmentWorkflowV2 watches for this field changing.
                update.autoAssignRestartAt = ctx.FieldValue.serverTimestamp();
                update.assignmentStatus = "searching";
                update.riderId = ctx.FieldValue.delete();

                // Unlock previously-locked rider atomically
                const prevRiderId = cleanString(order.riderId || "", 180);
                if (prevRiderId) {
                    const prevRiderRef = ctx.db.collection("staff").doc(prevRiderId);
                    const prevRiderSnap = await tx.get(prevRiderRef);
                    if (prevRiderSnap.exists) {
                        const prevRider = prevRiderSnap.data() || {};
                        if (!prevRider.currentOrderId || prevRider.currentOrderId === orderId ||
                            !prevRider.assignedOrderId || prevRider.assignedOrderId === orderId) {
                            tx.set(prevRiderRef, {
                                isAvailable: true,
                                status: "online",
                                driverStatus: "online",
                                assignedOrderId: "",
                                currentOrderId: ctx.FieldValue.delete(),
                                currentOfferOrderId: ctx.FieldValue.delete(),
                                updatedAt: ctx.FieldValue.serverTimestamp(),
                            }, { merge: true });
                        }
                    }
                }

                // ✅ FIX: Delete the stale rider_assignments doc atomically so the
                // dedup check (age < 5 min → block) in startAssignmentWorkflowV2
                // does not prevent the new workflow from running.
                const existingAssignSnap = await tx.get(assignmentRef);
                if (existingAssignSnap.exists) {
                    tx.delete(assignmentRef);
                }
                writeAssignmentDoc = false;

            } else if (action === "cancel_auto") {
                update.autoAssignStarted = ctx.FieldValue.delete();
                update.autoAssignRestartAt = ctx.FieldValue.delete();
                update.assignmentStatus = "cancelled";
                update.assignmentCancelledAt = ctx.FieldValue.serverTimestamp();
                update.assignmentCancelledBy = actor.email || actor.name;

                // Unlock assigned rider if present
                const assignedRiderId = cleanString(order.riderId || "", 180);
                if (assignedRiderId) {
                    const riderRef = ctx.db.collection("staff").doc(assignedRiderId);
                    const riderSnap = await tx.get(riderRef);
                    if (riderSnap.exists) {
                        tx.set(riderRef, {
                            isAvailable: true,
                            status: "online",
                            driverStatus: "online",
                            assignedOrderId: "",
                            currentOrderId: ctx.FieldValue.delete(),
                            currentOfferOrderId: ctx.FieldValue.delete(),
                            updatedAt: ctx.FieldValue.serverTimestamp(),
                        }, { merge: true });
                    }
                }

            } else {
                throw makeHttpsError(ctx, "invalid-argument", "Unsupported rider action.", "unsupported_assignment_action");
            }

            tx.update(orderRef, update);

            if (writeAssignmentDoc) {
                tx.set(assignmentRef, {
                    orderId,
                    branchId,
                    action,
                    status: update.assignmentStatus || update.status || "updated",
                    riderId: update.riderId || order.riderId || "",
                    updatedBy: actor.email || actor.name,
                    updatedAt: ctx.FieldValue.serverTimestamp(),
                }, { merge: true });
            }

            response = {
                orderId,
                action,
                status: update.status || update.assignmentStatus || "updated",
                riderId: update.riderId || "",
            };
        });

        return response;
    });

    callable(ctx, exports, "ckCreateTransfer", (request) => createStockTransfer(ctx, request));
    callable(ctx, exports, "ckApproveDispatchTransfer", (request) => approveDispatchTransfer(ctx, request));
    callable(ctx, exports, "ckReceiveTransfer", (request) => receiveTransfer(ctx, request));
    callable(ctx, exports, "ckCancelTransfer", (request) => cancelTransfer(ctx, request));
    callable(ctx, exports, "supplierSendOrRequestEmail", (request) => supplierSendOrRequestEmail(ctx, request));
    callable(ctx, exports, "supplierApproveEmailRequest", (request) => reviewEmailRequest(ctx, request, "supplier", true));
    callable(ctx, exports, "supplierRejectEmailRequest", (request) => reviewEmailRequest(ctx, request, "supplier", false));
    callable(ctx, exports, "poSendOrRequestEmail", (request) => poSendOrRequestEmail(ctx, request));
    callable(ctx, exports, "poApproveEmailRequest", (request) => reviewEmailRequest(ctx, request, "po", true));
    callable(ctx, exports, "poRejectEmailRequest", (request) => reviewEmailRequest(ctx, request, "po", false));
    callable(ctx, exports, "inventoryWriteOffExpiredBatch", (request) => writeOffExpiredBatch(ctx, request));
    callable(ctx, exports, "inventoryResolveExpiryReviewStock", (request) => resolveExpiryReviewStock(ctx, request));

    callable(ctx, exports, "reportStartExportJob", async (request) => {
        const gate = await ctx.requireServerFunctionFeature("reportStartExportJob");
        const { staffData, actor } = await requireStaff(ctx, request, "reportStartExportJob");
        const operationId = cleanString(request.data?.operationId || `report_${Date.now()}`, 180);
        const format = lower(request.data?.format) === "xlsx" || lower(request.data?.format) === "excel" ? "xlsx" : "pdf";
        const branchIds = ctx.normalizeIdList(request.data?.branchIds);
        if (branchIds.length) assertBranchAccess(ctx, staffData, branchIds, "reportStartExportJob");
        const selected = assertKnownReportSections(ctx.normalizeIdList(request.data?.sectionKeys));
        const allowed = allowedReportSectionsForFeatures(gate.features);
        const sectionKeys = selected.filter((key) => allowed.has(key));
        if (!sectionKeys.length) {
            throw makeHttpsError(ctx, "permission-denied", "These report sections are not enabled for this tier.", "report_sections_disabled");
        }
        const range = asMap(request.data?.dateRange);
        const start = toDate(range.start);
        const end = toDate(range.end);
        if (!start || !end || end < start) {
            throw makeHttpsError(ctx, "invalid-argument", "Choose a valid report date range.", "invalid_report_date_range");
        }
        const jobId = safeDocId(`${actor.uid}_${operationId}`, `report_${Date.now()}`);
        const jobRef = ctx.db.collection("report_export_jobs").doc(jobId);
        const existing = await jobRef.get();
        if (existing.exists && ["queued", "running", "completed"].includes(lower(existing.data()?.status))) {
            return { jobId, status: existing.data()?.status || "queued", alreadyHandled: true };
        }
        await jobRef.set({
            operationId,
            status: "queued",
            progressLabel: "Preparing export...",
            format,
            sectionKeys,
            branchIds,
            dateRange: { start: start.toISOString(), end: end.toISOString() },
            orderTypeFilter: cleanString(request.data?.orderTypeFilter || "All", 80),
            statusFilter: cleanString(request.data?.statusFilter || "All", 80),
            createdBy: actor.name,
            createdByUid: actor.uid,
            createdByEmail: actor.email,
            createdAt: ctx.FieldValue.serverTimestamp(),
            updatedAt: ctx.FieldValue.serverTimestamp(),
        }, { merge: true });
        try {
            await enqueueHttpTask(ctx, "processReportExportJob", { jobId }, 1);
        } catch (error) {
            ctx.logger.warn("[ReportExport] Cloud Task enqueue failed; processing inline", { jobId, error: error?.message || error });
            await processReportJob(ctx, jobId);
        }
        return { jobId, status: "queued" };
    });

    exports.processReportExportJob = ctx.onRequest({ region: ctx.GCP_LOCATION, maxInstances: 2, timeoutSeconds: 540, memory: "1GiB" }, async (req, res) => {
        if (!(await verifyRecoveredTaskAuth(ctx, req, res, "processReportExportJob"))) {
            return;
        }
        if (!(await ctx.serverFunctionFeatureEnabled("processReportExportJob"))) {
            res.status(200).json({ skipped: true, reason: "reports_disabled" });
            return;
        }
        const jobId = cleanString(req.body?.jobId || req.query?.jobId, 180);
        if (!jobId) {
            res.status(400).json({ error: "jobId required" });
            return;
        }
        const result = await processReportJob(ctx, jobId);
        res.status(200).json(result);
    });

    exports.processBranchStatusTransitionTask = ctx.onRequest(lowCpuOptions(ctx), async (req, res) => {
        if (!(await verifyRecoveredTaskAuth(ctx, req, res, "processBranchStatusTransitionTask"))) {
            return;
        }
        if (!(await ctx.serverFunctionFeatureEnabled("processBranchStatusTransitionTask"))) {
            res.status(200).json({ skipped: true });
            return;
        }
        const branchId = cleanString(req.body?.branchId || req.query?.branchId, 120);
        if (!branchId) {
            res.status(400).json({ error: "branchId required" });
            return;
        }
        const ref = ctx.db.collection("Branch").doc(branchId);
        const snap = await ref.get();
        if (!snap.exists) {
            res.status(404).json({ error: "branch not found" });
            return;
        }
        const result = ctx.processBranchStatus ? ctx.processBranchStatus(snap.data() || {}, branchId) : null;
        if (result?.updateData && Object.keys(result.updateData).length) {
            await ref.update({ ...result.updateData, statusRevision: ctx.FieldValue.increment(1) });
            if (result.statusChanged && ctx.logStatusChange) {
                await ctx.logStatusChange(ref, branchId, result.fromStatus, result.toStatus, result.statusReason, "transition_task");
            }
        }
        res.status(200).json({ processed: true, statusChanged: result?.statusChanged === true });
    });

    exports.onOrderInventoryOperationQueued = ctx.onDocumentCreated(
        lowCpuOptions(ctx, { document: "Orders/{orderId}/inventoryOperations/{operationId}" }),
        async (event) => {
            if (!(await ctx.serverFunctionFeatureEnabled("onOrderInventoryOperationQueued"))) return null;
            const data = event.data?.data() || {};
            if (lower(data.status) !== "queued") return null;
            try {
                await enqueueHttpTask(ctx, "processOrderInventoryDeductionTask", {
                    orderId: event.params.orderId,
                    operationId: event.params.operationId,
                }, 1);
                await event.data.ref.set({ taskQueuedAt: ctx.FieldValue.serverTimestamp() }, { merge: true });
            } catch (error) {
                ctx.logger.warn("[InventoryDeduction] Failed to enqueue task", { orderId: event.params.orderId, operationId: event.params.operationId, error: error?.message || error });
            }
            return null;
        }
    );

    exports.onOrderInventoryReadyForProcessing = ctx.onDocumentUpdated(
        lowCpuOptions(ctx, { document: "Orders/{orderId}/inventoryOperations/{operationId}" }),
        async (event) => {
            if (!(await ctx.serverFunctionFeatureEnabled("onOrderInventoryReadyForProcessing"))) return null;
            const before = lower(event.data.before.data()?.status);
            const after = lower(event.data.after.data()?.status);
            if (after === "queued" && before !== "queued") {
                try {
                    await enqueueHttpTask(ctx, "processOrderInventoryDeductionTask", {
                        orderId: event.params.orderId,
                        operationId: event.params.operationId,
                    }, 1);
                } catch (error) {
                    ctx.logger.warn("[InventoryDeduction] Failed to enqueue updated operation", { orderId: event.params.orderId, operationId: event.params.operationId, error: error?.message || error });
                }
            }
            return null;
        }
    );

    exports.processOrderInventoryDeductionTask = ctx.onRequest(lowCpuOptions(ctx, { timeoutSeconds: 300, memory: "1GiB" }), async (req, res) => {
        if (!(await verifyRecoveredTaskAuth(ctx, req, res, "processOrderInventoryDeductionTask"))) {
            return;
        }
        const orderId = cleanString(req.body?.orderId || req.query?.orderId, 180);
        const operationId = cleanString(req.body?.operationId || req.query?.operationId, 180);
        if (!orderId || !operationId) {
            res.status(400).json({ error: "orderId and operationId required" });
            return;
        }
        try {
            const result = await processInventoryOperation(ctx, orderId, operationId);
            res.status(200).json(result);
        } catch (error) {
            const operationRef = ctx.db.collection("Orders").doc(orderId).collection("inventoryOperations").doc(operationId);
            await operationRef.set({
                status: "failed",
                errorMessage: "Inventory deduction failed. Use diagnostics to retry.",
                internalError: cleanString(error?.message || error, 500),
                updatedAt: ctx.FieldValue.serverTimestamp(),
                failedAt: ctx.FieldValue.serverTimestamp(),
            }, { merge: true });
            res.status(200).json({ failed: true });
        }
    });

    exports.orderInventoryDeductionRepairSweep = ctx.onSchedule(
        lowCpuOptions(ctx, { schedule: "every 30 minutes" }),
        async () => {
            if (!(await ctx.serverFunctionFeatureEnabled("orderInventoryDeductionRepairSweep"))) return null;
            const snap = await ctx.db.collectionGroup("inventoryOperations")
                .where("status", "in", ["queued", "failed"])
                .limit(25)
                .get();
            for (const doc of snap.docs) {
                const orderRef = doc.ref.parent.parent;
                if (!orderRef) continue;
                try {
                    await enqueueHttpTask(ctx, "processOrderInventoryDeductionTask", {
                        orderId: orderRef.id,
                        operationId: doc.id,
                    }, 1);
                    await doc.ref.set({ repairQueuedAt: ctx.FieldValue.serverTimestamp() }, { merge: true });
                } catch (error) {
                    ctx.logger.warn("[InventoryDeduction] Repair enqueue failed", { orderId: orderRef.id, operationId: doc.id, error: error?.message || error });
                }
            }
            return null;
        }
    );

    exports.orderInventoryReservationCleanupSweep = ctx.onSchedule(
        lowCpuOptions(ctx, { schedule: "every 60 minutes" }),
        async () => {
            if (!(await ctx.serverFunctionFeatureEnabled("orderInventoryReservationCleanupSweep"))) return null;
            const cutoff = ctx.admin.firestore.Timestamp.fromDate(new Date(Date.now() - 24 * 60 * 60 * 1000));
            const snap = await ctx.db.collectionGroup("inventoryOperations")
                .where("reservationStatus", "==", "reserved")
                .where("createdAt", "<", cutoff)
                .limit(25)
                .get();
            for (const doc of snap.docs) {
                await doc.ref.set({
                    reservationStatus: "stale_review_required",
                    updatedAt: ctx.FieldValue.serverTimestamp(),
                    warnings: ctx.FieldValue.arrayUnion("Reservation is stale and needs manager review."),
                }, { merge: true });
            }
            return null;
        }
    );

    exports.processTableCleanSecondaryCleanupTask = ctx.onRequest(
        lowCpuOptions(ctx, { invoker: "private" }),
        async (req, res) => {
            if (req.method !== "POST") {
                res.status(405).json({ error: "method_not_allowed" });
                return;
            }
            if (!(await ctx.serverFunctionFeatureEnabled("processTableCleanSecondaryCleanupTask"))) {
                res.status(200).json({ skipped: true });
                return;
            }
            const branchId = cleanString(req.body?.branchId || req.query?.branchId, 120);
            const tableId = cleanString(req.body?.tableId || req.query?.tableId, 120);
            if (
                !branchId ||
                !tableId ||
                !/^[A-Za-z0-9_.:-]+$/.test(branchId) ||
                !/^[A-Za-z0-9_.: -]+$/.test(tableId)
            ) {
                res.status(400).json({ error: "valid branchId and tableId required" });
                return;
            }
            const requests = await ctx.db.collection("qr_service_requests")
                .where("branchIds", "array-contains", branchId)
                .where("tableId", "==", tableId)
                .where("status", "in", ["pending", "acknowledged", "open", "in_progress"])
                .limit(20)
                .get();
            const batch = ctx.db.batch();
            requests.docs.forEach((doc) => batch.set(doc.ref, {
                status: "resolved",
                resolution: "table_clean_secondary_cleanup",
                resolvedAt: ctx.FieldValue.serverTimestamp(),
                updatedAt: ctx.FieldValue.serverTimestamp(),
            }, { merge: true }));
            await batch.commit();
            res.status(200).json({ resolvedRequests: requests.size });
        }
    );

    exports.handleStalePosOrderResolution = ctx.onRequest(
        lowCpuOptions(ctx, { invoker: "private" }),
        async (req, res) => {
            if (req.method !== "POST") {
                res.status(405).json({ error: "method_not_allowed" });
                return;
            }
            if (!(await ctx.serverFunctionFeatureEnabled("handleStalePosOrderResolution"))) {
                res.status(200).json({ skipped: true });
                return;
            }
            const orderId = cleanString(req.body?.orderId || req.query?.orderId, 180);
            if (!orderId || !/^[A-Za-z0-9_.-]+$/.test(orderId)) {
                res.status(400).json({ error: "valid orderId required" });
                return;
            }
            const orderRef = ctx.db.collection("Orders").doc(orderId);
            const orderSnap = await orderRef.get();
            if (!orderSnap.exists) {
                res.status(404).json({ error: "order_not_found" });
                return;
            }
            await orderRef.set({
                staleReminderResolvedAt: ctx.FieldValue.serverTimestamp(),
                staleReminderStatus: "resolved",
            }, { merge: true });
            res.status(200).json({ handled: true });
        }
    );

    exports.stalePosOrderReminderSweep = ctx.onSchedule(
        lowCpuOptions(ctx, { schedule: "every 15 minutes" }),
        async () => {
            if (!(await ctx.serverFunctionFeatureEnabled("stalePosOrderReminderSweep"))) return null;
            const cutoff = ctx.admin.firestore.Timestamp.fromDate(new Date(Date.now() - 45 * 60 * 1000));
            const snap = await ctx.db.collection("Orders")
                .where("status", "in", ["pending", "preparing", "prepared"])
                .where("timestamp", "<", cutoff)
                .limit(25)
                .get();
            const batch = ctx.db.batch();
            snap.docs.forEach((doc) => {
                const data = doc.data() || {};
                const branchIds = ctx.normalizeIdList(data.branchIds);
                batch.set(ctx.db.collection("app_notifications").doc(safeDocId(`stale_pos_${doc.id}`, "stale_pos")), {
                    branchIds,
                    type: "stale_pos_order",
                    category: "pos",
                    severity: "warning",
                    title: "Order needs attention",
                    body: `Order ${data.orderNumber || doc.id} has been active for a while.`,
                    entityType: "order",
                    entityId: doc.id,
                    routeKey: "pos",
                    dedupeKey: `stale_pos:${doc.id}`,
                    createdAtMs: Date.now(),
                    createdAt: ctx.FieldValue.serverTimestamp(),
                    status: "active",
                }, { merge: true });
            });
            await batch.commit();
            return null;
        }
    );

    exports.manualAssignmentReminderSweep = ctx.onSchedule(
        lowCpuOptions(ctx, { schedule: "every 10 minutes" }),
        async () => {
            if (!(await ctx.serverFunctionFeatureEnabled("manualAssignmentReminderSweep"))) return null;
            const snap = await ctx.db.collection("Orders")
                .where("status", "==", "needs_rider_assignment")
                .limit(25)
                .get();
            const batch = ctx.db.batch();
            snap.docs.forEach((doc) => {
                const data = doc.data() || {};
                batch.set(ctx.db.collection("app_notifications").doc(safeDocId(`manual_assignment_${doc.id}`, "manual_assignment")), {
                    branchIds: ctx.normalizeIdList(data.branchIds),
                    type: "manual_assignment_reminder",
                    category: "delivery",
                    severity: "warning",
                    title: "Manual rider assignment needed",
                    body: `Order ${data.orderNumber || doc.id} needs a rider.`,
                    entityType: "order",
                    entityId: doc.id,
                    routeKey: "manualAssignment",
                    dedupeKey: `manual_assignment:${doc.id}`,
                    createdAtMs: Date.now(),
                    createdAt: ctx.FieldValue.serverTimestamp(),
                    status: "active",
                }, { merge: true });
            });
            await batch.commit();
            return null;
        }
    );

    exports.handleManualAssignmentReminderResolution = ctx.onRequest(lowCpuOptions(ctx), async (req, res) => {
        if (!(await ctx.serverFunctionFeatureEnabled("handleManualAssignmentReminderResolution"))) {
            res.status(200).json({ skipped: true });
            return;
        }
        const authHeader = String(req.headers?.authorization || req.get?.("authorization") || "").trim();
        const bearerMatch = /^Bearer\s+(.+)$/i.exec(authHeader);
        if (!bearerMatch || !bearerMatch[1].trim()) {
            res.status(401).json({ error: "unauthorized" });
            return;
        }
        const token = bearerMatch[1].trim();
        let authenticated = false;
        const sharedSecret = String(process.env.MANUAL_REMINDER_SECRET || "").trim();
        if (sharedSecret) {
            const tokenBuf = Buffer.from(token);
            const secretBuf = Buffer.from(sharedSecret);
            if (tokenBuf.length === secretBuf.length && crypto.timingSafeEqual(tokenBuf, secretBuf)) {
                authenticated = true;
            }
        }
        if (!authenticated) {
            try {
                const { OAuth2Client } = require("google-auth-library");
                const oauthClient = new OAuth2Client();
                const expectedAudience = String(process.env.MANUAL_REMINDER_OIDC_AUDIENCE || "").trim() || undefined;
                const ticket = await oauthClient.verifyIdToken({
                    idToken: token,
                    audience: expectedAudience,
                });
                const payload = ticket.getPayload() || {};
                const allowedServiceEmail = String(process.env.MANUAL_REMINDER_SERVICE_ACCOUNT_EMAIL || "").trim().toLowerCase();
                if (payload.email_verified === true && (!allowedServiceEmail || String(payload.email || "").toLowerCase() === allowedServiceEmail)) {
                    authenticated = true;
                }
            } catch (_) {
                authenticated = false;
            }
        }
        if (!authenticated) {
            res.status(403).json({ error: "forbidden" });
            return;
        }
        const orderId = cleanString(req.body?.orderId || req.query?.orderId, 180);
        if (!orderId) {
            res.status(400).json({ error: "orderId is required" });
            return;
        }
        const notifRef = ctx.db.collection("app_notifications").doc(safeDocId(`manual_assignment_${orderId}`, "manual_assignment"));
        const notifSnap = await notifRef.get();
        if (!notifSnap.exists) {
            res.status(404).json({ error: "notification_not_found" });
            return;
        }
        await notifRef.set({
            status: "resolved",
            resolvedAt: ctx.FieldValue.serverTimestamp(),
        }, { merge: true });
        res.status(200).json({ handled: true });
    });

    exports.ingredientLowStockNotificationSweep = ctx.onSchedule(
        lowCpuOptions(ctx, { schedule: "every 2 hours" }),
        async () => {
            if (!(await ctx.serverFunctionFeatureEnabled("ingredientLowStockNotificationSweep"))) return null;
            const snap = await ctx.db.collection("ingredients").limit(200).get();
            let batch = ctx.db.batch();
            let pendingOps = 0;
            const MAX_BATCH_OPS = 400;
            for (const doc of snap.docs) {
                const data = doc.data() || {};
                const stocks = asMap(data.branchStocks);
                const thresholds = asMap(data.branchMinThresholds);
                for (const [branchId, rawStock] of Object.entries(stocks)) {
                    const stock = safePositiveNumber(rawStock);
                    const threshold = safePositiveNumber(thresholds[branchId]);
                    if (threshold > 0 && stock > 0 && stock <= threshold) {
                        batch.set(ctx.db.collection("app_notifications").doc(safeDocId(`low_stock_${doc.id}_${branchId}`, "low_stock")), {
                            branchIds: [branchId],
                            type: "ingredient_low_stock",
                            category: "inventory",
                            severity: "warning",
                            title: "Low ingredient stock",
                            body: `${cleanString(data.name || doc.id, 120)} is below reorder level.`,
                            entityType: "ingredient",
                            entityId: doc.id,
                            routeKey: "inventory",
                            dedupeKey: `low_stock:${doc.id}:${branchId}`,
                            createdAtMs: Date.now(),
                            createdAt: ctx.FieldValue.serverTimestamp(),
                            status: "active",
                        }, { merge: true });
                        pendingOps += 1;
                        if (pendingOps >= MAX_BATCH_OPS) {
                            await batch.commit();
                            batch = ctx.db.batch();
                            pendingOps = 0;
                        }
                    }
                }
            }
            if (pendingOps > 0) await batch.commit();
            return null;
        }
    );

    exports.notifyPurchaseRequestChange = ctx.onDocumentUpdated(
        lowCpuOptions(ctx, { document: "purchase_orders/{poId}" }),
        async (event) => {
            if (!(await ctx.serverFunctionFeatureEnabled("notifyPurchaseRequestChange"))) return null;
            const before = event.data.before.data() || {};
            const after = event.data.after.data() || {};
            if (before.status === after.status) return null;
            await ctx.db.collection("app_notifications").doc(safeDocId(`po_status_${event.params.poId}_${after.status}`, "po_status")).set({
                branchIds: ctx.normalizeIdList(after.branchIds),
                type: "purchase_order_status",
                category: "procurement",
                severity: "info",
                title: "Purchase order updated",
                body: `PO ${after.poNumber || event.params.poId} is now ${after.status || "updated"}.`,
                entityType: "purchase_order",
                entityId: event.params.poId,
                routeKey: "purchaseOrders",
                dedupeKey: `po_status:${event.params.poId}:${after.status}`,
                createdAtMs: Date.now(),
                createdAt: ctx.FieldValue.serverTimestamp(),
                status: "active",
            }, { merge: true });
            return null;
        }
    );
}

module.exports = {
    registerRecoveredFunctions,
    __private: {
        allowedReportSectionsForFeatures,
        normalizeTransferItems,
        convertUnit,
        consumeFifo,
        restoreAllocations,
        computeBranchOpenStatusPayload,
    },
};
