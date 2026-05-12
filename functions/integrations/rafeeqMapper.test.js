"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");

const {
    RafeeqPayloadValidationError,
    buildRafeeqOrderPayload,
    normalizePhone,
} = require("./rafeeqMapper");

test("normalizePhone converts Qatar phone numbers to Rafeeq mobile_number format", () => {
    assert.equal(normalizePhone("+974 5500 1003"), "55001003");
    assert.equal(normalizePhone("97455001003"), "55001003");
    assert.equal(normalizePhone("55001003"), "55001003");
});

test("buildRafeeqOrderPayload maps an app order into Rafeeq place-order shape", () => {
    const payload = buildRafeeqOrderPayload("order_1", {
        branchIds: ["mansoura"],
        customerName: "Mohammed Ali",
        customerPhone: "+97455001003",
        deliveryAddressDetails: {
            building: "43",
            floor: "2",
            apartment: "107",
            zone: "69",
            street: "202",
            latitude: "25.354826",
            longitude: "51.183884",
        },
        subtotal: 45,
        deliveryFee: 8,
        totalAmount: 53,
        paymentMethod: "cash",
        dailyOrderNumber: "MNS-260511-001",
        items: [
            { name: "Chicken Biryani", quantity: 2, price: 18, total: 36 },
            { name: "Mint Lemonade", quantity: 1, price: 9, total: 9 },
        ],
    }, {
        defaultLocationId: "24086",
        branchLocationIds: { mansoura: "24086" },
        vehicleChoice: 1,
    });

    assert.equal(payload.location_id, "24086");
    assert.equal(payload.customer.mobile_number, "55001003");
    assert.equal(payload.order.payment_mode, "COD");
    assert.equal(payload.order.merchant_order_id, "MNS-260511-001");
    assert.equal(payload.items.length, 2);
});

test("buildRafeeqOrderPayload fails before dispatch when mandatory fields are missing", () => {
    assert.throws(
        () => buildRafeeqOrderPayload("order_2", { totalAmount: 20, items: [] }, { defaultLocationId: "24086" }),
        RafeeqPayloadValidationError
    );
});
