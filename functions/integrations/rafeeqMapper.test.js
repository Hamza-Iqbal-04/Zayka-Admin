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

test("normalizePhone cleans 00974 prefix and erroneous leading 0 on Qatar numbers", () => {
    const { normalizePhone } = require("./rafeeqMapper");
    assert.equal(normalizePhone("0097455001003"), "55001003");
    assert.equal(normalizePhone("+974 055001003"), "55001003");
    assert.equal(normalizePhone("97455001003"), "55001003");
    assert.equal(normalizePhone("055001003"), "55001003");
});

test("buildRafeeqOrderPayload handles object deliveryAddress, dropoffLocation, rejects zero coords, total fallback, paymentStatus & branchId", () => {
    const payload = buildRafeeqOrderPayload("order_3", {
        branchId: "branch_b",
        customerName: "Sara",
        customerPhone: "0097455112233",
        deliveryAddress: {
            formattedAddress: "Villa 14, Lusail",
            latitude: 0,
            longitude: 0,
        },
        dropoffLocation: {
            lat: 25.419,
            lng: 51.491,
        },
        total: 85,
        paymentStatus: "unpaid",
        paymentMethod: "card",
        items: [{ name: "Shawarma", quantity: 2, price: 25 }],
    }, {
        defaultLocationId: "24115",
        branchLocationIds: { branch_b: "99001" },
    });

    assert.equal(payload.location_id, "99001");
    assert.equal(payload.customer.mobile_number, "55112233");
    assert.equal(payload.address.name, "Villa 14, Lusail");
    assert.equal(payload.address.latitude, "25.419");
    assert.equal(payload.address.longitude, "51.491");
    assert.equal(payload.order.payment_mode, "COD");
    assert.equal(payload.order.total, 85);
});
