#!/usr/bin/env node
"use strict";

/**
 * Guarded launch-readiness repair preview.
 *
 * Dry-run is the default. Write mode requires:
 *   --confirm=REPAIR_LAUNCH_READINESS_<projectId>
 *
 * This script does not auto-close/cancel stale orders. Orders are always
 * manager-review only. Optional writes are limited to:
 *   1. marking legacy system/debug notifications handled
 *   2. setting branchIds for explicitly mapped staff docs
 *
 * Examples:
 *   node functions/scripts/repair_launch_readiness.js --project=mddprod-2954f --dry-run
 *   node functions/scripts/repair_launch_readiness.js --project=mddprod-2954f --dry-run --staff-branch=staffDocId:branchId
 */

const fs = require("fs");
const path = require("path");
const admin = require("firebase-admin");

const SYSTEM_NOTIFICATION_TYPES = new Set([
  "app_error",
  "runtime_error",
  "flutter_error",
  "debug_error",
  "local_error",
]);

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

function argValue(name, fallback = "") {
  const prefix = `--${name}=`;
  const hit = process.argv.find((arg) => arg.startsWith(prefix));
  return hit ? hit.slice(prefix.length) : fallback;
}

function allArgValues(name) {
  const prefix = `--${name}=`;
  return process.argv
    .filter((arg) => arg.startsWith(prefix))
    .map((arg) => arg.slice(prefix.length));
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

function stringValue(value) {
  return value === undefined || value === null ? "" : String(value).trim();
}

function lower(value) {
  return stringValue(value).toLowerCase();
}

function money(value) {
  if (typeof value === "number") {
    return Number.isFinite(value) ? Math.round(value * 100) / 100 : 0;
  }
  const parsed = parseFloat(String(value ?? "").replace(/,/g, "").trim());
  return Number.isFinite(parsed) ? Math.round(parsed * 100) / 100 : 0;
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

function orderCreatedMs(data) {
  const timestamps = data && typeof data.timestamps === "object" ? data.timestamps : {};
  return (
    toMillis(data.timestamp) ||
    toMillis(data.createdAt) ||
    toMillis(data.createdAtMs) ||
    toMillis(timestamps.createdAt)
  );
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

function isActiveOrder(data) {
  const status = lower(data.status || data.orderStatus || "pending");
  if (TERMINAL_ORDER_STATUSES.has(status)) return false;
  return ACTIVE_ORDER_STATUSES.has(status) || !status;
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

async function getAll(db, collection, limit = 0) {
  let query = db.collection(collection);
  if (limit > 0) query = query.limit(limit);
  return (await query.get()).docs;
}

function parseStaffBranchMappings() {
  const mappings = new Map();
  for (const value of allArgValues("staff-branch")) {
    const [staffId, branchId] = value.split(":").map((part) => stringValue(part));
    if (staffId && branchId) mappings.set(staffId, branchId);
  }
  return mappings;
}

function notificationCandidates(docs) {
  return docs
    .map((doc) => ({ ref: doc.ref, id: doc.id, data: doc.data() }))
    .filter(({ data }) => {
      const type = lower(data.type);
      const category = lower(data.category);
      const status = lower(data.status || "active");
      return (SYSTEM_NOTIFICATION_TYPES.has(type) || category === "system" || category === "debug") &&
        status !== "handled" &&
        status !== "dismissed";
    })
    .map((row) => ({
      ...row,
      update: {
        status: "handled",
        handledAction: "launch_cleanup",
        handledBy: "launch_readiness_script",
        handledByName: "Launch readiness cleanup",
        handledAt: admin.firestore.FieldValue.serverTimestamp(),
        cleanupReason: "Legacy system/debug notification hidden from operational bell.",
      },
    }));
}

function missingStaffCandidates(docs, mappings) {
  return docs
    .map((doc) => ({ ref: doc.ref, id: doc.id, data: doc.data() }))
    .filter(({ data }) => !isDevAdminStaff(data) && !branchIds(data).length)
    .map((row) => {
      const branchId = mappings.get(row.id) || mappings.get(stringValue(row.data.email || row.data.emailLowercase));
      return {
        ...row,
        mappedBranchId: branchId || "",
        update: branchId ? {
          branchIds: [branchId],
          lastUpdatedBy: "launch_readiness_script",
          lastUpdated: admin.firestore.FieldValue.serverTimestamp(),
          repairReason: "Added canonical branchIds after launch readiness dry-run review.",
        } : null,
      };
    });
}

function staleOrderRows(docs) {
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
        balance: paymentState(data).balance,
        recommendedAction: recommendedOrderAction(data),
      };
    })
    .filter((row) => row.ageMinutes >= 120);
}

async function commitUpdates(updates) {
  for (let i = 0; i < updates.length; i += 450) {
    const batch = admin.firestore().batch();
    for (const update of updates.slice(i, i + 450)) {
      batch.set(update.ref, update.data, { merge: true });
    }
    await batch.commit();
  }
}

async function main() {
  const projectId = argValue("project", process.env.GCLOUD_PROJECT || readDefaultProject());
  if (!projectId) throw new Error("Missing --project=<firebase-project-id>");
  const limit = parseInt(argValue("limit", "0"), 10) || 0;
  const expectedConfirm = `REPAIR_LAUNCH_READINESS_${projectId}`;
  const writeMode = argValue("confirm") === expectedConfirm && !hasFlag("dry-run");
  const cleanupNotifications = hasFlag("cleanup-notifications");
  const staffMappings = parseStaffBranchMappings();
  const credential = resolveCredential();

  if (!admin.apps.length) {
    admin.initializeApp({ projectId, credential: credential.credential });
  }
  const db = admin.firestore();

  console.log("Launch readiness repair preview");
  console.log("Project:", projectId);
  console.log("Credential:", credential.source);
  console.log("Mode:", writeMode ? "WRITE" : "DRY RUN");
  if (!writeMode) console.log(`Write mode requires --confirm=${expectedConfirm}`);
  console.log("Stale orders are report-only and are never auto-closed by this script.");

  const [orders, notifications, staff] = await Promise.all([
    getAll(db, "Orders", limit),
    getAll(db, "app_notifications", limit),
    getAll(db, "staff", limit),
  ]);

  const staleOrders = staleOrderRows(orders);
  const notificationRows = notificationCandidates(notifications);
  const staffRows = missingStaffCandidates(staff, staffMappings);

  console.log("\nStale orders requiring manager review:");
  if (staleOrders.length) console.table(staleOrders);
  else console.log("No stale active orders found.");

  console.log("\nLegacy system/debug notifications:");
  if (notificationRows.length) {
    console.table(notificationRows.map((row) => ({
      id: row.id,
      type: lower(row.data.type),
      category: lower(row.data.category),
      status: lower(row.data.status || "active"),
      action: cleanupNotifications ? "mark handled" : "preview only",
    })));
  } else {
    console.log("No legacy system/debug notifications found.");
  }

  console.log("\nStaff missing branchIds:");
  if (staffRows.length) {
    console.table(staffRows.map((row) => ({
      id: row.id,
      email: stringValue(row.data.email || row.data.emailLowercase),
      role: stringValue(row.data.role),
      mappedBranchId: row.mappedBranchId || "(none)",
      action: row.update ? "set branchIds" : "requires --staff-branch=<staffId-or-email>:<branchId>",
    })));
  } else {
    console.log("No staff docs missing branchIds found.");
  }

  const updates = [];
  if (cleanupNotifications) {
    updates.push(...notificationRows.map((row) => ({ ref: row.ref, data: row.update })));
  }
  updates.push(...staffRows
    .filter((row) => row.update)
    .map((row) => ({ ref: row.ref, data: row.update })));

  console.log("\nDocuments that would be updated:", updates.length);
  if (!writeMode || updates.length === 0) return;

  await commitUpdates(updates);
  console.log("Launch readiness repair completed.");
}

main().catch((error) => {
  console.error(`Error: ${error && error.message ? error.message : String(error)}`);
  process.exit(1);
});
