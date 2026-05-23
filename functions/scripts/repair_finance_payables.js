"use strict";

/**
 * Safely repairs legacy finance documents after the accrual/payable flow change.
 *
 * Dry-run by default:
 *   node functions/scripts/repair_finance_payables.js --project=mddprod-2954f --dry-run
 *
 * Write mode requires:
 *   node functions/scripts/repair_finance_payables.js --project=mddprod-2954f --confirm=REPAIR_FINANCE_PAYABLES_mddprod-2954f
 */

const fs = require("fs");
const path = require("path");
const admin = require("firebase-admin");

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
    if (!fs.existsSync(absolutePath)) {
      throw new Error(`Service account file not found: ${absolutePath}`);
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

function argValue(name, fallback = "") {
  const prefix = `--${name}=`;
  const hit = process.argv.find((arg) => arg.startsWith(prefix));
  return hit ? hit.slice(prefix.length) : fallback;
}

function hasFlag(name) {
  return process.argv.includes(`--${name}`);
}

function money(value) {
  const parsed = typeof value === "number"
    ? value
    : parseFloat(String(value ?? "").replace(/,/g, "").trim());
  return Number.isFinite(parsed) && parsed > 0
    ? Math.round(parsed * 100) / 100
    : 0;
}

function stringValue(value) {
  return value === undefined || value === null ? "" : String(value).trim();
}

function paymentAmount(payments) {
  if (!Array.isArray(payments)) return 0;
  return money(payments.reduce((sum, payment) => sum + money(payment?.amount), 0));
}

function isAutoPayrollPayment(payment) {
  const method = stringValue(payment?.method).toLowerCase();
  const id = stringValue(payment?.id).toLowerCase();
  const reference = stringValue(payment?.reference).toLowerCase();
  return method === "auto_payroll" ||
    id.startsWith("payroll_") ||
    reference.startsWith("payroll_");
}

function isPayrollExpense(id, data) {
  const tags = Array.isArray(data.tags) ? data.tags.map((tag) => stringValue(tag).toLowerCase()) : [];
  return stringValue(data.sourceType).toLowerCase() === "payroll" ||
    stringValue(data.linkedPayrollRunId) ||
    data.category === "salaries" ||
    tags.includes("payroll") ||
    id.startsWith("payroll_");
}

function receivedPurchaseAmount(po) {
  const rows = Array.isArray(po.lineItems) ? po.lineItems : [];
  let total = 0;
  for (const row of rows) {
    const receivedQty = money(row?.receivedQty);
    const unitCost = money(row?.unitCost);
    if (receivedQty > 0 && unitCost > 0) total += receivedQty * unitCost;
  }
  return money(total);
}

async function main() {
  const projectId = argValue("project", process.env.GCLOUD_PROJECT || process.env.GOOGLE_CLOUD_PROJECT || "");
  if (!projectId) throw new Error("Missing --project=<firebase-project-id>");

  const dryRun = hasFlag("dry-run");
  const confirm = argValue("confirm");
  const expectedConfirm = `REPAIR_FINANCE_PAYABLES_${projectId}`;
  const writeMode = !dryRun && confirm === expectedConfirm;

  if (!admin.apps.length) {
    const { credential, source } = resolveCredential();
    console.log("Credentials:", source);
    admin.initializeApp({ projectId, credential });
  }
  const db = admin.firestore();

  console.log("Finance payable repair");
  console.log("Project:", projectId);
  console.log("Mode:", writeMode ? "WRITE" : "DRY RUN");
  if (!writeMode) {
    console.log(`Write mode requires --confirm=${expectedConfirm}`);
  }

  const expenseSnap = await db.collection("expenses").get();
  const updates = [];

  for (const doc of expenseSnap.docs) {
    const data = doc.data();
    const payments = Array.isArray(data.paymentHistory) ? data.paymentHistory : [];
    const amount = money(data.amount);

    if (isPayrollExpense(doc.id, data)) {
      const hasOnlyAutoPayrollPayments = payments.length > 0 && payments.every(isAutoPayrollPayment);
      if (hasOnlyAutoPayrollPayments) {
        updates.push({
          ref: doc.ref,
          reason: "legacy_auto_paid_payroll_to_payable",
          data: {
            sourceType: "payroll",
            payableSource: "payroll",
            payableStatus: "payable",
            status: "active",
            paymentHistory: [],
            paidAmount: 0,
            balanceDue: amount,
            lastPaidDate: null,
            nextDueDate: data.startDate || data.nextDueDate || null,
            repairedAt: admin.firestore.FieldValue.serverTimestamp(),
            repairReason: "Converted legacy auto_payroll payment into unpaid payroll payable.",
          },
        });
      }
      continue;
    }

    const linkedPoId = stringValue(data.linkedPurchaseOrderId) ||
      (doc.id.startsWith("po_") ? doc.id.slice(3) : "");
    if (!linkedPoId) continue;

    const poSnap = await db.collection("purchase_orders").doc(linkedPoId).get();
    if (!poSnap.exists) continue;
    const po = poSnap.data();
    const status = stringValue(po.status).toLowerCase();
    const paid = paymentAmount(payments);
    const isReceived = ["partial", "received", "closed", "completed"].includes(status);

    if (!isReceived && paid === 0) {
      updates.push({
        ref: doc.ref,
        reason: "unreceived_po_payable_cancelled",
        data: {
          status: "cancelled",
          payableStatus: "cancelled",
          balanceDue: 0,
          paidAmount: 0,
          repairedAt: admin.firestore.FieldValue.serverTimestamp(),
          repairReason: "Approved/submitted purchase order has not been received, so no payable should exist.",
        },
      });
      continue;
    }

    if (isReceived) {
      const receivedAmount = receivedPurchaseAmount(po);
      const balanceDue = Math.max(0, money(receivedAmount - paid));
      updates.push({
        ref: doc.ref,
        reason: "received_po_payable_recalculated",
        data: {
          amount: receivedAmount,
          paidAmount: paid,
          balanceDue,
          payableStatus: balanceDue <= 0.01 ? "paid" : (paid > 0 ? "partial" : "payable"),
          status: balanceDue <= 0.01 ? "completed" : "active",
          sourceType: "purchase_order",
          payableSource: "procurement",
          repairedAt: admin.firestore.FieldValue.serverTimestamp(),
          repairReason: "Recalculated supplier payable from received PO quantity.",
        },
      });
    }
  }

  console.table(updates.map((update) => ({
    id: update.ref.id,
    reason: update.reason,
    status: update.data.status,
    payableStatus: update.data.payableStatus,
    amount: update.data.amount ?? "",
    balanceDue: update.data.balanceDue ?? "",
  })));
  console.log("Documents to update:", updates.length);

  if (!writeMode || updates.length === 0) return;

  for (let i = 0; i < updates.length; i += 450) {
    const batch = db.batch();
    for (const update of updates.slice(i, i + 450)) {
      batch.set(update.ref, update.data, { merge: true });
    }
    await batch.commit();
  }
  console.log("Repair completed.");
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
