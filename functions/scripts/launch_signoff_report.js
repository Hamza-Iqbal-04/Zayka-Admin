#!/usr/bin/env node
"use strict";

/**
 * Read-only launch sign-off report for the large-screen admin app.
 *
 * This script never writes to Firestore. It prints the exact live-data records
 * that still need launch review: stale active orders, legacy system/debug
 * notifications, staff docs without canonical branchIds, finance/payable
 * mismatches, and POS/table/QR stale-state risks.
 *
 * Usage:
 *   node functions/scripts/launch_signoff_report.js --project=mddprod-2954f --dry-run
 */

const fs = require("fs");
const path = require("path");
const { execFileSync } = require("child_process");
const admin = require("firebase-admin");

const ACTIVE_ORDER_STATUSES = new Set([
  "pending",
  "preparing",
  "prepared",
  "served",
  "needs_rider_assignment",
  "rider_assigned",
  "pickedup",
  "pickedUp",
  "ready",
  "placed",
  "accepted",
  "waiting_payment",
  "open",
]);

const TERMINAL_ORDER_STATUSES = new Set([
  "paid",
  "collected",
  "delivered",
  "completed",
  "closed",
  "settled",
  "cancelled",
  "refunded",
  "void",
  "failed",
  "rejected",
]);

const SYSTEM_NOTIFICATION_TYPES = new Set([
  "app_error",
  "runtime_error",
  "flutter_error",
  "debug_error",
  "local_error",
]);

function argValue(name, fallback = "") {
  const prefix = `--${name}=`;
  const hit = process.argv.find((arg) => arg.startsWith(prefix));
  return hit ? hit.slice(prefix.length) : fallback;
}

function hasFlag(name) {
  return process.argv.includes(`--${name}`);
}

function readDefaultProject() {
  try {
    const rc = JSON.parse(fs.readFileSync(path.resolve(".firebaserc"), "utf8"));
    return rc.projects && rc.projects.default ? rc.projects.default : "";
  } catch (_) {
    return "";
  }
}

function resolveCredential() {
  const credentialPath = String(
    argValue("service-account") ||
      argValue("credentials") ||
      process.env.GOOGLE_APPLICATION_CREDENTIALS ||
      ""
  ).trim();
  const credentialJson = String(process.env.FIREBASE_SERVICE_ACCOUNT_JSON || "").trim();

  if (credentialPath) {
    const absolutePath = path.resolve(credentialPath);
    if (credentialPath.includes("/absolute/path/") || credentialPath === "/absolute/path/service-account.json") {
      throw new Error(
        "Replace /absolute/path/service-account.json with the real downloaded Firebase service account JSON path, " +
          "or omit --service-account after running `gcloud auth application-default login`."
      );
    }
    if (!fs.existsSync(absolutePath)) {
      throw new Error(
        `Service account file not found: ${absolutePath}\n` +
          "Use the real path to the downloaded Firebase service account JSON file."
      );
    }
    const serviceAccount = JSON.parse(fs.readFileSync(absolutePath, "utf8"));
    return {
      credential: admin.credential.cert(serviceAccount),
      source: absolutePath,
    };
  }

  if (credentialJson) {
    return {
      credential: admin.credential.cert(JSON.parse(credentialJson)),
      source: "FIREBASE_SERVICE_ACCOUNT_JSON",
    };
  }

  return {
    credential: admin.credential.applicationDefault(),
    source: "Application Default Credentials",
  };
}

function money(value) {
  if (typeof value === "number") {
    return Number.isFinite(value) ? Math.round(value * 100) / 100 : 0;
  }
  const parsed = parseFloat(String(value ?? "").replace(/,/g, "").trim());
  return Number.isFinite(parsed) ? Math.round(parsed * 100) / 100 : 0;
}

function stringValue(value) {
  return value === undefined || value === null ? "" : String(value).trim();
}

function lower(value) {
  return stringValue(value).toLowerCase();
}

function branchIds(data) {
  const raw = data && data.branchIds;
  if (Array.isArray(raw)) {
    return [...new Set(raw.map((id) => stringValue(id)).filter(Boolean))].sort();
  }
  const legacy = stringValue(data && data.branchId);
  return legacy ? [legacy] : [];
}

function isDevAdminStaff(data) {
  return lower(data && data.role) === "dev_admin" ||
    lower(data && data.staffType) === "developer";
}

function toMillis(value) {
  if (!value) return 0;
  if (typeof value === "number") return value;
  if (typeof value === "string") {
    const numeric = parseInt(value, 10);
    if (Number.isFinite(numeric)) return numeric;
    const parsed = Date.parse(value);
    return Number.isFinite(parsed) ? parsed : 0;
  }
  if (value.toMillis) return value.toMillis();
  if (value.toDate) return value.toDate().getTime();
  return 0;
}

function paymentHistoryTotal(history) {
  if (!Array.isArray(history)) return 0;
  return money(history.reduce((sum, payment) => sum + money(payment && payment.amount), 0));
}

function paymentState(data) {
  const total = money(data.totalAmount || data.grandTotal || data.amount || data.total);
  const paid = money(data.paidAmount) || paymentHistoryTotal(data.paymentHistory);
  const explicitBalance = money(data.balanceDue);
  const balance = explicitBalance > 0 ? explicitBalance : Math.max(0, money(total - paid));
  return { total, paid, balance };
}

function orderCreatedMs(data) {
  const timestamps = data && typeof data.timestamps === "object" ? data.timestamps : {};
  return (
    toMillis(data.timestamp) ||
    toMillis(data.createdAt) ||
    toMillis(data.createdAtMs) ||
    toMillis(timestamps.createdAt)
  );
}

function isActiveOrder(data) {
  const status = lower(data.status || data.orderStatus || "pending");
  if (TERMINAL_ORDER_STATUSES.has(status)) return false;
  return ACTIVE_ORDER_STATUSES.has(status) || !status;
}

function diffGreaterThan(a, b, tolerance = 0.05) {
  return Math.abs(money(a) - money(b)) > tolerance;
}

function recommendedOrderAction(data) {
  const status = lower(data.status || data.orderStatus || "");
  const orderType = lower(data.Order_type || data.orderType || "");
  const payment = paymentState(data);
  if (payment.balance > 0.01 && ["served", "waiting_payment", "open"].includes(status)) {
    return "Collect Payment";
  }
  if (payment.balance > 0.01 && (orderType.includes("dine") || stringValue(data.tableId))) {
    return "Force Clear Table after manager confirms cancellation/payment status";
  }
  if (payment.balance > 0.01) return "Cancel Unpaid";
  if (orderType.includes("delivery") || stringValue(data.riderId)) return "Mark Delivered/Handed";
  return "Manager Review";
}

async function safeGetAll(db, collection, limit, readErrors) {
  try {
    let query = db.collection(collection);
    if (limit > 0) query = query.limit(limit);
    return (await query.get()).docs;
  } catch (error) {
    const message = error && error.message ? error.message : String(error);
    console.warn(`Could not read ${collection}: ${message}`);
    if (Array.isArray(readErrors)) {
      readErrors.push({ collection, error: message });
    }
    return [];
  }
}

function staleOrdersFrom(docs) {
  const now = Date.now();
  return docs
    .map((doc) => ({ id: doc.id, data: doc.data() }))
    .filter(({ data }) => isActiveOrder(data))
    .map(({ id, data }) => {
      const createdMs = orderCreatedMs(data);
      const ageMinutes = createdMs > 0 ? Math.floor((now - createdMs) / 60000) : 0;
      return {
        id,
        status: lower(data.status || data.orderStatus || ""),
        ageMinutes,
        branchIds: branchIds(data).join(", "),
        orderType: stringValue(data.Order_type || data.orderType),
        table: stringValue(data.tableName || data.tableId || data.tableNumber),
        customer: stringValue(data.customerName || (data.customer && data.customer.name)),
        phone: stringValue(data.customerPhone || data.phone || (data.customer && data.customer.phone)),
        payment: paymentState(data),
        recommendedAction: recommendedOrderAction(data),
      };
    })
    .filter((row) => row.ageMinutes >= 120);
}

function notificationCleanupCandidates(docs) {
  return docs
    .map((doc) => ({ id: doc.id, data: doc.data() }))
    .filter(({ data }) => {
      const type = lower(data.type);
      const category = lower(data.category);
      const status = lower(data.status || "active");
      return (SYSTEM_NOTIFICATION_TYPES.has(type) || category === "system" || category === "debug") &&
        status !== "handled" &&
        status !== "dismissed";
    })
    .map(({ id, data }) => ({
      id,
      type: lower(data.type),
      category: lower(data.category),
      status: lower(data.status || "active"),
      title: stringValue(data.title).slice(0, 70),
    }));
}

function missingStaffBranchRows(docs) {
  return docs
    .map((doc) => ({ id: doc.id, data: doc.data() }))
    .filter(({ data }) => !isDevAdminStaff(data) && !branchIds(data).length)
    .map(({ id, data }) => ({
      id,
      email: stringValue(data.email || data.emailLowercase),
      role: stringValue(data.role),
      isActive: data.isActive === false ? "false" : "true",
      recommendedAction: lower(data.role).includes("dev") || lower(data.role).includes("super")
        ? "Confirm global/dev account"
        : "Assign branchIds through Staff Management",
    }));
}

function receivedValue(po) {
  const lines = Array.isArray(po.lineItems) ? po.lineItems : [];
  return money(lines.reduce((sum, line) => {
    const received = money(line && (line.receivedQty || line.receivedQuantity));
    const unitCost = money(line && (line.unitCost || line.costPerUnit || line.price));
    return sum + received * unitCost;
  }, 0));
}

function financeRows(expenseDocs, payrollDocs, poDocs) {
  const rows = [];
  const expensesByPayroll = new Map();
  const expensesByPo = new Map();

  for (const doc of expenseDocs) {
    const data = doc.data();
    const payments = data.paymentHistory;
    const amount = money(data.amount);
    const paid = money(data.paidAmount) || paymentHistoryTotal(payments);
    const balance = money(data.balanceDue);
    const linkedPayroll = stringValue(data.linkedPayrollRunId) ||
      stringValue(data.extraFields && data.extraFields.linkedPayrollRunId);
    const linkedPo = stringValue(data.linkedPurchaseOrderId) ||
      stringValue(data.extraFields && data.extraFields.linkedPurchaseOrderId) ||
      (doc.id.startsWith("po_") ? doc.id.slice(3) : "");

    if (linkedPayroll) expensesByPayroll.set(linkedPayroll, { id: doc.id, data });
    if (linkedPo) expensesByPo.set(linkedPo, { id: doc.id, data });

    if (Array.isArray(payments) && money(data.paidAmount) > 0 &&
        diffGreaterThan(money(data.paidAmount), paymentHistoryTotal(payments))) {
      rows.push({
        area: "expense",
        id: `expenses/${doc.id}`,
        issue: "paidAmount does not match paymentHistory total",
        expected: paymentHistoryTotal(payments),
        actual: money(data.paidAmount),
      });
    }
    if (amount > 0 && diffGreaterThan(balance, Math.max(0, amount - paid))) {
      rows.push({
        area: "expense",
        id: `expenses/${doc.id}`,
        issue: "balanceDue does not match amount minus paid",
        expected: Math.max(0, money(amount - paid)),
        actual: balance,
      });
    }
  }

  for (const doc of payrollDocs) {
    const data = doc.data();
    const locked = data.locked === true || lower(data.status) === "locked" || data.isLocked === true;
    const total = money(data.adjustedTotalNetPay || data.totalNetPay || data.netPay || data.amount);
    const expense = expensesByPayroll.get(doc.id);
    if (locked && total > 0 && !expense) {
      rows.push({
        area: "payroll",
        id: `payroll_runs/${doc.id}`,
        issue: "locked payroll has no linked payable expense",
        expected: total,
        actual: "",
      });
    } else if (locked && total > 0 && diffGreaterThan(money(expense.data.amount), total)) {
      rows.push({
        area: "payroll",
        id: `payroll_runs/${doc.id}`,
        issue: "linked payroll expense amount mismatch",
        expected: total,
        actual: money(expense.data.amount),
      });
    }
  }

  for (const doc of poDocs) {
    const data = doc.data();
    const status = lower(data.status);
    const value = receivedValue(data);
    const expense = expensesByPo.get(doc.id);
    if (["partial", "received", "closed", "completed"].includes(status) && value > 0 && !expense) {
      rows.push({
        area: "procurement",
        id: `purchase_orders/${doc.id}`,
        issue: "received PO has no linked supplier payable",
        expected: value,
        actual: "",
      });
      continue;
    }
    if (!expense || value <= 0) continue;
    const amount = money(expense.data.amount);
    const paid = money(expense.data.paidAmount) || paymentHistoryTotal(expense.data.paymentHistory);
    const balance = money(expense.data.balanceDue);
    if (diffGreaterThan(amount, value)) {
      rows.push({
        area: "procurement",
        id: `purchase_orders/${doc.id}`,
        issue: "supplier payable amount does not match received PO value",
        expected: value,
        actual: amount,
      });
    }
    if (diffGreaterThan(balance, Math.max(0, value - paid))) {
      rows.push({
        area: "procurement",
        id: `purchase_orders/${doc.id}`,
        issue: "supplier payable balance mismatch",
        expected: Math.max(0, money(value - paid)),
        actual: balance,
      });
    }
  }

  return rows;
}

function posTableQrRows(staleOrders, qrSessions, qrRequests) {
  const activeSessions = qrSessions
    .map((doc) => ({ id: doc.id, data: doc.data() }))
    .filter(({ data }) => !["closed", "expired", "cancelled", "resolved"].includes(lower(data.status)))
    .filter(({ data }) => Array.isArray(data.orderIds) && data.orderIds.length > 0)
    .map(({ id, data }) => ({
      source: "qr_session",
      id: `qr_sessions/${id}`,
      status: lower(data.status || "active"),
      table: stringValue(data.tableName || data.tableId),
      orderIds: (data.orderIds || []).join(", "),
      recommendedAction: "Open table/session in POS and confirm order/payment state",
    }));

  const activeRequests = qrRequests
    .map((doc) => ({ id: doc.id, data: doc.data() }))
    .filter(({ data }) => ["pending", "acknowledged", ""].includes(lower(data.status || "")))
    .map(({ id, data }) => ({
      source: "qr_request",
      id: `qr_service_requests/${id}`,
      status: lower(data.status || "pending"),
      table: stringValue(data.tableName || data.tableId),
      orderIds: stringValue(data.orderId || data.orderIds),
      recommendedAction: "Resolve from floor-plan requests after table/order review",
    }));

  return [
    ...staleOrders
      .filter((order) => order.table || order.orderType.includes("dine") || order.orderType.includes("qr"))
      .map((order) => ({
        source: "stale_order",
        id: `Orders/${order.id}`,
        status: order.status,
        table: order.table,
        orderIds: order.id,
        recommendedAction: order.recommendedAction,
      })),
    ...activeSessions,
    ...activeRequests,
  ];
}

function gitFreezeRows() {
  try {
    const output = execFileSync("git", ["status", "--short"], {
      cwd: process.cwd(),
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
    });
    const rows = output.split("\n").filter(Boolean).map((line) => {
      const status = line.slice(0, 2).trim() || line.slice(0, 2);
      const file = line.slice(3);
      let group = "app code";
      if (file.startsWith("functions/")) group = "functions/scripts";
      if (file.startsWith("build/") || file.startsWith(".firebase/")) group = "generated/build";
      if (/^(scratch|fix_|check_|cleanup|phase|reverse|script|test\.js|logs|diff|analyze|build_)/.test(file)) {
        group = "scratch/do-not-commit";
      }
      return { status, group, file };
    });
    return rows;
  } catch (_) {
    return [];
  }
}

function printTable(title, rows, emptyMessage) {
  console.log(`\n${title}`);
  if (!rows.length) {
    console.log(emptyMessage);
    return;
  }
  console.table(rows.slice(0, 80));
  if (rows.length > 80) console.log(`...${rows.length - 80} more rows omitted.`);
}

async function main() {
  const projectId = argValue("project", process.env.GCLOUD_PROJECT || readDefaultProject());
  if (!projectId) throw new Error("Missing --project=<firebase-project-id>");
  const limit = parseInt(argValue("limit", "0"), 10) || 0;
  const credential = resolveCredential();

  if (!admin.apps.length) {
    admin.initializeApp({ projectId, credential: credential.credential });
  }
  const db = admin.firestore();
  const readErrors = [];

  console.log("Large-screen launch sign-off report");
  console.log("Project:", projectId);
  console.log("Credential:", credential.source);
  console.log("Mode: READ ONLY");
  if (hasFlag("dry-run")) console.log("Dry run: this report never writes.");
  if (limit > 0) console.log("Per-collection limit:", limit);

  const [
    orders,
    expenses,
    payrollRuns,
    purchaseOrders,
    staff,
    notifications,
    qrSessions,
    qrRequests,
  ] = await Promise.all([
    safeGetAll(db, "Orders", limit, readErrors),
    safeGetAll(db, "expenses", limit, readErrors),
    safeGetAll(db, "payroll_runs", limit, readErrors),
    safeGetAll(db, "purchase_orders", limit, readErrors),
    safeGetAll(db, "staff", limit, readErrors),
    safeGetAll(db, "app_notifications", limit, readErrors),
    safeGetAll(db, "qr_sessions", limit, readErrors),
    safeGetAll(db, "qr_service_requests", limit, readErrors),
  ]);

  const staleOrders = staleOrdersFrom(orders);
  const cleanupNotifications = notificationCleanupCandidates(notifications);
  const missingStaffBranches = missingStaffBranchRows(staff);
  const finance = financeRows(expenses, payrollRuns, purchaseOrders);
  const posQr = posTableQrRows(staleOrders, qrSessions, qrRequests);
  const gitRows = gitFreezeRows();

  if (readErrors.length) {
    printTable("Firestore read blockers - signoff incomplete", readErrors.map((row) => ({
      collection: row.collection,
      error: row.error,
    })), "All Firestore collections were read successfully.");
    console.log("\nThis is NOT a clean launch signoff. Re-run with Application Default Credentials or --service-account=/path/key.json.");
  }

  printTable("Stale active orders - manager review required", staleOrders.map((row) => ({
    id: row.id,
    status: row.status,
    ageMinutes: row.ageMinutes,
    branchIds: row.branchIds,
    orderType: row.orderType,
    table: row.table,
    customer: row.customer,
    phone: row.phone,
    total: row.payment.total,
    paid: row.payment.paid,
    balance: row.payment.balance,
    recommendedAction: row.recommendedAction,
  })), readErrors.length ? "Skipped or incomplete because one or more Firestore reads failed." : "No stale active orders found.");

  printTable("Finance / payroll / supplier payable mismatches", finance,
    readErrors.length ? "Skipped or incomplete because one or more Firestore reads failed." :
      "No finance consistency mismatches found by this report.");

  printTable("Legacy system/debug notification cleanup preview", cleanupNotifications,
    readErrors.length ? "Skipped or incomplete because one or more Firestore reads failed." :
      "No active legacy system/debug notifications found.");

  printTable("Staff docs missing canonical branchIds", missingStaffBranches,
    readErrors.length ? "Skipped or incomplete because one or more Firestore reads failed." :
      "No staff docs missing branchIds found.");

  printTable("POS / table / QR stale-state review", posQr,
    readErrors.length ? "Skipped or incomplete because one or more Firestore reads failed." :
      "No POS/table/QR stale-state rows found.");

  const scratchRows = gitRows.filter((row) => row.group === "scratch/do-not-commit" ||
    row.group === "generated/build");
  printTable("Release freeze manifest - files to review before commit", gitRows.map((row) => ({
    status: row.status,
    group: row.group,
    file: row.file,
  })), "Git working tree is clean.");

  if (scratchRows.length) {
    console.log("\nDo not commit until generated/build and scratch/do-not-commit rows are reviewed.");
  }
  console.log("\nPre-deploy verification commands:");
  console.log("  flutter analyze --no-fatal-infos --no-fatal-warnings");
  console.log("  flutter test");
  console.log("  flutter build web --release");
  console.log("\nDo not deploy until this report is reviewed and production write approvals are explicit.");

  if (hasFlag("json")) {
    console.log(JSON.stringify({
      projectId,
      generatedAt: new Date().toISOString(),
      staleOrders,
      finance,
      cleanupNotifications,
      missingStaffBranches,
      posTableQr: posQr,
      git: gitRows,
      readErrors,
    }, null, 2));
  }

  if (readErrors.length) {
    process.exitCode = 1;
  } else if (staleOrders.length || finance.length || missingStaffBranches.length) {
    process.exitCode = 2;
  }
}

main().catch((error) => {
  console.error(`Error: ${error && error.message ? error.message : String(error)}`);
  process.exit(1);
});
