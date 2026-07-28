#!/usr/bin/env node
"use strict";

// ⚠️ QA ENVIRONMENT ONLY — never change the BASE_URL to production

const BASE_URL = "https://qa-api-pickanddrop.rafeeq.xyz";
const CLIENT_ID = process.env.RAFEEQ_CLIENT_ID || "ingridkichen@gorafeeq.com";
const CLIENT_SECRET = "678dans2vhtza1iqisoh056qqhn9yie51amdv";

const TEST_PAYLOAD = {
  location_id: "24115",
  customer: {
    name: "Test Customer",
    mobile_number: "33012345",
  },
  address: {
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
  order: {
    sub_total: 50,
    delivery: 10,
    total: 60,
    payment_mode: "COD",
    pre_order: false,
    vehicle_choice: 1,
    merchant_order_id: "TEST-001",
  },
  items: [
    {
      name: "Test Burger",
      quantity: 1,
      amount: 50,
      total: 50,
    },
  ],
};

function rafeeqHeaders() {
  return {
    r_client_id: CLIENT_ID,
    r_client_secret: CLIENT_SECRET,
    Accept: "application/json",
    "Content-Type": "application/json",
  };
}

function printHeader(title) {
  console.log(`\n=== ${title} ===`);
}

function printJson(value) {
  console.log(JSON.stringify(value, null, 2));
}

function parseBody(text) {
  if (!text) return null;
  try {
    return JSON.parse(text);
  } catch (_) {
    return { raw: text };
  }
}

function extractOrderId(response) {
  const candidates = [
    response?.ORDER_ID,
    response?.order_id,
    response?.orderId,
    response?.id,
    response?.data?.ORDER_ID,
    response?.data?.order_id,
    response?.data?.orderId,
    response?.data?.id,
  ];
  return candidates.find((value) => value !== undefined && value !== null && `${value}`.trim()) || "";
}

async function request(method, path, body, options = {}) {
  const response = await fetch(`${BASE_URL}${path}`, {
    method,
    headers: rafeeqHeaders(),
    redirect: options.redirect || "follow",
    body: body === undefined ? undefined : JSON.stringify(body),
  });

  const text = await response.text();
  const data = parseBody(text);
  const result = {
    status: response.status,
    statusText: response.statusText,
    headers: Object.fromEntries(response.headers.entries()),
    body: data,
  };

  if (response.status === 401) {
    console.log("\u274c FAIL");
    printJson(result);
    console.log("Check your credentials");
    process.exit(1);
  }

  if (response.status === 500) {
    console.log("\u274c FAIL");
    printJson(result);
    console.log("Rafeeq server error \u2014 try again later");
    process.exit(1);
  }

  if (!response.ok && !(options.allow302 && response.status === 302)) {
    console.log("\u274c FAIL");
    printJson(result);
    process.exit(1);
  }

  return result;
}

async function main() {
  let orderId = "";

  printHeader("STEP 1: CREATE ORDER");
  const createResult = await request("POST", "/api/v1/orders/", TEST_PAYLOAD);
  orderId = extractOrderId(createResult.body);
  if (!orderId) {
    console.log("\u274c FAIL");
    printJson(createResult);
    console.log("Create order response did not include ORDER_ID.");
    process.exit(1);
  }
  console.log("\u2705 PASS");
  console.log(`ORDER_ID: ${orderId}`);
  printJson(createResult);

  printHeader("STEP 2: GET ORDER BY ID");
  const getResult = await request("GET", `/api/v1/orders/${encodeURIComponent(orderId)}`);
  const orderBody = Array.isArray(getResult.body) ? getResult.body[0] : getResult.body;
  console.log("\u2705 PASS");
  console.log(`order_status_txt: ${orderBody?.order_status_txt ?? "(missing)"}`);
  console.log(`driver_status_txt: ${orderBody?.driver_status_txt ?? "(missing)"}`);
  printJson(getResult);

  printHeader("STEP 3: TRACK ORDER");
  const trackResult = await request(
    "GET",
    `/api/v1/orders/${encodeURIComponent(orderId)}/track`,
    undefined,
    { allow302: true, redirect: "manual" }
  );
  if (trackResult.status === 302) {
    console.log("\u2705 PASS");
    console.log("Tracking not yet available \u2014 driver not assigned yet");
    printJson(trackResult);
  } else {
    console.log("\u2705 PASS");
    printJson(trackResult);
  }

  printHeader("STEP 4: GET ALL ORDERS");
  const listResult = await request("GET", "/api/v1/orders/");
  const orders = Array.isArray(listResult.body)
    ? listResult.body
    : Array.isArray(listResult.body?.data)
      ? listResult.body.data
      : [];
  const appears = orders.some((order) => `${extractOrderId(order)}` === `${orderId}`);
  if (!appears) {
    console.log("\u274c FAIL");
    console.log(`Orders returned: ${orders.length}`);
    console.log(`Test order ${orderId} was not found in the list.`);
    printJson(listResult);
    process.exit(1);
  }
  console.log("\u2705 PASS");
  console.log(`Orders returned: ${orders.length}`);
  console.log(`Test order appears: ${appears}`);
  printJson(listResult);

  printHeader("STEP 5: CANCEL ORDER");
  const cancelResult = await request("POST", "/api/v1/orders/lms/cancel", {
    order_id: orderId,
    comment: "Test cancellation",
  });
  console.log("\u2705 PASS");
  console.log("Rafeeq cancellation response received.");
  console.log("Note: { message: \"Request has been sent\" } means cancel_requested, not instant cancellation.");
  printJson(cancelResult);
}

main().catch((error) => {
  console.log("\u274c FAIL");
  console.error(error);
  process.exit(1);
});
