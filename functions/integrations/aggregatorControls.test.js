"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const admin = require("firebase-admin");

if (!admin.apps.length) {
    admin.initializeApp({ projectId: "test-project" });
}

const {
    buildTalabatCatalogPayload,
    buildKeetaCatalogPayload,
    buildSnoonuCatalogPayload,
} = require("./aggregatorCatalogClient");

const { mapTalabatOrder } = require("./talabatClient");
const { mapKeetaOrder } = require("./keetaClient");
const { mapSnoonuOrder } = require("./snoonuClient");
const { updateSnoonuStoreStatus, updateRafeeqStoreStatus } = require("./aggregatorStoreStatusClient");
const { syncSnoonuItemAvailability, syncRafeeqItemAvailability } = require("./aggregatorItemAvailabilityClient");

test("buildSnoonuCatalogPayload applies snoonu channel price override and marks disabled items unavailable by default", () => {
    const categories = [{ id: "cat_grill", name: "Grills" }];
    const menuItems = [
        {
            id: "item_kebab",
            sku: "SKU-KEBAB",
            name: "Lamb Kebab",
            name_ar: "كباب لحم",
            price: 30.0,
            channelPrices: { snoonu: 34.5 },
            channelAvailability: { snoonu: true },
            categoryId: "cat_grill",
            isAvailable: true,
        },
        {
            id: "item_secret",
            sku: "SKU-SECRET",
            name: "In-store Special",
            price: 20.0,
            channelAvailability: { snoonu: false },
            categoryId: "cat_grill",
            isAvailable: true,
        },
    ];

    const kept = buildSnoonuCatalogPayload(menuItems, categories, "branch_1");
    assert.equal(kept.totalItems, 2);
    assert.equal(kept.items[0].id, "SKU-KEBAB");
    assert.equal(kept.items[0].price, 34.5);
    assert.equal(kept.items[0].is_available, true);
    assert.equal(kept.items[1].id, "SKU-SECRET");
    assert.equal(kept.items[1].is_available, false);

    const excluded = buildSnoonuCatalogPayload(menuItems, categories, "branch_1", { excludeUnavailable: true });
    assert.equal(excluded.totalItems, 1);
});

test("buildTalabatCatalogPayload applies talabat channel price override and marks disabled items unavailable instead of dropping them", () => {
    const categories = [
        { id: "cat_main", name: "Main Courses", sortOrder: 1 },
    ];

    const menuItems = [
        {
            id: "item_1",
            sku: "SKU-BIRYANI",
            name: "Chicken Biryani",
            price: 25.0,
            channelPrices: { talabat: 28.5 },
            channelAvailability: { talabat: true },
            categoryId: "cat_main",
            isAvailable: true,
        },
        {
            id: "item_2",
            sku: "SKU-DISH-OFF",
            name: "Secret Dish",
            price: 15.0,
            channelAvailability: { talabat: false },
            categoryId: "cat_main",
            isAvailable: true,
        },
    ];

    const result = buildTalabatCatalogPayload(menuItems, categories, "branch_1");
    assert.equal(result.totalItems, 2);
    assert.equal(result.categories.length, 1);
    assert.equal(result.categories[0].items.length, 2);
    assert.equal(result.categories[0].items[0].id, "SKU-BIRYANI");
    assert.equal(result.categories[0].items[0].price, 28.5);
    assert.equal(result.categories[0].items[0].isAvailable, true);
    assert.equal(result.categories[0].items[1].id, "SKU-DISH-OFF");
    assert.equal(result.categories[0].items[1].isAvailable, false);
});

test("buildKeetaCatalogPayload formats SPU/SKU items with keeta channel price override", () => {
    const categories = [{ id: "cat_drinks", name: "Beverages" }];
    const menuItems = [
        {
            id: "item_mojito",
            name: "Mint Mojito",
            price: 12.0,
            channelPrices: { keeta: 14.0 },
            channelAvailability: { keeta: true },
            categoryId: "cat_drinks",
            isAvailable: true,
        },
    ];

    const result = buildKeetaCatalogPayload(menuItems, categories, "branch_1");
    assert.equal(result.totalItems, 1);
    assert.equal(result.items[0].skuId, "item_mojito");
    assert.equal(result.items[0].price, 14.0);
    assert.equal(result.items[0].status, "available");

    const soldOutSync = buildKeetaCatalogPayload(
        [{ id: "item_off", name: "Sold Out Tea", price: 10.0, isAvailable: true, channelAvailability: { keeta: false } }],
        categories,
        "branch_1",
        { includeDisabledForSync: true }
    );
    assert.equal(soldOutSync.totalItems, 1);
    assert.equal(soldOutSync.items[0].status, "sold_out");
});

test("buildSnoonuCatalogPayload supports includeDisabledForSync to mark items unavailable", () => {
    const syncRes = buildSnoonuCatalogPayload(
        [{ id: "item_sn_off", name: "Off Dish", price: 18, isAvailable: true, channelAvailability: { snoonu: false } }],
        [],
        "branch_1",
        { includeDisabledForSync: true }
    );
    assert.equal(syncRes.totalItems, 1);
    assert.equal(syncRes.items[0].is_available, false);
});

test("mapTalabatOrder extracts discountAmount and discountFundedBy", () => {
    const rawTalabat = {
        orderId: "TALABAT-998",
        restaurantId: "store_123",
        payment: {
            totalAmount: 50.0,
            discountAmount: 10.0,
            method: "ONLINE",
        },
        voucher: {
            fundedBy: "talabat",
            amount: 10.0,
        },
        customer: {
            firstName: "Ali",
            lastName: "Hassan",
            mobileNumber: "+97455112233",
        },
        items: [
            { name: "Burger", quantity: 2, price: 25.0 },
        ],
    };

    const mapped = mapTalabatOrder(rawTalabat);
    assert.equal(mapped.externalOrderId, "TALABAT-998");
    assert.equal(mapped.totalAmount, 50.0);
    assert.equal(mapped.discountAmount, 10.0);
    assert.equal(mapped.discountFundedBy, "talabat");
});

test("mapKeetaOrder extracts discountAmount and discountFundedBy", () => {
    const rawKeeta = {
        keetaOrderId: "KEETA-456",
        shopId: "shop_88",
        orderStatus: "created",
        paymentDetails: {
            payAmount: 40.0,
            discountAmount: 8.0,
            discountFundedBy: "merchant",
            currency: "QAR",
        },
        dishList: [
            { dishId: "dish_1", dishName: "Pizza", quantity: 1, unitPrice: 40.0 },
        ],
    };

    const mapped = mapKeetaOrder(rawKeeta);
    assert.equal(mapped.externalOrderId, "KEETA-456");
    assert.equal(mapped.totalAmount, 40.0);
    assert.equal(mapped.discountAmount, 8.0);
    assert.equal(mapped.discountFundedBy, "merchant");
});

test("mapSnoonuOrder extracts discountAmount and discountFundedBy", () => {
    const rawSnoonu = {
        id: "SNOONU-101",
        merchant_id: "merchant_55",
        billing: {
            grand_total: 65.0,
            discount: 15.0,
            discount_funded_by: "aggregator",
        },
        customer_info: { name: "Fatima" },
        cart: { items: [{ item_name: "Pasta", quantity: 1, unit_price: 65.0 }] },
    };

    const mapped = mapSnoonuOrder(rawSnoonu);
    assert.equal(mapped.externalOrderId, "SNOONU-101");
    assert.equal(mapped.discountAmount, 15.0);
    assert.equal(mapped.discountFundedBy, "aggregator");
});

test("Snoonu and Rafeeq status and item 86 stubs return honest non-success flags with manualActionRequired", async () => {
    const snoonuStatus = await updateSnoonuStoreStatus({ merchantId: "m_1", status: "busy" });
    assert.equal(snoonuStatus.success, true);
    assert.equal(snoonuStatus.manualActionRequired, true);

    const snoonuItem = await syncSnoonuItemAvailability({ itemId: "item_9", isAvailable: false });
    assert.equal(snoonuItem.success, false);
    assert.equal(snoonuItem.configured, false);
    assert.equal(snoonuItem.manualActionRequired, true);

    const rafeeqStatus = await updateRafeeqStoreStatus({ branchId: "b_1", status: "open" });
    assert.equal(rafeeqStatus.success, true);
    assert.equal(rafeeqStatus.manualActionRequired, false);

    const rafeeqItem = await syncRafeeqItemAvailability({ itemId: "item_9", isAvailable: false });
    assert.equal(rafeeqItem.success, false);
    assert.equal(rafeeqItem.configured, false);
    assert.equal(rafeeqItem.manualActionRequired, false);
});

test("handleSyncMenuItemToAggregators is exported and callable", () => {
    const { handleSyncMenuItemToAggregators, validateChannelPrice, _enqueueSyncRetry } = require("../aggregatorControls");
    assert.equal(typeof handleSyncMenuItemToAggregators, "function");
    assert.equal(typeof validateChannelPrice, "function");
    assert.equal(typeof _enqueueSyncRetry, "function");
});

test("validateChannelPrice validates floor, ceiling, and decimal quantization correctly", () => {
    const { validateChannelPrice } = require("../aggregatorControls");

    // Valid price with standard 2 decimal quantization
    const p1 = validateChannelPrice(24.555, 20.0, 10.0, "QAR");
    assert.equal(p1, 24.56);

    // Valid price with 3 decimal quantization for KWD
    const p2 = validateChannelPrice(5.1234, 4.0, 2.0, "KWD");
    assert.equal(p2, 5.123);

    // Floor check: below food cost throws
    assert.throws(() => {
        validateChannelPrice(8.0, 15.0, 12.0, "QAR");
    }, /Margin Protection/);

    // Ceiling check: over 150% markup throws
    assert.throws(() => {
        validateChannelPrice(60.0, 20.0, 5.0, "QAR");
    }, /Aggregator Price Ceiling/);

    // Absolute ceiling: over 9999 throws
    assert.throws(() => {
        validateChannelPrice(10000.0, 8000.0, 500.0, "QAR");
    }, /limit of 9,999/);

    // Invalid non-positive price throws
    assert.throws(() => {
        validateChannelPrice(0, 10.0, 5.0, "QAR");
    }, /positive number/);
});

test("evaluateKitchenThrottlingDecision activates busy mode when active tickets >= threshold", () => {
    const { evaluateKitchenThrottlingDecision } = require("../aggregatorControls");

    // 40 orders hit the kitchen (>= 25): must activate busy mode with +15m buffer
    const d1 = evaluateKitchenThrottlingDecision({
        activeCount: 40,
        isCurrentlyThrottled: false,
        maxThreshold: 25,
        recoveryThreshold: 12,
        prepBufferMinutes: 15,
    });
    assert.equal(d1.shouldThrottle, true);
    assert.equal(d1.action, "activate_busy_mode");
    assert.equal(d1.prep_time_buffer, 15);

    // Active tickets drop to 8 (<= 12): must restore normal mode
    const d2 = evaluateKitchenThrottlingDecision({
        activeCount: 8,
        isCurrentlyThrottled: true,
        maxThreshold: 25,
        recoveryThreshold: 12,
        prepBufferMinutes: 15,
    });
    assert.equal(d2.shouldThrottle, false);
    assert.equal(d2.action, "restore_normal_mode");
    assert.equal(d2.prep_time_buffer, 0);

    // Active tickets at 18 (in-between): should preserve current state
    const d3 = evaluateKitchenThrottlingDecision({
        activeCount: 18,
        isCurrentlyThrottled: true,
        maxThreshold: 25,
        recoveryThreshold: 12,
        prepBufferMinutes: 15,
    });
    assert.equal(d3.shouldThrottle, true);
    assert.equal(d3.action, "no_change");

    const d4 = evaluateKitchenThrottlingDecision({
        activeCount: 18,
        isCurrentlyThrottled: false,
        maxThreshold: 25,
        recoveryThreshold: 12,
        prepBufferMinutes: 15,
    });
    assert.equal(d4.shouldThrottle, false);
    assert.equal(d4.action, "no_change");
});


