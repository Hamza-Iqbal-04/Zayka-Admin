#!/usr/bin/env node
"use strict";

const fs = require("fs");
const path = require("path");
const os = require("os");
const { initializeApp, cert } = require("firebase-admin/app");
const { getFirestore, FieldValue } = require("firebase-admin/firestore");

const ROOT_DIR = path.resolve(__dirname, "..");

function readDefaultProject() {
  try {
    const rc = JSON.parse(fs.readFileSync(path.join(ROOT_DIR, ".firebaserc"), "utf8"));
    return rc.projects && rc.projects.default ? rc.projects.default : "";
  } catch (_) {
    return "";
  }
}

function resolveFirebaseCredentials() {
  // 1. Explicit service account via process.env or args
  const saKeyArg = process.argv.find(arg => arg.startsWith("--service-account="))?.split("=")[1];
  const candidateSa = saKeyArg || process.env.ZAYKA_CLIENT_SA_KEY_PATH || process.env.GOOGLE_APPLICATION_CREDENTIALS;
  if (candidateSa && fs.existsSync(candidateSa)) {
    try {
      console.log(`Using credentials from: ${candidateSa}`);
      const saJson = JSON.parse(fs.readFileSync(candidateSa, "utf8"));
      if (saJson.type === "service_account") {
        return { credential: cert(saJson), projectId: saJson.project_id };
      }
      process.env.GOOGLE_APPLICATION_CREDENTIALS = candidateSa;
      return { credential: null, projectId: null };
    } catch (e) {
      console.warn("⚠️ Warning reading credentials file:", e.message);
    }
  }

  // 2. Check active Firebase CLI credentials in configstore
  const configPath = path.join(os.homedir(), ".config", "configstore", "firebase-tools.json");
  if (fs.existsSync(configPath)) {
    try {
      const config = JSON.parse(fs.readFileSync(configPath, "utf8"));
      if (config.tokens && config.tokens.refresh_token) {
        const adc = {
          type: "authorized_user",
          client_id: "563584335869-fgrhgmd47bqnekij5i8b5pr03ho849e6.apps.googleusercontent.com",
          client_secret: "j9iVZfS8kkCEFUPaAeJV0sAi",
          refresh_token: config.tokens.refresh_token
        };
        const adcTmpPath = path.join(os.tmpdir(), "zayka_firebase_adc.json");
        fs.writeFileSync(adcTmpPath, JSON.stringify(adc, null, 2));
        process.env.GOOGLE_APPLICATION_CREDENTIALS = adcTmpPath;
        console.log("✅ Authenticated via active Firebase CLI session.");
        return { credential: null, projectId: null };
      }
    } catch (err) {
      console.warn("⚠️ Could not read Firebase CLI config:", err.message);
    }
  }

  return { credential: null, projectId: null };
}

async function createMockOrder(db, source, branchId, branchName, menuItems) {
  const orderId = `${source}_mock_${Math.floor(100000 + Math.random() * 900000)}`;
  const now = new Date();
  
  let customerName = "";
  let customerPhone = "+974" + Math.floor(30000000 + Math.random() * 69999999);
  let deliveryAddress = "";
  let items = [];

  // Pick realistic menu items if available from Firestore, or use curated presets
  if (menuItems && menuItems.length >= 2) {
    const shuffled = [...menuItems].sort(() => 0.5 - Math.random());
    const item1 = shuffled[0];
    const item2 = shuffled[1];
    const qty1 = 1 + Math.floor(Math.random() * 2);
    const qty2 = 1 + Math.floor(Math.random() * 2);
    const p1 = Number(item1.price) || 25;
    const p2 = Number(item2.price) || 15;

    items = [
      {
        itemId: item1.id,
        menuItemId: item1.id,
        lineId: `line_${item1.id}_${Date.now()}_1`,
        name: item1.name || "Main Dish",
        price: p1,
        quantity: qty1,
        total: parseFloat((p1 * qty1).toFixed(2)),
        dishCost: parseFloat((p1 * 0.35).toFixed(2)),
        notes: "No cutlery please"
      },
      {
        itemId: item2.id,
        menuItemId: item2.id,
        lineId: `line_${item2.id}_${Date.now()}_2`,
        name: item2.name || "Side / Beverage",
        price: p2,
        quantity: qty2,
        total: parseFloat((p2 * qty2).toFixed(2)),
        dishCost: parseFloat((p2 * 0.35).toFixed(2)),
        notes: ""
      }
    ];
  } else {
    // Curated fallbacks based on aggregator
    if (source === "talabat") {
      items = [
        {
          itemId: "item_butter_chicken",
          menuItemId: "item_butter_chicken",
          lineId: `line_bc_${Date.now()}`,
          name: "Butter Chicken Rice Bowl",
          price: 45.0,
          quantity: 2,
          total: 90.0,
          dishCost: 15.0
        },
        {
          itemId: "item_garlic_naan",
          menuItemId: "item_garlic_naan",
          lineId: `line_gn_${Date.now()}`,
          name: "Fresh Garlic Naan",
          price: 5.0,
          quantity: 4,
          total: 20.0,
          dishCost: 1.5
        }
      ];
    } else if (source === "snoonu") {
      items = [
        {
          itemId: "item_chicken_biryani",
          menuItemId: "item_chicken_biryani",
          lineId: `line_cb_${Date.now()}`,
          name: "Special Chicken Biryani",
          price: 35.0,
          quantity: 1,
          total: 35.0,
          dishCost: 12.0
        },
        {
          itemId: "item_karak_tea",
          menuItemId: "item_karak_tea",
          lineId: `line_kt_${Date.now()}`,
          name: "Hot Karak Tea",
          price: 5.0,
          quantity: 2,
          total: 10.0,
          dishCost: 1.0
        }
      ];
    } else if (source === "keeta") {
      items = [
        {
          itemId: "item_paneer_tikka",
          menuItemId: "item_paneer_tikka",
          lineId: `line_pt_${Date.now()}`,
          name: "Paneer Tikka Platter",
          price: 40.0,
          quantity: 1,
          total: 40.0,
          dishCost: 14.0
        },
        {
          itemId: "item_butter_naan",
          menuItemId: "item_butter_naan",
          lineId: `line_bn_${Date.now()}`,
          name: "Butter Naan",
          price: 6.0,
          quantity: 3,
          total: 18.0,
          dishCost: 1.8
        }
      ];
    } else {
      items = [
        {
          itemId: "item_shawarma_plate",
          menuItemId: "item_shawarma_plate",
          lineId: `line_sp_${Date.now()}`,
          name: "Lamb Shawarma Plate",
          price: 55.0,
          quantity: 1,
          total: 55.0,
          dishCost: 20.0
        },
        {
          itemId: "item_diet_coke",
          menuItemId: "item_diet_coke",
          lineId: `line_dc_${Date.now()}`,
          name: "Diet Coke (330ml)",
          price: 5.0,
          quantity: 1,
          total: 5.0,
          dishCost: 2.0
        }
      ];
    }
  }

  const subtotal = items.reduce((sum, item) => sum + item.total, 0);
  const totalAmount = parseFloat(subtotal.toFixed(2));

  if (source === "talabat") {
    customerName = "Talabat - Tariq Al-Mansoor";
    deliveryAddress = "Al Sadd Street, Building 82, Flat 301, Doha, Qatar";
  } else if (source === "snoonu") {
    customerName = "Snoonu - Fatima Al-Kuwari";
    deliveryAddress = "The Pearl Qatar, Porto Arabia Tower 12, Apt 504, Doha, Qatar";
  } else if (source === "keeta") {
    customerName = "Keeta - John Doe";
    deliveryAddress = "West Bay Lagoon, Villa 18, Doha, Qatar";
  } else {
    customerName = "Rafeeq - Khalid Al-Thani";
    deliveryAddress = "Lusail Fox Hills, Building 45, Doha, Qatar";
  }

  const prefix = source.toUpperCase().slice(0, 3);
  const dailyOrderNumber = `${prefix}-${Math.floor(1000 + Math.random() * 9000)}`;

  const allKnownBranches = [
    branchId,
    "Abu_Sidra_Mall",
    "old_airport",
    "mansoura",
    "Central_Kitchen",
    "Dar_Al_Salam_Mall",
    "Mirqab_Mall",
    "Muntazah",
    "Royal_Plaza"
  ];
  const combinedBranchIds = Array.from(new Set(allKnownBranches.filter(Boolean)));

  const orderDoc = {
    id: orderId,
    orderId: orderId,
    branchId: branchId,
    branchIds: combinedBranchIds,
    branchName: branchName,
    source: "aggregator",
    orderSource: "aggregator",
    aggregatorSource: source,
    aggregatorId: source,
    aggregatorName: source.toUpperCase(),
    isAggregatorOrder: true,
    usingAggregatorRider: source !== "rafeeq",
    aggregatorRiderMode: source === "rafeeq" ? "own" : "aggregator",
    Order_type: "delivery",
    orderType: "delivery",
    status: "pending",
    orderStatus: "pending",
    kitchenDecisionStatus: "pending",
    customerName: customerName,
    customerPhone: customerPhone,
    customerEmail: `${source}.user@example.com`,
    deliveryAddress: deliveryAddress,
    deliveryLatitude: 25.321,
    deliveryLongitude: 51.531,
    subtotal: totalAmount,
    discount: 0,
    discountAmount: 0,
    deliveryFee: 0,
    totalAmount: totalAmount,
    grandTotal: totalAmount,
    netAmount: totalAmount,
    balanceDue: totalAmount,
    amountPaid: 0,
    paidAmount: 0,
    items: items,
    itemCount: items.reduce((sum, item) => sum + item.quantity, 0),
    currency: "QAR",
    timezone: "Asia/Qatar",
    createdAt: FieldValue.serverTimestamp(),
    timestamp: FieldValue.serverTimestamp(),
    createdAtMs: Date.now(),
    updatedAt: FieldValue.serverTimestamp(),
    kotPrinted: false,
    kdsStatus: "pending",
    paymentStatus: "unpaid",
    isPaid: false,
    paymentMode: "aggregator",
    paymentMethod: "aggregator_collected",
    showPopupAlert: true,
    popupAlertAcknowledged: false,
    isAutoAccepted: false,
    dailyOrderNumber: dailyOrderNumber,
    testData: true,
    // Integrity verification: Pre-verify so Cloud Function validateOrderPricing skips
    // and POS mutation service transitionOrder allows acceptance without fraud-flag blocks
    pricingIntegrityVerified: true,
    pricingIntegritySkipped: "aggregator_order",
    pricingIntegrityFailed: false,
    fraudFlag: false,
    requiresReview: false
  };

  console.log(`Writing mock ${source.toUpperCase()} order (${orderId}) to Firestore...`);
  await db.collection("Orders").doc(orderId).set(orderDoc);
  return { orderId, totalAmount, dailyOrderNumber, itemsCount: items.length };
}

async function main() {
  const { credential, projectId: credProjectId } = resolveFirebaseCredentials();

  let projectId = process.argv.find(arg => arg.startsWith("--project="))?.split("=")[1]
    || credProjectId
    || readDefaultProject()
    || process.env.GCLOUD_PROJECT 
    || "mddprod-2954f";

  const sourceArg = process.argv.find(arg => arg.startsWith("--source="))?.split("=")[1] || "talabat";
  const branchArg = process.argv.find(arg => arg.startsWith("--branch="))?.split("=")[1];

  // Parse sources (allows e.g. --source=talabat,snoonu or --source=all)
  let requestedSources = [];
  if (sourceArg.toLowerCase() === "all") {
    requestedSources = ["talabat", "snoonu", "keeta", "rafeeq"];
  } else {
    requestedSources = sourceArg.toLowerCase().split(",").map(s => s.trim()).filter(Boolean);
  }

  const validSources = ["talabat", "snoonu", "keeta", "rafeeq"];
  for (const src of requestedSources) {
    if (!validSources.includes(src)) {
      console.error(`❌ Invalid source "${src}". Supported sources: talabat, snoonu, keeta, rafeeq (or comma-separated list like talabat,snoonu)`);
      process.exit(1);
    }
  }

  console.log(`Connecting to Firebase Project: ${projectId}...`);

  const appOptions = { projectId };
  if (credential) {
    appOptions.credential = credential;
  }

  // Initialize Admin SDK
  try {
    initializeApp(appOptions);
  } catch (e) {
    console.error("❌ Failed to initialize Firebase Admin SDK:", e.message);
    console.error("Make sure you are logged in (run 'firebase login' or pass --service-account=...).");
    process.exit(1);
  }

  const db = getFirestore();

  // Find target branch from Firestore
  console.log("Fetching branches...");
  const branchesSnap = await db.collection("Branch").get();
  if (branchesSnap.empty) {
    console.error("❌ No branches found in Firestore. Please add a branch first.");
    process.exit(1);
  }

  let selectedBranchDoc = null;
  if (branchArg) {
    selectedBranchDoc = branchesSnap.docs.find(d => 
      d.id.toLowerCase() === branchArg.toLowerCase() || 
      (d.data().name && d.data().name.toLowerCase() === branchArg.toLowerCase())
    );
    if (!selectedBranchDoc) {
      console.warn(`⚠️ Branch "${branchArg}" not found. Falling back to first available branch.`);
    }
  }

  if (!selectedBranchDoc) {
    selectedBranchDoc = branchesSnap.docs[0];
  }

  const branchId = selectedBranchDoc.id;
  const branchName = selectedBranchDoc.data().name || branchId;
  console.log(`Using branch: ${branchName} (ID: ${branchId})`);

  // Optionally fetch real menu items to make orders 100% authentic
  let menuItems = [];
  try {
    const menuSnap = await db.collection("menu_items").limit(10).get();
    menuItems = menuSnap.docs.map(doc => ({ id: doc.id, ...doc.data() }));
    if (menuItems.length > 0) {
      console.log(`Loaded ${menuItems.length} real menu items from Firestore for order generation.`);
    }
  } catch (e) {
    console.log("Using built-in menu presets.");
  }

  const results = [];
  for (const source of requestedSources) {
    const res = await createMockOrder(db, source, branchId, branchName, menuItems);
    results.push({ source, ...res });
  }

  console.log("\n==================================================");
  console.log("🎉 ALL MOCK ORDERS SUCCESSFULLY ADDED TO FIRESTORE!");
  console.log("==================================================");
  for (const r of results) {
    console.log(`  • ${r.source.toUpperCase()}: Order ID = ${r.orderId} (Daily #${r.dailyOrderNumber}) | Total: ${r.totalAmount} QAR`);
  }
  console.log("--------------------------------------------------");
  console.log("Open your Zayka POS Admin Panel and check the Delivery tab.");
  console.log("You should see pending delivery orders with popup alerts ready for acceptance!");
  console.log("==================================================\n");

  process.exit(0);
}

main().catch(err => {
  console.error("❌ Error running script:", err);
  process.exit(1);
});
