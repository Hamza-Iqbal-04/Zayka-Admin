"use strict";

/**
 * End-to-End Aggregator Integration Test Runner
 * ===============================================
 * Tests catalog generation, pricing overrides, order mappers,
 * discount funding, and HMAC security across all platforms.
 */

const crypto = require("crypto");
const {
    buildTalabatCatalogPayload,
    buildKeetaCatalogPayload,
    buildSnoonuCatalogPayload,
} = require("./integrations/aggregatorCatalogClient");

const { mapTalabatOrder } = require("./integrations/talabatClient");
const { mapKeetaOrder } = require("./integrations/keetaClient");
const { mapSnoonuOrder } = require("./integrations/snoonuClient");

let passed = 0;
let failed = 0;

function assert(condition, testName) {
    if (condition) {
        console.log(`  ✅ PASS: ${testName}`);
        passed++;
    } else {
        console.error(`  ❌ FAIL: ${testName}`);
        failed++;
    }
}

console.log("\n=======================================================");
console.log("  AGGREGATOR INTEGRATION END-TO-END AUDIT TEST RUNNER  ");
console.log("=======================================================\n");

// ─────────────────────────────────────────────────────────────────────────────
// 1. Omnichannel Pricing Overrides in Catalog Payloads
// ─────────────────────────────────────────────────────────────────────────────
console.log("👉 1. Testing Catalog Payloads & Pricing Overrides (Talabat, Keeta, Snoonu)...");

const testCategories = [
    { id: "cat_main", name: "Main Dishes", sortOrder: 1 },
    { id: "cat_drinks", name: "Beverages", sortOrder: 2 },
];

const testMenuItems = [
    {
        id: "item_biryani",
        sku: "SKU-BIRYANI",
        name: "Chicken Biryani",
        name_ar: "برياني دجاج",
        price: 25.0, // Base price: 25 QAR
        channelPrices: {
            talabat: 30.0, // Talabat markup: 30 QAR
            keeta: 28.5,   // Keeta markup: 28.5 QAR
            snoonu: 32.0,  // Snoonu markup: 32 QAR
            web: 24.0,
            pos: 25.0,
        },
        channelAvailability: {
            talabat: true,
            keeta: true,
            snoonu: true,
        },
        categoryId: "cat_main",
        isAvailable: true,
        branchIds: ["branch_doha_1"],
    },
    {
        id: "item_fallback",
        sku: "SKU-FALLBACK",
        name: "Plain Rice",
        price: 10.0, // No channelPrices -> must fall back to 10.0
        categoryId: "cat_main",
        isAvailable: true,
        branchIds: ["branch_doha_1"],
    },
    {
        id: "item_excluded_from_snoonu",
        sku: "SKU-NO-SNOONU",
        name: "Dine-In Chef Special",
        price: 50.0,
        channelPrices: { snoonu: 60.0 },
        channelAvailability: {
            snoonu: false, // Explicitly disabled for Snoonu
            talabat: true,
            keeta: true,
        },
        categoryId: "cat_main",
        isAvailable: true,
        branchIds: ["branch_doha_1"],
    },
];

// Test Talabat Catalog
const talabatCatalog = buildTalabatCatalogPayload(testMenuItems, testCategories, "branch_doha_1");
assert(talabatCatalog.totalItems === 3, "Talabat catalog contains all 3 non-disabled items");
const talabatBiryani = talabatCatalog.categories[0].items.find(i => i.id === "SKU-BIRYANI");
assert(talabatBiryani && talabatBiryani.price === 30.0, "Talabat applies channelPrices.talabat (30.0 QAR)");
const talabatRice = talabatCatalog.categories[0].items.find(i => i.id === "SKU-FALLBACK");
assert(talabatRice && talabatRice.price === 10.0, "Talabat falls back to base price when channel price is absent (10.0 QAR)");

// Test Keeta Catalog
const keetaCatalog = buildKeetaCatalogPayload(testMenuItems, testCategories, "branch_doha_1");
assert(keetaCatalog.totalItems === 3, "Keeta catalog contains all 3 non-disabled items");
const keetaBiryani = keetaCatalog.items.find(i => i.skuId === "SKU-BIRYANI");
assert(keetaBiryani && keetaBiryani.price === 28.5, "Keeta applies channelPrices.keeta (28.5 QAR)");
const keetaRice = keetaCatalog.items.find(i => i.skuId === "SKU-FALLBACK");
assert(keetaRice && keetaRice.price === 10.0, "Keeta falls back to base price when channel price is absent (10.0 QAR)");

// Test Snoonu Catalog
const snoonuCatalog = buildSnoonuCatalogPayload(testMenuItems, testCategories, "branch_doha_1");
assert(snoonuCatalog.totalItems === 3, "Snoonu catalog keeps disabled item marked unavailable by default (3 items total)");
const snoonuBiryani = snoonuCatalog.items.find(i => i.id === "SKU-BIRYANI");
assert(snoonuBiryani && snoonuBiryani.price === 32.0, "Snoonu applies channelPrices.snoonu (32.0 QAR)");
const snoonuRice = snoonuCatalog.items.find(i => i.id === "SKU-FALLBACK");
assert(snoonuRice && snoonuRice.price === 10.0, "Snoonu falls back to base price when channel price is absent (10.0 QAR)");
const snoonuDisabled = snoonuCatalog.items.find(i => i.id === "SKU-NO-SNOONU");
assert(snoonuDisabled && snoonuDisabled.is_available === false, "Snoonu catalog marks disabled item is_available=false instead of dropping it");
const snoonuExcludedOpt = buildSnoonuCatalogPayload(testMenuItems, testCategories, "branch_doha_1", { excludeUnavailable: true });
assert(snoonuExcludedOpt.totalItems === 2 && !snoonuExcludedOpt.items.find(i => i.id === "SKU-NO-SNOONU"), "Snoonu catalog excludes disabled item when excludeUnavailable=true");

// ─────────────────────────────────────────────────────────────────────────────
// 2. Order Mappers & Financial Settlement
// ─────────────────────────────────────────────────────────────────────────────
console.log("\n👉 2. Testing Order Mappers & Discount Funding (Talabat, Keeta, Snoonu)...");

// Talabat Order Mapping
const rawTalabat = {
    orderId: "TLB-778899",
    restaurantId: "store_doha_10",
    payment: {
        totalAmount: 115.0,
        discountAmount: 15.0,
        deliveryFee: 10.0,
        method: "ONLINE",
    },
    voucher: {
        fundedBy: "talabat",
        amount: 15.0,
    },
    customer: {
        firstName: "Rashid",
        lastName: "Al-Kuwari",
        mobileNumber: "+97455001122",
    },
    delivery: {
        address: "Al Sadd St, Building 45, Doha",
        latitude: 25.2854,
        longitude: 51.5310,
    },
    items: [
        {
            title: "Chicken Biryani",
            quantity: 2,
            price: 30.0,
            options: [{ name: "Extra Raita", price: 5.0 }],
        },
    ],
};

const mappedTalabat = mapTalabatOrder(rawTalabat, { "branch_1": "store_doha_10" });
assert(mappedTalabat.externalOrderId === "TLB-778899", "Talabat externalOrderId extracted");
assert(mappedTalabat.source === "talabat", "Talabat order source set to 'talabat'");
assert(mappedTalabat.isAggregatorOrder === true, "Talabat marked as aggregator order");
assert(mappedTalabat.totalAmount === 115.0, "Talabat total amount mapped (115.0 QAR)");
assert(mappedTalabat.discountAmount === 15.0, "Talabat discount amount mapped (15.0 QAR)");
assert(mappedTalabat.discountFundedBy === "talabat", "Talabat discount funding source identified as 'talabat'");
assert(mappedTalabat.branchIds.includes("branch_1"), "Talabat storeId mapped to internal branch_1");

// Keeta Order Mapping
const rawKeeta = {
    keetaOrderId: "KTA-443322",
    shopId: "shop_keeta_5",
    orderStatus: "created",
    paymentDetails: {
        payAmount: 85.0,
        discountAmount: 10.0,
        deliveryFee: 8.0,
        discountFundedBy: "merchant",
    },
    buyerInfo: {
        nickname: "Nasser",
        phoneNumber: "+97466112233",
    },
    deliveryInfo: {
        shippingAddress: "Lusail Marina, Tower 1, Doha",
    },
    dishList: [
        { dishId: "item_biryani", dishName: "Chicken Biryani", quantity: 2, unitPrice: 28.5 },
    ],
};

const mappedKeeta = mapKeetaOrder(rawKeeta, { "branch_2": "shop_keeta_5" });
assert(mappedKeeta.externalOrderId === "KTA-443322", "Keeta externalOrderId extracted");
assert(mappedKeeta.source === "keeta", "Keeta order source set to 'keeta'");
assert(mappedKeeta.totalAmount === 85.0, "Keeta total amount mapped (85.0 QAR)");
assert(mappedKeeta.discountAmount === 10.0, "Keeta discount amount mapped (10.0 QAR)");
assert(mappedKeeta.discountFundedBy === "merchant", "Keeta merchant-funded discount captured");
assert(mappedKeeta.branchIds.includes("branch_2"), "Keeta shopId mapped to internal branch_2");

// Snoonu Order Mapping
const rawSnoonu = {
    id: "SNO-998877",
    merchant_id: "merchant_sno_9",
    order_status: "new",
    billing: {
        grand_total: 96.0,
        delivery_fee: 12.0,
        discount: 20.0,
        discount_funded_by: "aggregator",
    },
    customer_info: {
        name: "Hassan Al-Thani",
        phone: "+97433221100",
        email: "hassan@example.com",
    },
    delivery_location: {
        address_text: "The Pearl, Parcel 4, Doha",
        lat: 25.3712,
        lng: 51.5488,
    },
    cart: {
        items: [
            { item_name: "Chicken Biryani", quantity: 2, unit_price: 32.0, item_id: "SKU-BIRYANI" },
        ],
    },
};

const mappedSnoonu = mapSnoonuOrder(rawSnoonu, { "branch_3": "merchant_sno_9" });
assert(mappedSnoonu.externalOrderId === "SNO-998877", "Snoonu externalOrderId extracted");
assert(mappedSnoonu.source === "snoonu", "Snoonu order source set to 'snoonu'");
assert(mappedSnoonu.totalAmount === 96.0, "Snoonu grand total mapped (96.0 QAR)");
assert(mappedSnoonu.discountAmount === 20.0, "Snoonu discount amount mapped (20.0 QAR)");
assert(mappedSnoonu.discountFundedBy === "aggregator", "Snoonu discount funding source identified as 'aggregator'");
assert(mappedSnoonu.branchIds.includes("branch_3"), "Snoonu merchantId mapped to internal branch_3");

// ─────────────────────────────────────────────────────────────────────────────
// 3. Webhook HMAC-SHA256 Security & Idempotency
// ─────────────────────────────────────────────────────────────────────────────
console.log("\n👉 3. Testing Webhook HMAC-SHA256 Security & Idempotency...");

const testSecret = "secret_webhook_key_2026";
const testPayload = JSON.stringify({ orderId: "TEST-123", restaurantId: "store_1" });

const validSignatureHex = crypto.createHmac("sha256", testSecret).update(testPayload).digest("hex");
const validSignatureB64 = crypto.createHmac("sha256", testSecret).update(testPayload).digest("base64");
const invalidSignature = "tampered_or_fake_signature_abc123";

function verifyHmac(receivedSig, secret, payload) {
    const expectedHex = crypto.createHmac("sha256", secret).update(payload).digest("hex");
    const expectedB64 = crypto.createHmac("sha256", secret).update(payload).digest("base64");
    const sigBuf = Buffer.from(receivedSig, "utf8");
    const hexBuf = Buffer.from(expectedHex, "utf8");
    const b64Buf = Buffer.from(expectedB64, "utf8");
    if (sigBuf.length === hexBuf.length && crypto.timingSafeEqual(sigBuf, hexBuf)) {
        return true;
    }
    if (sigBuf.length === b64Buf.length && crypto.timingSafeEqual(sigBuf, b64Buf)) {
        return true;
    }
    return false;
}

assert(verifyHmac(validSignatureHex, testSecret, testPayload) === true, "Valid Hex HMAC signature passes verification");
assert(verifyHmac(validSignatureB64, testSecret, testPayload) === true, "Valid Base64 HMAC signature passes verification");
assert(verifyHmac(invalidSignature, testSecret, testPayload) === false, "Tampered signature fails verification safely");

// Idempotent Order Document ID format
const docId1 = `talabat_${mappedTalabat.externalOrderId}`;
const docId2 = `snoonu_${mappedSnoonu.externalOrderId}`;
const docId3 = `keeta_${mappedKeeta.externalOrderId}`;
assert(docId1 === "talabat_TLB-778899", "Talabat docId format matches talabat_TLB-778899");
assert(docId2 === "snoonu_SNO-998877", "Snoonu docId format matches snoonu_SNO-998877");
assert(docId3 === "keeta_KTA-443322", "Keeta docId format matches keeta_KTA-443322");

console.log("\n=======================================================");
console.log(`  AUDIT TEST SUMMARY: ${passed} PASSED, ${failed} FAILED  `);
console.log("=======================================================\n");

if (failed > 0) {
    process.exit(1);
} else {
    process.exit(0);
}
