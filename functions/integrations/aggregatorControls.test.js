"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");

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

test("buildSnoonuCatalogPayload applies snoonu channel price override and excludes disabled items", () => {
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
            channelAvailability: { snoonu: false }, // Excluded from Snoonu
            categoryId: "cat_grill",
            isAvailable: true,
        },
    ];

    const result = buildSnoonuCatalogPayload(menuItems, categories, "branch_1");
    assert.equal(result.totalItems, 1);
    assert.equal(result.items.length, 1);
    assert.equal(result.items[0].id, "SKU-KEBAB");
    assert.equal(result.items[0].price, 34.5);
    assert.equal(result.items[0].is_available, true);
});

test("buildTalabatCatalogPayload applies talabat channel price override and excludes disabled items", () => {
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
            channelAvailability: { talabat: false }, // Should be excluded from Talabat catalog
            categoryId: "cat_main",
            isAvailable: true,
        },
    ];

    const result = buildTalabatCatalogPayload(menuItems, categories, "branch_1");
    assert.equal(result.totalItems, 1);
    assert.equal(result.categories.length, 1);
    assert.equal(result.categories[0].items.length, 1);
    assert.equal(result.categories[0].items[0].id, "SKU-BIRYANI");
    assert.equal(result.categories[0].items[0].price, 28.5);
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

test("Snoonu and Rafeeq status and item 86 stubs return manualActionRequired and audit message", async () => {
    const snoonuStatus = await updateSnoonuStoreStatus({ merchantId: "m_1", status: "busy" });
    assert.equal(snoonuStatus.success, true);
    assert.equal(snoonuStatus.manualActionRequired, true);

    const snoonuItem = await syncSnoonuItemAvailability({ itemId: "item_9", isAvailable: false });
    assert.equal(snoonuItem.success, true);
    assert.equal(snoonuItem.manualActionRequired, true);

    const rafeeqStatus = await updateRafeeqStoreStatus({ branchId: "b_1", status: "open" });
    assert.equal(rafeeqStatus.success, true);
    assert.equal(rafeeqStatus.manualActionRequired, false);

    const rafeeqItem = await syncRafeeqItemAvailability({ itemId: "item_9", isAvailable: false });
    assert.equal(rafeeqItem.success, true);
    assert.equal(rafeeqItem.manualActionRequired, false);
});
