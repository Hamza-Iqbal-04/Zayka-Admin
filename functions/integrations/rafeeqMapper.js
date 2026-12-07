"use strict";

const { DateTime } = require("luxon");
const { resolveLocationId, resolveVehicleChoice } = require("./rafeeqClient");

const QATAR_ZONE = "Asia/Qatar";

class RafeeqPayloadValidationError extends Error {
    constructor(message, missingFields = []) {
        super(message);
        this.name = "RafeeqPayloadValidationError";
        this.code = "invalid_rafeeq_payload";
        this.missingFields = missingFields;
    }
}

function cleanString(value) {
    return value === undefined || value === null ? "" : String(value).trim();
}

function numberOrZero(value) {
    const parsed = typeof value === "number"
        ? value
        : parseFloat(cleanString(value).replace(/,/g, ""));
    return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
}

function roundMoney(value) {
    return Math.round((Number(value) || 0) * 100) / 100;
}

function orderBranchIds(orderData) {
    const ids = [];
    if (Array.isArray(orderData?.branchIds)) {
        orderData.branchIds.forEach((id) => {
            const clean = cleanString(id);
            if (clean) ids.push(clean);
        });
    }
    const single = cleanString(orderData?.branchId || orderData?.branch_id);
    if (single) ids.push(single);
    return [...new Set(ids)];
}

function normalizePhone(value) {
    let digits = cleanString(value).replace(/[^\d+]/g, "");
    if (!digits) return "";
    if (digits.startsWith("+974")) digits = digits.slice(4);
    else if (digits.startsWith("00974")) digits = digits.slice(5);
    else if (digits.startsWith("974") && digits.length >= 11) digits = digits.slice(3);
    else if (digits.startsWith("+")) digits = digits.slice(1);
    if (digits.length === 9 && digits.startsWith("0")) {
        digits = digits.slice(1);
    }
    return digits;
}

function extractCustomer(orderData) {
    const customer = orderData?.customer && typeof orderData.customer === "object"
        ? orderData.customer
        : {};
    return {
        name: cleanString(
            customer.name ||
            customer.customerName ||
            orderData.customerName ||
            orderData.CustomerName ||
            orderData.name ||
            "Customer"
        ),
        mobile_number: normalizePhone(
            customer.mobile_number ||
            customer.phone ||
            customer.mobile ||
            orderData.customerPhone ||
            orderData.CustomerPhone ||
            orderData.phone
        ),
    };
}

function parseValidCoord(val) {
    if (val === undefined || val === null || val === "") return "";
    const n = typeof val === "number" ? val : parseFloat(cleanString(val));
    if (!Number.isFinite(n) || n === 0) return "";
    if (n < -90 || n > 90) return "";
    return String(n);
}

function extractCoordinates(address, orderData) {
    const location = orderData?.location && typeof orderData.location === "object"
        ? orderData.location
        : {};
    const riderLocation = orderData?.deliveryLocation && typeof orderData.deliveryLocation === "object"
        ? orderData.deliveryLocation
        : {};
    const dropoffLocation = orderData?.dropoffLocation && typeof orderData.dropoffLocation === "object"
        ? orderData.dropoffLocation
        : {};
    const deliveryAddrObj = orderData?.deliveryAddress && typeof orderData.deliveryAddress === "object"
        ? orderData.deliveryAddress
        : {};
    const geoPoint = deliveryAddrObj.geolocation && typeof deliveryAddrObj.geolocation === "object"
        ? deliveryAddrObj.geolocation
        : {};

    const candidatesLat = [
        address.latitude, address.lat,
        deliveryAddrObj.latitude, deliveryAddrObj.lat,
        location.latitude, location.lat,
        riderLocation.latitude, riderLocation.lat,
        dropoffLocation.latitude, dropoffLocation.lat,
        geoPoint.latitude, geoPoint._latitude,
    ];
    const candidatesLng = [
        address.longitude, address.lng, address.lon,
        deliveryAddrObj.longitude, deliveryAddrObj.lng, deliveryAddrObj.lon,
        location.longitude, location.lng,
        riderLocation.longitude, riderLocation.lng,
        dropoffLocation.longitude, dropoffLocation.lng,
        geoPoint.longitude, geoPoint._longitude,
    ];

    let resolvedLat = "";
    for (const raw of candidatesLat) {
        if (raw === undefined || raw === null || raw === "") continue;
        const n = Number(raw);
        if (Number.isFinite(n) && n !== 0 && n >= -90 && n <= 90) {
            resolvedLat = String(n);
            break;
        }
    }

    let resolvedLng = "";
    for (const raw of candidatesLng) {
        if (raw === undefined || raw === null || raw === "") continue;
        const n = Number(raw);
        if (Number.isFinite(n) && n !== 0 && n >= -180 && n <= 180) {
            resolvedLng = String(n);
            break;
        }
    }

    return {
        latitude: resolvedLat,
        longitude: resolvedLng,
    };
}

function extractAddressText(rawDeliveryAddress) {
    if (!rawDeliveryAddress) return "";
    if (typeof rawDeliveryAddress === "string") return cleanString(rawDeliveryAddress);
    if (typeof rawDeliveryAddress === "object") {
        return cleanString(
            rawDeliveryAddress.formattedAddress ||
            rawDeliveryAddress.address ||
            rawDeliveryAddress.street ||
            rawDeliveryAddress.name ||
            rawDeliveryAddress.label ||
            ""
        );
    }
    return "";
}

function extractAddress(orderData) {
    const address = orderData?.address && typeof orderData.address === "object"
        ? orderData.address
        : orderData?.deliveryAddressDetails && typeof orderData.deliveryAddressDetails === "object"
            ? orderData.deliveryAddressDetails
            : (orderData?.deliveryAddress && typeof orderData.deliveryAddress === "object"
                ? orderData.deliveryAddress
                : {});
    const flatAddress = extractAddressText(orderData?.deliveryAddress) ||
        cleanString(orderData?.addressLine || orderData?.customerAddress);
    const coordinates = extractCoordinates(address, orderData);

    return {
        apartment: cleanString(address.apartment || address.apartmentNo || address.flat || address.unit),
        latitude: coordinates.latitude,
        longitude: coordinates.longitude,
        building: cleanString(address.building || address.buildingNo || address.buildingNumber),
        floor: cleanString(address.floor || address.floorNo),
        zone: cleanString(address.zone || address.zoneNo),
        street: cleanString(address.street || address.streetNo),
        name: cleanString(address.name || address.label || flatAddress || "Delivery Address"),
        type: cleanString(address.type || "normal") || "normal",
    };
}

function normalizePaymentMode(orderData) {
    if (orderData?.isPaid === true) return "PREPAID";
    const paymentStatus = cleanString(orderData?.paymentStatus).toLowerCase();
    if (["paid", "captured", "settled", "completed"].includes(paymentStatus)) {
        return "PREPAID";
    }
    if (["unpaid", "pending", "failed", "cod", "cash"].includes(paymentStatus)) {
        return "COD";
    }

    const raw = cleanString(
        orderData?.paymentMode ||
        orderData?.paymentMethod ||
        orderData?.paymentType ||
        paymentStatus
    ).toLowerCase();

    if (["cash", "cod", "cash_on_delivery", "unpaid", "pending"].includes(raw)) {
        return "COD";
    }
    return "PREPAID";
}

function toQatarDateTimeString(value) {
    if (!value) return "";
    let dt;
    if (typeof value.toDate === "function") {
        dt = DateTime.fromJSDate(value.toDate(), { zone: QATAR_ZONE });
    } else if (value instanceof Date) {
        dt = DateTime.fromJSDate(value, { zone: QATAR_ZONE });
    } else if (typeof value === "number") {
        dt = DateTime.fromMillis(value, { zone: QATAR_ZONE });
    } else {
        dt = DateTime.fromISO(cleanString(value), { zone: QATAR_ZONE });
        if (!dt.isValid) {
            dt = DateTime.fromFormat(cleanString(value), "yyyy-LL-dd HH:mm:ss", { zone: QATAR_ZONE });
        }
    }
    return dt && dt.isValid ? dt.setZone(QATAR_ZONE).toFormat("yyyy-LL-dd HH:mm:ss") : "";
}

function normalizeItems(orderData) {
    const rawItems = Array.isArray(orderData?.items)
        ? orderData.items
        : Array.isArray(orderData?.orderItems)
            ? orderData.orderItems
            : [];

    return rawItems
        .map((item) => {
            const quantity = Math.max(1, numberOrZero(item.quantity ?? item.qty ?? 1));
            const rawTotal = roundMoney(numberOrZero(item.total ?? item.subtotal ?? item.totalPrice ?? item.amount));
            const unitPrice = roundMoney(numberOrZero(item.price ?? item.unitPrice ?? item.finalPrice));
            // If total is missing/zero, derive it from unit price; if that's also zero, keep as-is
            // (do NOT silently drop items — Rafeeq will reject 0-total but the admin should see the error)
            const derivedTotal = rawTotal > 0 ? rawTotal : roundMoney(unitPrice * quantity);
            const unitAmount = derivedTotal > 0
                ? roundMoney(derivedTotal / quantity)
                : unitPrice;
            return {
                name: cleanString(item.name || item.itemName || item.title || "Item"),
                quantity,
                amount: unitAmount,
                total: derivedTotal,
                _hadZeroTotal: rawTotal === 0, // internal flag for logging only
            };
        })
        .filter((item) => item.name)
        .map(({ _hadZeroTotal, ...item }) => item); // strip internal flag before sending
}

function buildRafeeqOrderPayload(orderId, orderData, integrationConfig) {
    const branchIds = orderBranchIds(orderData);
    const locationId = resolveLocationId(integrationConfig, branchIds);
    const customer = extractCustomer(orderData);
    const address = extractAddress(orderData);
    const items = normalizeItems(orderData);
    const subtotal = roundMoney(numberOrZero(orderData?.subtotal ?? orderData?.subTotal ?? orderData?.itemsTotal));
    const delivery = roundMoney(numberOrZero(orderData?.deliveryFee ?? orderData?.deliveryCharge ?? orderData?.delivery));
    const total = roundMoney(numberOrZero(orderData?.totalAmount ?? orderData?.grandTotal ?? orderData?.amount ?? orderData?.total ?? orderData?.totalPrice));
    const preorderAt = orderData?.preOrderDate || orderData?.preOrderAt || orderData?.scheduledAt || orderData?.scheduledFor;
    const preOrderDate = toQatarDateTimeString(preorderAt);
    const merchantOrderId = cleanString(orderData?.dailyOrderNumber || orderData?.orderNumber || orderData?.OrderID || orderId);

    const missing = [];
    if (!locationId) missing.push("location_id");
    if (!customer.name) missing.push("customer.name");
    if (!customer.mobile_number) missing.push("customer.mobile_number");
    if (!address.latitude) missing.push("address.latitude");
    if (!address.longitude) missing.push("address.longitude");
    if (!items.length) missing.push("items");
    if (total <= 0) missing.push("order.total");

    if (missing.length) {
        throw new RafeeqPayloadValidationError(
            `Order is missing Rafeeq delivery fields: ${missing.join(", ")}`,
            missing
        );
    }

    return {
        location_id: locationId,
        customer,
        address,
        order: {
            sub_total: subtotal > 0 ? subtotal : Math.max(0, roundMoney(total - delivery)),
            delivery,
            total,
            payment_mode: normalizePaymentMode(orderData),
            pre_order: Boolean(preOrderDate),
            ...(preOrderDate ? { pre_order_date: preOrderDate } : {}),
            vehicle_choice: resolveVehicleChoice(integrationConfig, orderBranchIds(orderData)),
            merchant_order_id: merchantOrderId,
        },
        items,
    };
}

function buildExternalDeliverySeed({ externalOrderId = "", status = "not_requested", locationId = "" } = {}) {
    return {
        provider: "rafeeq",
        status,
        externalOrderId,
        merchantOrderId: "",
        locationId,
        orderStatusText: "",
        driverStatusText: "",
        lastSyncAt: null,
        lastWebhookAt: null,
        driver: {
            id: "",
            name: "",
            phone: "",
            latitude: "",
            longitude: "",
        },
        error: null,
    };
}

module.exports = {
    QATAR_ZONE,
    RafeeqPayloadValidationError,
    buildExternalDeliverySeed,
    buildRafeeqOrderPayload,
    normalizePaymentMode,
    normalizePhone,
    toQatarDateTimeString,
};
