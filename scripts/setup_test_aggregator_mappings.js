#!/usr/bin/env node
"use strict";

/**
 * Zayka Admin POS — Setup Test Aggregator Mappings
 * ===================================================
 * Configures mock branch store mapping IDs for Talabat, Snoonu, and Keeta 
 * in the Firestore 'aggregators' collection to enable local/live API testing.
 */

const fs = require("fs");
const path = require("path");
const { initializeApp, cert } = require("firebase-admin/app");
const { getFirestore } = require("firebase-admin/firestore");

const saKeyPath = "/Users/jatinsingh/Downloads/mddprod-2954f-firebase-adminsdk-fbsvc-039ce94c81.json";

async function main() {
  if (!fs.existsSync(saKeyPath)) {
    console.error("❌ Service account key not found at: " + saKeyPath);
    process.exit(1);
  }

  console.log("Initializing Firebase Admin SDK for mddprod-2954f...");
  initializeApp({
    credential: cert(JSON.parse(fs.readFileSync(saKeyPath, "utf8"))),
    projectId: "mddprod-2954f"
  });

  const db = getFirestore();

  console.log("Setting up default test aggregator configurations in Firestore...");

  // We set webhookSecret to "" (empty string) to bypass HMAC signature checks during testing
  const talabatConfig = {
    orderApiConfig: {
      webhookSecret: "",
      branchStoreIds: {
        mansoura: "talabat-mansoura-123",
        old_airport: "talabat-oldairport-123"
      }
    }
  };

  const snoonuConfig = {
    orderApiConfig: {
      webhookSecret: "",
      branchStoreIds: {
        mansoura: "snoonu-mansoura-123",
        old_airport: "snoonu-oldairport-123"
      }
    }
  };

  const keetaConfig = {
    orderApiConfig: {
      webhookSecret: "",
      branchStoreIds: {
        mansoura: "keeta-mansoura-123",
        old_airport: "keeta-oldairport-123"
      }
    }
  };

  await db.collection("aggregators").doc("talabat").set(talabatConfig, { merge: true });
  await db.collection("aggregators").doc("snoonu").set(snoonuConfig, { merge: true });
  await db.collection("aggregators").doc("keeta").set(keetaConfig, { merge: true });

  console.log("✅ Success! Test aggregator mappings configured.");
  console.log("--------------------------------------------------");
  console.log("Mock Store Mappings for Branch ID 'mansoura':");
  console.log("  • Talabat Restaurant ID:  talabat-mansoura-123");
  console.log("  • Snoonu Merchant ID:     snoonu-mansoura-123");
  console.log("  • Keeta Shop ID:          keeta-mansoura-123");
  
  process.exit(0);
}

main().catch(err => {
  console.error("❌ Error setting up mappings:", err);
  process.exit(1);
});
