"use strict";

const { DateTime } = require("luxon");
const { resolveLocationId, resolveVehicleChoice } = require("./rafeeqClient");

const QATAR_ZONE = "Asia/Qatar";
const RAFEEQ_ADDRESS_SHORTNAME_MAX = 50;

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
    return [...new Set(ids)];
}

function normalizePhone(value) {
    const digits = cleanString(value).replace(/[^\d+]/g, "");
    if (!digits) return "";
    if (digits.startsWith("+974")) return digits.slice(4);
    if (digits.startsWith("974") && digits.length >= 11) return digits.slice(3);
    if (digits.startsWith("+")) return digits.slice(1);
    return digits;
}

function extractCustomer(orderData) {
    const customer = orderData?.customer && typeof orderData.customer === "object"
        ? orderData.customer
        : {};
    let rawName = cleanString(
        customer.name ||
        customer.customerName ||
        orderData.customerName ||
        orderData.CustomerName ||
        orderData.name ||
        "Customer"
    );

    // Rafeeq QA compatibility workaround: 
    // The Rafeeq backend crashes in findOrCreateCustomer if the name lacks a space (e.g. splitting fails).
    // Append a placeholder surname if only one word is provided.
    if (rawName && !rawName.includes(" ")) {
        rawName += " .";
    }

    return {
        name: rawName,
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

function extractCoordinates(address, orderData) {
    const location = orderData?.location && typeof orderData.location === "object"
        ? orderData.location
        : {};
    const riderLocation = orderData?.deliveryLocation && typeof orderData.deliveryLocation === "object"
        ? orderData.deliveryLocation
        : {};
    const geoPoint = orderData?.deliveryAddress?.geolocation &&
        typeof orderData.deliveryAddress.geolocation === "object"
        ? orderData.deliveryAddress.geolocation
        : {};
    const geoPointVal = geoPoint?.geoPointValue && typeof geoPoint.geoPointValue === "object"
        ? geoPoint.geoPointValue
        : {};

    const lat = address.latitude ?? address.lat ??
        location.latitude ?? location.lat ??
        riderLocation.latitude ?? riderLocation.lat ??
        geoPoint.latitude ?? geoPoint._latitude ?? geoPointVal.latitude ?? geoPointVal._latitude;
    const lng = address.longitude ?? address.lng ?? address.lon ??
        location.longitude ?? location.lng ??
        riderLocation.longitude ?? riderLocation.lng ??
        geoPoint.longitude ?? geoPoint._longitude ?? geoPointVal.longitude ?? geoPointVal._longitude;

    return {
        latitude: cleanString(lat),
        longitude: cleanString(lng),
    };
}

function extractAddress(orderData) {
    const address = orderData?.address && typeof orderData.address === "object"
        ? orderData.address
        : orderData?.deliveryAddressDetails && typeof orderData.deliveryAddressDetails === "object"
            ? orderData.deliveryAddressDetails
            : orderData?.deliveryAddress && typeof orderData.deliveryAddress === "object"
                ? orderData.deliveryAddress
                : {};
    const flatAddress = typeof orderData?.deliveryAddress === "string"
        ? orderData.deliveryAddress
        : cleanString(orderData?.addressLine || orderData?.customerAddress || address.fullAddress);
    const coordinates = extractCoordinates(address, orderData);

    let rawAddressName = cleanString(address.name || address.label || flatAddress || "Delivery Address");
    
    // Rafeeq QA compatibility workaround:
    // Truncate address name to prevent ER_DATA_TOO_LONG crash in Rafeeq backend.
    // Update this limit if Rafeeq publishes an official column limit.
    if (rawAddressName.length > RAFEEQ_ADDRESS_SHORTNAME_MAX) {
        rawAddressName = rawAddressName.substring(0, RAFEEQ_ADDRESS_SHORTNAME_MAX);
    }

    return {
        apartment: cleanString(address.apartment || address.apartmentNo || address.flat || address.unit),
        latitude: coordinates.latitude,
        longitude: coordinates.longitude,
        building: cleanString(address.building || address.buildingNo || address.buildingNumber),
        floor: cleanString(address.floor || address.floorNo),
        zone: cleanString(address.zone || address.zoneNo),
        street: cleanString(address.street || address.streetNo),
        name: rawAddressName,
        type: cleanString(address.type || "normal") || "normal",
    };
}

function normalizePaymentMode(orderData) {
    const raw = cleanString(
        orderData.paymentMode ||
        orderData.paymentMethod ||
        orderData.paymentType ||
        orderData.paymentStatus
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
    let delivery = roundMoney(numberOrZero(orderData?.deliveryFee ?? orderData?.deliveryCharge ?? orderData?.delivery ?? orderData?.riderPaymentAmount ?? orderData?.deliveryCost));
    const total = roundMoney(numberOrZero(orderData?.totalAmount ?? orderData?.grandTotal ?? orderData?.amount));
    if (delivery === 0 && total > subtotal && subtotal > 0) {
        delivery = roundMoney(total - subtotal);
    }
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
            sub_total: subtotal > 0 ? subtotal : roundMoney(total - delivery),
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
