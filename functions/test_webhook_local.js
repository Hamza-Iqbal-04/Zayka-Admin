"use strict";

/**
 * Zayka Admin POS — Webhook Direct Tester
 * ==========================================
 * Invokes the aggregatorWebhookReceiver cloud function directly 
 * to capture detailed error stack traces without emulator overhead.
 */

// Set environment credentials for Firebase Admin
process.env.GOOGLE_APPLICATION_CREDENTIALS = "/Users/jatinsingh/Downloads/mddprod-2954f-firebase-adminsdk-fbsvc-039ce94c81.json";

const fs = require("fs");
const path = require("path");
const { aggregatorWebhookReceiver } = require("./index.js");

const sourceArg = process.argv.find(arg => arg.startsWith("--source="))?.split("=")[1] || "talabat";
const source = sourceArg.toLowerCase().trim();

if (!["talabat", "snoonu", "keeta"].includes(source)) {
  console.error(`❌ Invalid source "${sourceArg}". Supported sources: talabat, snoonu, keeta`);
  process.exit(1);
}

let body = {};
if (source === "talabat") {
  body = {
    orderId: `tlb-api-${Math.floor(100000 + Math.random() * 900000)}`,
    restaurantId: "talabat-mansoura-123",
    payment: { totalAmount: 120.00 },
    items: [
      { title: "Butter Chicken", quantity: 2, price: 50.00 },
      { title: "Garlic Naan", quantity: 4, price: 5.00 }
    ],
    customer: {
      firstName: "John",
      lastName: "Talabat API",
      mobileNumber: "+97455551234"
    },
    delivery: {
      address: "Mansoura Building 14, Doha"
    }
  };
} else if (source === "snoonu") {
  body = {
    id: `sno-api-${Math.floor(100000 + Math.random() * 900000)}`,
    merchant_id: "snoonu-mansoura-123",
    billing: { grand_total: 150.00 },
    cart: {
      items: [
        { item_name: "Chicken Biryani", quantity: 2, unit_price: 60.00 },
        { item_name: "Karak Tea", quantity: 3, unit_price: 10.00 }
      ]
    },
    customer_info: {
      name: "John Snoonu API",
      phone: "+97455555678"
    },
    delivery_location: {
      address_text: "Pearl Qatar, Tower 6, Doha"
    }
  };
} else {
  // Keeta
  body = {
    keetaOrderId: `keeta-api-${Math.floor(100000 + Math.random() * 900000)}`,
    shopId: "keeta-mansoura-123",
    paymentDetails: { payAmount: 110.00 },
    dishList: [
      { dishName: "Paneer Tikka", quantity: 2, unitPrice: 45.00 },
      { dishName: "Butter Naan", quantity: 2, unitPrice: 10.00 }
    ],
    buyerInfo: {
      nickname: "John Keeta API",
      phoneNumber: "+97455559999"
    },
    deliveryInfo: {
      shippingAddress: "West Bay Tower 2, Doha"
    }
  };
}

const req = {
  method: "POST",
  query: { source: source },
  headers: {
    "content-type": "application/json"
  },
  body: body
};

const res = {
  set(name, value) {
    console.log(`[Header] ${name}: ${value}`);
  },
  status(code) {
    console.log(`[Status] ${code}`);
    return this;
  },
  json(data) {
    console.log(`[Response JSON]`, data);
  },
  send(data) {
    console.log(`[Response Send]`, data);
  }
};

console.log("Invoking aggregatorWebhookReceiver...");
aggregatorWebhookReceiver(req, res)
  .then(() => console.log("Execution finished."))
  .catch(err => console.error("❌ Exception caught:", err));
