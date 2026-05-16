#!/usr/bin/env node
"use strict";

/**
 * Read-only launch audit for the large-screen admin app.
 *
 * This script never writes to Firestore. It scans the data shapes that most
 * often break large-screen launch flows: branch scoping, stale POS/QR/table
 * orders, payroll/expense/payable consistency, procurement receiving, inventory
 * stock, perishable batches, and legacy system notifications.
 *
 * Usage:
 *   node functions/scripts/audit_launch_readiness.js --project=mddprod-2954f --service-account=/absolute/path/key.json
 */

const fs = require("fs");
const path = require("path");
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

function parseBoolFlag(name) {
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

function resolveCredential(args) {
  const credentialPath = String(
    args["service-account"] ||
      args.credentials ||
      process.env.GOOGLE_APPLICATION_CREDENTIALS ||
      ""
  ).trim();
  const credentialJson = String(process.env.FIREBASE_SERVICE_ACCOUNT_JSON || "").trim();

  if (credentialPath) {
    const absolutePath = path.resolve(credentialPath);
    const serviceAccount = JSON.parse(fs.readFileSync(absolutePath, "utf8"));
    return {
      credential: admin.credential.cert(serviceAccount),
      projectId: serviceAccount.project_id || "",
      source: absolutePath,
    };
  }

  if (credentialJson) {
    const serviceAccount = JSON.parse(credentialJson);
    return {
      credential: admin.credential.cert(serviceAccount),
      projectId: serviceAccount.project_id || "",
      source: "FIREBASE_SERVICE_ACCOUNT_JSON",
    };
  }

  return {
    credential: admin.credential.applicationDefault(),
    projectId: "",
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

function paymentHistoryTotal(history) {
  if (!Array.isArray(history)) return 0;
  return money(history.reduce((sum, payment) => sum + money(payment && payment.amount), 0));
}

function issue(issues, severity, area, id, message, details = {}) {
  issues.push({
    severity,
    area,
    id,
    message,
    ...details,
  });
}

async function getAll(db, collection, limit) {
  let query = db.collection(collection);
  if (limit > 0) query = query.limit(limit);
  const snap = await query.get();
  return snap.docs;
}

async function auditBranchIds(issues, docs, collection, severity = "P1") {
  for (const doc of docs) {
    const ids = branchIds(doc.data());
    if (!ids.length) {
      issue(issues, severity, collection, `${collection}/${doc.id}`, "Missing canonical branchIds.", {
        collection,
        docId: doc.id,
      });
    }
  }
}

async function auditOrders(issues, docs) {
  const now = Date.now();
  for (const doc of docs) {
    const data = doc.data();
    const ids = branchIds(data);
    const status = lower(data.status || data.orderStatus || "");
    const createdMs = orderCreatedMs(data);
    const ageMinutes = createdMs > 0 ? Math.floor((now - createdMs) / 60000) : 0;
    const total = money(data.totalAmount || data.grandTotal || data.amount || data.total);
    const paid = money(data.paidAmount) || paymentHistoryTotal(data.paymentHistory);
    const balance = money(data.balanceDue);

    if (!ids.length) {
      issue(issues, "P1", "orders", `Orders/${doc.id}`, "Order is missing branchIds.", {
        status,
        createdMs,
      });
    }
    if (!createdMs) {
      issue(issues, "P2", "orders", `Orders/${doc.id}`, "Order has no parseable created/timestamp field.", {
        status,
      });
    }
    if (isActiveOrder(data) && createdMs && ageMinutes >= 120) {
      issue(issues, ageMinutes >= 1440 ? "P1" : "P2", "orders", `Orders/${doc.id}`,
        "Active order is stale and needs manager review.", {
          status,
          ageMinutes,
          branchIds: ids,
          orderType: data.Order_type || data.orderType || "",
        });
    }
    if (total < 0 || paid < 0 || balance < 0) {
      issue(issues, "P1", "orders", `Orders/${doc.id}`, "Order has negative monetary values.", {
        total,
        paid,
        balance,
      });
    }
    if (!Array.isArray(data.items || data.orderItems)) {
      issue(issues, "P2", "orders", `Orders/${doc.id}`, "Order items/orderItems is missing or malformed.", {
        status,
      });
    }
  }
}

async function auditExpenses(issues, docs) {
  for (const doc of docs) {
    const data = doc.data();
    const amount = money(data.amount);
    const paid = money(data.paidAmount) || paymentHistoryTotal(data.paymentHistory);
    const balance = money(data.balanceDue);
    const payments = data.paymentHistory;
    const sourceType = lower(data.sourceType || (data.extraFields && data.extraFields.sourceType));

    if (!branchIds(data).length) {
      issue(issues, "P1", "expenses", `expenses/${doc.id}`, "Expense is missing branchIds.");
    }
    if (payments !== undefined && !Array.isArray(payments)) {
      issue(issues, "P1", "expenses", `expenses/${doc.id}`, "Expense paymentHistory is not an array.");
    }
    if (amount < 0 || paid < 0 || balance < 0) {
      issue(issues, "P1", "expenses", `expenses/${doc.id}`, "Expense has negative monetary values.", {
        amount,
        paid,
        balance,
      });
    }
    if (amount > 0 && paid - amount > 0.01) {
      issue(issues, "P1", "expenses", `expenses/${doc.id}`, "Expense paid amount exceeds expense amount.", {
        amount,
        paid,
      });
    }
    if (sourceType === "payroll" && paid > 0 && (!Array.isArray(payments) || payments.length === 0)) {
      issue(issues, "P2", "expenses", `expenses/${doc.id}`, "Payroll expense shows paidAmount without payment history.");
    }
  }
}

async function auditPayroll(issues, payrollDocs, expenseDocs) {
  const payrollExpenseIds = new Set();
  for (const expenseDoc of expenseDocs) {
    const data = expenseDoc.data();
    const linked = stringValue(data.linkedPayrollRunId) ||
      stringValue(data.extraFields && data.extraFields.linkedPayrollRunId);
    if (linked) payrollExpenseIds.add(linked);
  }
  for (const doc of payrollDocs) {
    const data = doc.data();
    const locked = data.locked === true || lower(data.status) === "locked" || data.isLocked === true;
    const total = money(data.adjustedTotalNetPay || data.totalNetPay || data.netPay || data.amount);
    if (!branchIds(data).length) {
      issue(issues, "P1", "payroll", `payroll_runs/${doc.id}`, "Payroll run is missing branchIds.");
    }
    if (locked && total > 0 && !payrollExpenseIds.has(doc.id)) {
      issue(issues, "P1", "payroll", `payroll_runs/${doc.id}`, "Locked payroll run has no linked payroll expense/payable.");
    }
  }
}

async function auditPurchaseOrders(issues, poDocs, expenseDocs) {
  const expenseByPo = new Set();
  for (const expenseDoc of expenseDocs) {
    const data = expenseDoc.data();
    const linked = stringValue(data.linkedPurchaseOrderId) ||
      stringValue(data.extraFields && data.extraFields.linkedPurchaseOrderId) ||
      (expenseDoc.id.startsWith("po_") ? expenseDoc.id.slice(3) : "");
    if (linked) expenseByPo.add(linked);
  }

  for (const doc of poDocs) {
    const data = doc.data();
    const status = lower(data.status);
    const lines = Array.isArray(data.lineItems) ? data.lineItems : [];
    let receivedValue = 0;
    let hasReceivedQty = false;

    if (!branchIds(data).length) {
      issue(issues, "P1", "procurement", `purchase_orders/${doc.id}`, "Purchase order is missing branchIds.");
    }
    if (!stringValue(data.supplierId) && !stringValue(data.supplierName)) {
      issue(issues, "P2", "procurement", `purchase_orders/${doc.id}`, "Purchase order is missing supplier details.");
    }
    if (!Array.isArray(data.lineItems) || lines.length === 0) {
      issue(issues, "P1", "procurement", `purchase_orders/${doc.id}`, "Purchase order has no lineItems.");
    }

    for (const [index, line] of lines.entries()) {
      const ordered = money(line && (line.qty || line.quantity || line.orderedQty));
      const received = money(line && (line.receivedQty || line.receivedQuantity));
      const unitCost = money(line && (line.unitCost || line.costPerUnit || line.price));
      if (received > 0) hasReceivedQty = true;
      if (received > ordered && ordered > 0) {
        issue(issues, "P2", "procurement", `purchase_orders/${doc.id}`,
          "Purchase order line is over-received.", { line: index + 1, ordered, received });
      }
      receivedValue += received * unitCost;
    }

    if (["partial", "received", "closed", "completed"].includes(status) &&
        hasReceivedQty &&
        receivedValue > 0 &&
        !expenseByPo.has(doc.id)) {
      issue(issues, "P1", "procurement", `purchase_orders/${doc.id}`,
        "Received purchase order has no linked supplier payable expense.", {
          receivedValue: money(receivedValue),
        });
    }
  }
}

async function auditInventory(issues, ingredientDocs, movementDocs) {
  for (const doc of ingredientDocs) {
    const data = doc.data();
    if (!branchIds(data).length) {
      issue(issues, "P1", "inventory", `ingredients/${doc.id}`, "Ingredient is missing branchIds.");
    }
    const stocks = data.branchStocks && typeof data.branchStocks === "object" ? data.branchStocks : {};
    for (const [branchId, qty] of Object.entries(stocks)) {
      const amount = money(qty);
      if (amount < 0) {
        issue(issues, "P1", "inventory", `ingredients/${doc.id}`,
          "Ingredient has negative stock.", { branchId, quantity: amount });
      }
    }
    const isPerishable = data.isPerishable === true || money(data.shelfLifeDays) > 0;
    const batches = data.branchExpiryBatches;
    if (isPerishable && batches && typeof batches === "object") {
      for (const [branchId, rawBatches] of Object.entries(batches)) {
        if (!Array.isArray(rawBatches)) continue;
        for (const [index, batch] of rawBatches.entries()) {
          const qty = money(batch && batch.quantity);
          const expiry = toMillis(batch && (batch.expiryDate || batch.expiresAt));
          if (qty > 0 && !expiry) {
            issue(issues, "P1", "inventory", `ingredients/${doc.id}`,
              "Perishable batch has usable quantity with unknown expiry.", {
                branchId,
                batchIndex: index,
              });
          }
        }
      }
    }
  }

  for (const doc of movementDocs) {
    const data = doc.data();
    const qty = money(data.quantity || data.qty || data.adjustedQuantity);
    if (!branchIds(data).length) {
      issue(issues, "P2", "stock_movements", `stock_movements/${doc.id}`,
        "Stock movement is missing branchIds.");
    }
    if (!Number.isFinite(qty)) {
      issue(issues, "P1", "stock_movements", `stock_movements/${doc.id}`,
        "Stock movement quantity is malformed.");
    }
    if (!stringValue(data.sourceType) && !stringValue(data.movementType)) {
      issue(issues, "P2", "stock_movements", `stock_movements/${doc.id}`,
        "Stock movement is missing source/movement type.");
    }
  }
}

async function auditNotifications(issues, docs) {
  for (const doc of docs) {
    const data = doc.data();
    const type = lower(data.type);
    const category = lower(data.category);
    const status = lower(data.status || "active");
    if ((SYSTEM_NOTIFICATION_TYPES.has(type) || category === "system" || category === "debug") &&
        status !== "handled" &&
        status !== "dismissed") {
      issue(issues, "P2", "notifications", `app_notifications/${doc.id}`,
        "Active system/debug notification should not appear in normal dashboard alerts.", {
          type,
          category,
          status,
        });
    }
    if (!toMillis(data.createdAtMs || data.createdAt)) {
      issue(issues, "P3", "notifications", `app_notifications/${doc.id}`,
        "Notification has no parseable createdAtMs/createdAt.");
    }
  }
}

async function main() {
  const args = {};
  for (const arg of process.argv.slice(2)) {
    if (!arg.startsWith("--")) continue;
    const [key, ...rest] = arg.slice(2).split("=");
    args[key] = rest.length ? rest.join("=") : true;
  }

  const projectId = argValue("project", process.env.GCLOUD_PROJECT || readDefaultProject());
  if (!projectId) throw new Error("Missing --project=<firebase-project-id>");
  const limit = parseInt(argValue("limit", "0"), 10) || 0;
  const json = parseBoolFlag("json");
  const credential = resolveCredential(args);

  if (!admin.apps.length) {
    admin.initializeApp({
      projectId,
      credential: credential.credential,
    });
  }
  const db = admin.firestore();
  const issues = [];

  console.log("Large-screen launch readiness audit");
  console.log("Project:", projectId);
  console.log("Credential:", credential.source);
  console.log("Mode: READ ONLY");
  if (limit > 0) console.log("Per-collection limit:", limit);

  const [
    orders,
    expenses,
    payrollRuns,
    purchaseOrders,
    ingredients,
    stockMovements,
    staff,
    notifications,
  ] = await Promise.all([
    getAll(db, "Orders", limit),
    getAll(db, "expenses", limit),
    getAll(db, "payroll_runs", limit),
    getAll(db, "purchase_orders", limit),
    getAll(db, "ingredients", limit),
    getAll(db, "stock_movements", limit),
    getAll(db, "staff", limit),
    getAll(db, "app_notifications", limit),
  ]);

  await auditOrders(issues, orders);
  await auditExpenses(issues, expenses);
  await auditPayroll(issues, payrollRuns, expenses);
  await auditPurchaseOrders(issues, purchaseOrders, expenses);
  await auditInventory(issues, ingredients, stockMovements);
  await auditBranchIds(issues, staff, "staff", "P2");
  await auditNotifications(issues, notifications);

  const counts = issues.reduce((acc, item) => {
    acc[item.severity] = (acc[item.severity] || 0) + 1;
    return acc;
  }, {});
  console.log("\nIssue counts:");
  console.table([
    { severity: "P0", count: counts.P0 || 0 },
    { severity: "P1", count: counts.P1 || 0 },
    { severity: "P2", count: counts.P2 || 0 },
    { severity: "P3", count: counts.P3 || 0 },
  ]);

  const byArea = issues.reduce((acc, item) => {
    acc[item.area] = (acc[item.area] || 0) + 1;
    return acc;
  }, {});
  console.log("Issues by area:");
  console.table(Object.entries(byArea).map(([area, count]) => ({ area, count })));

  const important = issues.filter((item) => item.severity === "P0" || item.severity === "P1");
  if (important.length) {
    console.log("\nCritical issues:");
    console.table(important.slice(0, 50).map((item) => ({
      severity: item.severity,
      area: item.area,
      id: item.id,
      message: item.message,
    })));
    if (important.length > 50) {
      console.log(`...${important.length - 50} more critical issues omitted from table.`);
    }
  }

  if (json) {
    console.log(JSON.stringify({ projectId, generatedAt: new Date().toISOString(), issues }, null, 2));
  }

  if (issues.some((item) => item.severity === "P0" || item.severity === "P1")) {
    process.exitCode = 2;
  }
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
