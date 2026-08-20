// repair_historical_cogs.js
const admin = require('firebase-admin');

// Initialize Firebase Admin (uses default credentials/emulator locally, or service account if provided)
if (!admin.apps.length) {
  admin.initializeApp();
}

const db = admin.firestore();

async function repairHistoricalCogs() {
  console.log("Starting Historical COGS Repair...");

  // 1. Fetch all menu items to build a cost lookup map
  console.log("Fetching menu items...");
  const menuItemsSnap = await db.collection('menu_items').get();
  const dishCostCache = {};
  
  menuItemsSnap.forEach(doc => {
    const data = doc.data();
    if (data.dishCost !== undefined && data.dishCost !== null) {
      dishCostCache[doc.id] = data.dishCost;
    } else if (data.recipeCost !== undefined && data.recipeCost !== null) {
      dishCostCache[doc.id] = data.recipeCost;
    } else if (data.costOfDish !== undefined && data.costOfDish !== null) {
      dishCostCache[doc.id] = data.costOfDish;
    } else {
      dishCostCache[doc.id] = 0.0;
    }
  });
  console.log(`Cached costs for ${Object.keys(dishCostCache).length} menu items.`);

  // 2. Fetch all orders
  console.log("Fetching orders...");
  const ordersSnap = await db.collection('orders').get();
  let totalFixed = 0;
  let batch = db.batch();
  let batchCount = 0;
  let batchCommits = 0;

  for (const doc of ordersSnap.docs) {
    const data = doc.data();
    if (!data.items || !Array.isArray(data.items)) continue;

    let needsUpdate = false;
    const newItems = data.items.map(item => {
      // If dishCost is missing, inject it from cache
      if (item.dishCost === undefined || item.dishCost === null) {
        needsUpdate = true;
        const productId = item.productId || item.menuItemId || item.itemId;
        const cost = productId && dishCostCache[productId] !== undefined ? dishCostCache[productId] : 0.0;
        return { ...item, dishCost: cost };
      }
      return item;
    });

    if (needsUpdate) {
      batch.update(doc.ref, { items: newItems });
      batchCount++;
      totalFixed++;

      if (batchCount >= 450) {
        await batch.commit();
        batchCommits++;
        console.log(`Committed batch ${batchCommits}...`);
        batch = db.batch();
        batchCount = 0;
      }
    }
  }

  if (batchCount > 0) {
    await batch.commit();
    batchCommits++;
    console.log(`Committed final batch ${batchCommits}...`);
  }

  console.log(`Done! Fixed ${totalFixed} historical orders.`);
}

repairHistoricalCogs()
  .then(() => process.exit(0))
  .catch(e => {
    console.error("Error repairing orders:", e);
    process.exit(1);
  });
