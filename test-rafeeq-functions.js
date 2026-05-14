#!/usr/bin/env node
"use strict";

const path = require("path");
const admin = require(path.join(__dirname, "functions", "node_modules", "firebase-admin"));

const PROJECT_ID = process.env.FIREBASE_PROJECT_ID || process.env.GCLOUD_PROJECT || "mddprod-2954f";
const REGION = process.env.FUNCTION_REGION || "us-central1";
const FUNCTIONS_EMULATOR_HOST = process.env.FUNCTIONS_EMULATOR_HOST || "127.0.0.1:5001";
const FIRESTORE_EMULATOR_HOST = process.env.FIRESTORE_EMULATOR_HOST || "127.0.0.1:8080";
const FIREBASE_AUTH_EMULATOR_HOST = process.env.FIREBASE_AUTH_EMULATOR_HOST || "127.0.0.1:9099";
const TEST_USER_EMAIL = process.env.RAFEEQ_TEST_USER_EMAIL || "rafeeq.emulator.admin@example.com";
const TEST_USER_PASSWORD = process.env.RAFEEQ_TEST_USER_PASSWORD || "Rafeeq@Test123";

process.env.FIRESTORE_EMULATOR_HOST = FIRESTORE_EMULATOR_HOST;
process.env.FIREBASE_AUTH_EMULATOR_HOST = FIREBASE_AUTH_EMULATOR_HOST;

admin.initializeApp({ projectId: PROJECT_ID });
const db = admin.firestore();
const auth = admin.auth();
const FieldValue = admin.firestore.FieldValue;

function printHeader(title) {
  console.log(`\n=== ${title} ===`);
}

function pass(message, details) {
  console.log(`\u2705 PASS ${message}`);
  if (details !== undefined) console.log(JSON.stringify(details, null, 2));
}

function fail(message, details) {
  console.log(`\u274c FAIL ${message}`);
  if (details !== undefined) console.log(JSON.stringify(details, null, 2));
  process.exit(1);
}

function cleanString(value) {
  return value === undefined || value === null ? "" : String(value).trim();
}

function functionsUrl(name) {
  return `http://${FUNCTIONS_EMULATOR_HOST}/${PROJECT_ID}/${REGION}/${name}`;
}

async function ensureTestUserAndToken() {
  try {
    await auth.getUserByEmail(TEST_USER_EMAIL);
  } catch (error) {
    if (error.code !== "auth/user-not-found") throw error;
    await auth.createUser({
      email: TEST_USER_EMAIL,
      password: TEST_USER_PASSWORD,
      displayName: "Rafeeq Emulator Admin",
      emailVerified: true,
    });
  }

  await db.collection("staff").doc(TEST_USER_EMAIL).set({
    id: TEST_USER_EMAIL,
    uid: TEST_USER_EMAIL,
    email: TEST_USER_EMAIL,
    name: "Rafeeq Emulator Admin",
    displayName: "Rafeeq Emulator Admin",
    role: "super_admin",
    staffType: "staff",
    isActive: true,
    status: "active",
    branchIds: ["old_airport", "mansoura"],
    permissions: {
      orders: true,
      pos: true,
      kds: true,
      settings: true,
    },
    updatedAt: FieldValue.serverTimestamp(),
  }, { merge: true });

  const response = await fetch(
    `http://${FIREBASE_AUTH_EMULATOR_HOST}/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=fake-api-key`,
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        email: TEST_USER_EMAIL,
        password: TEST_USER_PASSWORD,
        returnSecureToken: true,
      }),
    }
  );
  const body = await response.json().catch(() => ({}));
  if (!response.ok || !body.idToken) {
    fail("Could not sign in to the Firebase Auth emulator.", body);
  }
  return body.idToken;
}

async function callFunction(name, data, idToken) {
  const response = await fetch(functionsUrl(name), {
    method: "POST",
    headers: {
      Authorization: `Bearer ${idToken}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ data }),
  });
  const body = await response.json().catch(() => ({}));
  if (!response.ok || body.error) {
    const error = new Error(body.error?.message || `Function ${name} failed`);
    error.response = { status: response.status, body };
    throw error;
  }
  return body.result;
}

async function ensureRafeeqAggregatorConfig() {
  await db.collection("aggregators").doc("rafeeq").set({
    id: "rafeeq",
    aggregatorId: "rafeeq",
    name: "Rafeeq",
    displayName: "Rafeeq",
    sourceKey: "rafeeq",
    isActive: true,
    active: true,
    isBuiltIn: true,
    commissionPercent: 15,
    commissionPerOrder: 1,
    riderRatePerDelivery: 9,
    riderMode: "aggregator",
    branchIds: ["old_airport", "mansoura"],
    allowedBranchIds: ["old_airport", "mansoura"],
    branchRates: {
      old_airport: { commissionPercent: 15, commissionPerOrder: 1, riderRatePerDelivery: 9, riderMode: "aggregator", isEnabled: true },
      mansoura: { commissionPercent: 16, commissionPerOrder: 1, riderRatePerDelivery: 8, riderMode: "aggregator", isEnabled: true },
    },
    apiIntegration: {
      provider: "rafeeq_last_mile",
      enabled: true,
      environment: "qa",
      baseUrl: "https://qa-api-pickanddrop.rafeeq.xyz",
      defaultLocationId: "24086",
      branchLocationIds: {
        old_airport: "24086",
        mansoura: "24086",
      },
      dispatchMode: "manual",
      vehicleChoice: 1,
    },
    updatedAt: FieldValue.serverTimestamp(),
  }, { merge: true });
}

async function findExampleOrder() {
  const preferred = await db.collection("Orders").doc("seed_agg_own_rider_preparing_rafeeq_mn").get();
  if (preferred.exists) return { id: preferred.id, data: preferred.data() || {} };

  const rafeeq = await db.collection("Orders")
    .where("aggregatorSource", "==", "rafeeq")
    .limit(1)
    .get();
  if (!rafeeq.empty) return { id: rafeeq.docs[0].id, data: rafeeq.docs[0].data() || {} };

  const aggregator = await db.collection("Orders")
    .where("source", "==", "aggregator")
    .where("orderType", "==", "delivery")
    .limit(1)
    .get();
  if (!aggregator.empty) return { id: aggregator.docs[0].id, data: aggregator.docs[0].data() || {} };

  fail("No realistic Firestore test order found. Seed the emulator test data first.");
}

async function createTestOrderFromExample() {
  const example = await findExampleOrder();
  const orderId = `test_rafeeq_functions_${Date.now()}`;
  const exampleData = example.data;
  const totalAmount = Number(exampleData.totalAmount || exampleData.grandTotal || 60) || 60;
  const subtotal = Number(exampleData.subtotal || totalAmount) || totalAmount;

  const testOrder = {
    ...exampleData,
    id: orderId,
    orderId,
    source: "aggregator",
    orderSource: "aggregator",
    order_source: "rafeeq",
    Order_source: "RAFEEQ",
    platform: "rafeeq",
    aggregatorSource: "rafeeq",
    aggregatorId: "rafeeq",
    aggregatorName: "Rafeeq",
    aggregatorRiderMode: "aggregator",
    usingAggregatorRider: true,
    deliveryHandledBy: "aggregator",
    fulfillmentMode: "third_party_rider",
    Order_type: "delivery",
    orderType: "delivery",
    status: "preparing",
    orderStatus: "preparing",
    customer: {
      ...(exampleData.customer || {}),
      name: cleanString(exampleData.customer?.name || exampleData.customerName || "Rafeeq Test Customer"),
      phone: cleanString(exampleData.customer?.phone || exampleData.customerPhone || "+97433012345"),
    },
    customerName: cleanString(exampleData.customerName || exampleData.customer?.name || "Rafeeq Test Customer"),
    customerPhone: cleanString(exampleData.customerPhone || exampleData.customer?.phone || "+97433012345"),
    deliveryAddress: "Test Address Doha",
    deliveryAddressDetails: {
      apartment: "101",
      latitude: "25.2854473",
      longitude: "51.5310398",
      building: "10",
      floor: "1",
      zone: "25",
      street: "850",
      name: "Test Address Doha",
      type: "normal",
    },
    subtotal,
    totalAmount,
    grandTotal: totalAmount,
    paymentMethod: "cash",
    paymentStatus: "unpaid",
    dailyOrderNumber: `RFQ-FN-${Date.now()}`,
    externalDelivery: FieldValue.delete(),
    rafeeqOrderId: FieldValue.delete(),
    rafeeqStatus: FieldValue.delete(),
    aggregatorExternalOrderId: FieldValue.delete(),
    updatedAt: FieldValue.serverTimestamp(),
    createdAt: FieldValue.serverTimestamp(),
    testData: true,
    testSourceOrderId: example.id,
  };

  await db.collection("Orders").doc(orderId).set(testOrder, { merge: true });
  return { orderId, exampleId: example.id };
}

async function assertOrderFields(orderId, checks) {
  const snap = await db.collection("Orders").doc(orderId).get();
  if (!snap.exists) fail(`Order ${orderId} does not exist after function call.`);
  const data = snap.data() || {};
  const external = data.externalDelivery || {};
  const failures = checks(external, data).filter(Boolean);
  if (failures.length) {
    fail(`Firestore assertions failed for ${orderId}.`, { failures, externalDelivery: external });
  }
  return { data, external };
}

async function main() {
  const idToken = await ensureTestUserAndToken();
  await ensureRafeeqAggregatorConfig();

  printHeader("STEP 1: CALL rafeeqCreateDelivery");
  const { orderId, exampleId } = await createTestOrderFromExample();
  let createResult;
  try {
    createResult = await callFunction("rafeeqCreateDelivery", { orderId }, idToken);
    pass(`rafeeqCreateDelivery created Rafeeq delivery for ${orderId}.`, {
      sourceExampleOrderId: exampleId,
      result: createResult,
    });
  } catch (error) {
    fail("rafeeqCreateDelivery failed.", error.response || { message: error.message });
  }

  printHeader("STEP 2: CONFIRM FIRESTORE CREATE FIELDS");
  const created = await assertOrderFields(orderId, (external) => [
    external.provider !== "rafeeq" && "externalDelivery.provider is not rafeeq",
    typeof external.externalOrderId !== "number" && "externalDelivery.externalOrderId is missing or not a number",
    external.status !== "created" && "externalDelivery.status is not created",
    !external.lastSyncAt && "externalDelivery.lastSyncAt is missing",
  ]);
  pass("Firestore create fields are present.", created.external);

  printHeader("STEP 3: CALL rafeeqSyncDeliveryStatus");
  let syncResult;
  try {
    syncResult = await callFunction("rafeeqSyncDeliveryStatus", { orderId }, idToken);
  } catch (error) {
    fail("rafeeqSyncDeliveryStatus failed.", error.response || { message: error.message });
  }
  const synced = await assertOrderFields(orderId, (external) => [
    external.provider !== "rafeeq" && "externalDelivery.provider is not rafeeq",
    !external.status && "externalDelivery.status is missing after sync",
    !external.lastSyncAt && "externalDelivery.lastSyncAt is missing after sync",
    external.lastSyncSource !== "manual" && "externalDelivery.lastSyncSource is not manual after sync",
    !external.rawStatus && "externalDelivery.rawStatus is missing after sync",
  ]);
  pass("Firestore updated with latest Rafeeq status.", {
    result: syncResult,
    externalDelivery: synced.external,
  });

  printHeader("STEP 4: CALL rafeeqCancelDelivery");
  let cancelResult;
  try {
    cancelResult = await callFunction("rafeeqCancelDelivery", {
      orderId,
      comment: "Test cancellation",
    }, idToken);
  } catch (error) {
    fail("rafeeqCancelDelivery failed.", error.response || { message: error.message });
  }
  const cancelled = await assertOrderFields(orderId, (external) => [
    external.status !== "cancel_requested" && "externalDelivery.status is not cancel_requested",
  ]);
  pass("Firestore updated to cancel_requested.", {
    result: cancelResult,
    externalDelivery: cancelled.external,
  });
}

main().catch((error) => {
  fail("Unexpected test script error.", { message: error.message, stack: error.stack });
});
