"use strict";

/**
 * aggregatorCatalogClient.js
 * =============================
 * Handles catalog and menu push, channel pricing overrides, and promotion/coupon sync
 * across aggregators:
 *   - Talabat (Delivery Hero v2 Catalog API & Promotion API)
 *   - Keeta (Keeta SPU/SKU Catalog Sync API)
 */

const { logger } = require("firebase-functions");
const {
    getCachedToken,
    setCachedToken,
    invalidateCachedToken,
    executeRequest,
    createAxiosInstance,
    AggregatorApiError,
    toPositiveNumber,
    toStr,
    normalizeBaseUrl,
} = require("./baseAggregatorClient");

const TALABAT_PROD_BASE_URL = "https://talabat.partner.deliveryhero.io";
const TALABAT_SANDBOX_BASE_URL = "https://sandbox.talabat.partner.deliveryhero.io";

const KEETA_PROD_BASE_URL = "https://open.keeta.com";
const KEETA_SANDBOX_BASE_URL = "https://sandbox-open.keeta.com";

// ─────────────────────────────────────────────────────────────────────────────
// Auth Helpers
// ─────────────────────────────────────────────────────────────────────────────

async function _getTalabatToken(apiKey, apiSecret, baseUrl) {
    const cacheKey = `talabat:${apiKey}`;
    const cached = getCachedToken(cacheKey);
    if (cached) return cached.token;

    const axiosInstance = createAxiosInstance(baseUrl);
    const response = await executeRequest(
        "talabat",
        "getAccessToken",
        () => axiosInstance.post(
            "/v2/oauth/token",
            new URLSearchParams({
                grant_type: "client_credentials",
                client_id: apiKey,
                client_secret: apiSecret,
            }).toString(),
            { headers: { "Content-Type": "application/x-www-form-urlencoded" } }
        ),
        { maxRetries: 2 }
    );

    const { access_token, expires_in } = response.data;
    if (!access_token) {
        throw new AggregatorApiError("Talabat OAuth token response missing access_token", "auth", null, false);
    }
    const ttl = typeof expires_in === "number" ? expires_in : 7200;
    setCachedToken(cacheKey, access_token, ttl);
    return access_token;
}

async function _getKeetaToken(apiKey, apiSecret, baseUrl) {
    const cacheKey = `keeta:${apiKey}`;
    const cached = getCachedToken(cacheKey);
    if (cached) return cached.token;

    const axiosInstance = createAxiosInstance(baseUrl);
    const response = await executeRequest(
        "keeta",
        "getAccessToken",
        () => axiosInstance.post("/open/api/v1/oauth/token", {
            grant_type: "client_credentials",
            app_id: apiKey,
            app_secret: apiSecret,
        }),
        { maxRetries: 2 }
    );

    const data = response.data?.data || response.data;
    const token = data?.access_token || data?.token || data?.accessToken;
    if (!token) {
        throw new AggregatorApiError("Keeta OAuth token response missing access_token", "auth", null, false);
    }
    const ttl = typeof data?.expires_in === "number" ? data.expires_in : 7200;
    setCachedToken(cacheKey, token, ttl);
    return token;
}

// ─────────────────────────────────────────────────────────────────────────────
// Payload Builders
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Build Delivery Hero v2 catalog JSON payload.
 *
 * @param {Array<object>} menuItems
 * @param {Array<object>} categories
 * @param {string} branchId
 * @returns {object} Delivery Hero Catalog payload
 */
function buildTalabatCatalogPayload(menuItems = [], categories = [], branchId = "") {
    const categoryMap = new Map();
    categories.forEach((cat) => {
        categoryMap.set(cat.id, {
            id: cat.id,
            name: cat.name || "Menu",
            name_ar: cat.name_ar || cat.name || "",
            sortOrder: typeof cat.sortOrder === "number" ? cat.sortOrder : 0,
            items: [],
        });
    });

    const defaultCategory = {
        id: "uncategorized",
        name: "General Menu",
        name_ar: "القائمة العامة",
        sortOrder: 999,
        items: [],
    };

    let totalItemsAdded = 0;

    menuItems.forEach((item) => {
        // Check branch access if item specifies branchIds
        if (branchId && Array.isArray(item.branchIds) && item.branchIds.length > 0) {
            if (!item.branchIds.includes(branchId)) return;
        }

        // Channel availability check
        if (item.channelAvailability && item.channelAvailability.talabat === false) {
            return;
        }

        // Price override resolution
        let price = toPositiveNumber(item.price);
        if (item.channelPrices && toPositiveNumber(item.channelPrices.talabat) > 0) {
            price = toPositiveNumber(item.channelPrices.talabat);
        }

        const sku = toStr(item.sku || item.id);
        const name = toStr(item.name, "Item");
        const nameAr = toStr(item.name_ar || item.name, name);
        const description = toStr(item.description, "");
        const descriptionAr = toStr(item.description_ar, description);

        // Variants / Modifiers
        const modifierGroups = [];
        if (item.variants && typeof item.variants === "object") {
            const options = Object.entries(item.variants).map(([vId, vData]) => ({
                id: vId,
                name: toStr(vData.name, "Variant"),
                price: toPositiveNumber(vData.variantprice || vData.price),
                available: true,
            }));
            if (options.length > 0) {
                modifierGroups.push({
                    id: `group_${sku}`,
                    name: "Options",
                    minChoices: 0,
                    maxChoices: 1,
                    options,
                });
            }
        }

        const catalogItem = {
            id: sku,
            name,
            name_ar: nameAr,
            description,
            description_ar: descriptionAr,
            price,
            isAvailable: item.isAvailable !== false,
            imageUrl: toStr(item.imageUrl),
            modifierGroups: modifierGroups.length > 0 ? modifierGroups : undefined,
        };

        const catId = item.categoryId;
        if (catId && categoryMap.has(catId)) {
            categoryMap.get(catId).items.push(catalogItem);
            totalItemsAdded++;
        } else {
            defaultCategory.items.push(catalogItem);
            totalItemsAdded++;
        }
    });

    const categoryList = Array.from(categoryMap.values()).filter((cat) => cat.items.length > 0);
    if (defaultCategory.items.length > 0) {
        categoryList.push(defaultCategory);
    }
    categoryList.sort((a, b) => a.sortOrder - b.sortOrder);

    return {
        categories: categoryList,
        totalItems: totalItemsAdded,
    };
}

/**
 * Build Keeta SPU / SKU catalog payload.
 *
 * @param {Array<object>} menuItems
 * @param {Array<object>} categories
 * @param {string} branchId
 * @returns {object} Keeta Merchant Catalog payload
 */
function buildKeetaCatalogPayload(menuItems = [], categories = [], branchId = "") {
    const items = [];

    menuItems.forEach((item) => {
        if (branchId && Array.isArray(item.branchIds) && item.branchIds.length > 0) {
            if (!item.branchIds.includes(branchId)) return;
        }

        if (item.channelAvailability && item.channelAvailability.keeta === false) {
            return;
        }

        let price = toPositiveNumber(item.price);
        if (item.channelPrices && toPositiveNumber(item.channelPrices.keeta) > 0) {
            price = toPositiveNumber(item.channelPrices.keeta);
        }

        const skuId = toStr(item.sku || item.id);
        const name = toStr(item.name, "Item");

        items.push({
            spuId: skuId,
            skuId: skuId,
            name: name,
            price: price,
            status: item.isAvailable !== false ? "available" : "sold_out",
            categoryId: toStr(item.categoryId),
            description: toStr(item.description),
            imageUrl: toStr(item.imageUrl),
        });
    });

    return {
        items,
        totalItems: items.length,
    };
}

/**
 * Build Snoonu Merchant Catalog payload.
 *
 * @param {Array<object>} menuItems
 * @param {Array<object>} categories
 * @param {string} branchId
 * @returns {object} Snoonu Catalog payload
 */
function buildSnoonuCatalogPayload(menuItems = [], categories = [], branchId = "") {
    const items = [];

    menuItems.forEach((item) => {
        if (branchId && Array.isArray(item.branchIds) && item.branchIds.length > 0) {
            if (!item.branchIds.includes(branchId)) return;
        }

        if (item.channelAvailability && item.channelAvailability.snoonu === false) {
            return;
        }

        let price = toPositiveNumber(item.price);
        if (item.channelPrices && toPositiveNumber(item.channelPrices.snoonu) > 0) {
            price = toPositiveNumber(item.channelPrices.snoonu);
        }

        const sku = toStr(item.sku || item.id);
        const name = toStr(item.name, "Item");
        const nameAr = toStr(item.name_ar || item.name, name);
        const description = toStr(item.description, "");
        const descriptionAr = toStr(item.description_ar, description);

        items.push({
            id: sku,
            name,
            name_ar: nameAr,
            description,
            description_ar: descriptionAr,
            price,
            is_available: item.isAvailable !== false,
            image_url: toStr(item.imageUrl),
            category_id: toStr(item.categoryId),
        });
    });

    return {
        items,
        totalItems: items.length,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// Public APIs
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Push full menu catalog to Talabat.
 */
async function pushTalabatCatalog({
    apiKey,
    apiSecret,
    chainId,
    vendorId,
    storeId,
    menuItems = [],
    categories = [],
    branchId = "",
    environment = "sandbox",
    baseUrlOverride = "",
}) {
    const baseUrl = normalizeBaseUrl(baseUrlOverride) || (environment === "production" ? TALABAT_PROD_BASE_URL : TALABAT_SANDBOX_BASE_URL);
    const token = await _getTalabatToken(apiKey, apiSecret, baseUrl);
    const axiosInstance = createAxiosInstance(baseUrl);

    const targetVendorId = toStr(vendorId || storeId);
    if (!targetVendorId) {
        throw new AggregatorApiError("Talabat vendorId or storeId is required", "validation", 400, false);
    }

    const { categories: catalogCategories, totalItems } = buildTalabatCatalogPayload(menuItems, categories, branchId);

    const endpoint = chainId
        ? `/v2/chains/${encodeURIComponent(chainId)}/vendors/${encodeURIComponent(targetVendorId)}/catalog`
        : `/v2/catalog`;

    const payload = {
        vendorId: targetVendorId,
        chainId: chainId || undefined,
        categories: catalogCategories,
    };

    try {
        await executeRequest(
            "talabat",
            "pushCatalog",
            () => axiosInstance.put(endpoint, payload, {
                headers: {
                    Authorization: `Bearer ${token}`,
                    "Content-Type": "application/json",
                },
            }),
            { maxRetries: 2 }
        );

        logger.info(`[TalabatCatalog] Pushed catalog with ${totalItems} items across ${catalogCategories.length} categories for vendor ${targetVendorId}`);
        return {
            success: true,
            aggregator: "talabat",
            vendorId: targetVendorId,
            itemCount: totalItems,
            categoryCount: catalogCategories.length,
            message: `Catalog pushed to Talabat (${totalItems} items)`,
        };
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`talabat:${apiKey}`);
        logger.error(`[TalabatCatalog] Failed to push catalog to ${targetVendorId}:`, err.message);
        throw err;
    }
}

/**
 * Push catalog batch update to Keeta.
 */
async function pushKeetaCatalog({
    apiKey,
    apiSecret,
    storeId,
    menuItems = [],
    categories = [],
    branchId = "",
    environment = "sandbox",
    baseUrlOverride = "",
}) {
    const baseUrl = normalizeBaseUrl(baseUrlOverride) || (environment === "production" ? KEETA_PROD_BASE_URL : KEETA_SANDBOX_BASE_URL);
    const token = await _getKeetaToken(apiKey, apiSecret, baseUrl);
    const axiosInstance = createAxiosInstance(baseUrl);

    const shopId = toStr(storeId);
    if (!shopId) {
        throw new AggregatorApiError("Keeta shopId is required", "validation", 400, false);
    }

    const { items, totalItems } = buildKeetaCatalogPayload(menuItems, categories, branchId);

    const payload = {
        shopId,
        items,
    };

    try {
        await executeRequest(
            "keeta",
            "pushCatalog",
            () => axiosInstance.post("/open/api/v1/merchantUpdate", payload, {
                headers: {
                    Authorization: `Bearer ${token}`,
                    "Content-Type": "application/json",
                },
            }),
            { maxRetries: 2 }
        );

        logger.info(`[KeetaCatalog] Pushed ${totalItems} items for shop ${shopId}`);
        return {
            success: true,
            aggregator: "keeta",
            storeId: shopId,
            itemCount: totalItems,
            message: `Catalog pushed to Keeta (${totalItems} items)`,
        };
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`keeta:${apiKey}`);
        logger.error(`[KeetaCatalog] Failed to push catalog to ${shopId}:`, err.message);
        throw err;
    }
}

/**
 * Push catalog batch update to Snoonu.
 */
async function pushSnoonuCatalog({
    apiKey,
    storeId,
    menuItems = [],
    categories = [],
    branchId = "",
    environment = "sandbox",
    baseUrlOverride = "",
}) {
    const baseUrl = normalizeBaseUrl(baseUrlOverride) || (environment === "production" ? "https://api.snoonu.com" : "https://sandbox-api.snoonu.com");
    const axiosInstance = createAxiosInstance(baseUrl);

    const merchantId = toStr(storeId);
    if (!merchantId) {
        throw new AggregatorApiError("Snoonu merchantId/storeId is required", "validation", 400, false);
    }

    const { items, totalItems } = buildSnoonuCatalogPayload(menuItems, categories, branchId);

    const payload = {
        merchant_id: merchantId,
        items,
    };

    try {
        await executeRequest(
            "snoonu",
            "pushCatalog",
            () => axiosInstance.post("/partner/v1/menu/items", payload, {
                headers: {
                    Authorization: `Bearer ${apiKey}`,
                    "X-Api-Key": apiKey,
                    "Content-Type": "application/json",
                },
            }),
            { maxRetries: 2 }
        );

        logger.info(`[SnoonuCatalog] Pushed ${totalItems} items for merchant ${merchantId}`);
        return {
            success: true,
            aggregator: "snoonu",
            storeId: merchantId,
            itemCount: totalItems,
            message: `Catalog pushed to Snoonu (${totalItems} items)`,
        };
    } catch (err) {
        logger.error(`[SnoonuCatalog] Failed to push catalog to ${merchantId}:`, err.message);
        throw err;
    }
}

/**
 * Push promotion / coupon to Talabat.
 */
async function pushTalabatPromotion({
    apiKey,
    apiSecret,
    chainId,
    vendorId,
    storeId,
    coupon,
    environment = "sandbox",
    baseUrlOverride = "",
}) {
    const baseUrl = normalizeBaseUrl(baseUrlOverride) || (environment === "production" ? TALABAT_PROD_BASE_URL : TALABAT_SANDBOX_BASE_URL);
    const token = await _getTalabatToken(apiKey, apiSecret, baseUrl);
    const axiosInstance = createAxiosInstance(baseUrl);

    const targetVendorId = toStr(vendorId || storeId);
    if (!targetVendorId) {
        throw new AggregatorApiError("Talabat vendorId or storeId is required", "validation", 400, false);
    }

    const code = toStr(coupon.code).toUpperCase();
    const type = toStr(coupon.type).toLowerCase() === "fixed" ? "AMOUNT" : "PERCENTAGE";
    const value = toPositiveNumber(coupon.value);
    const minBasketValue = toPositiveNumber(coupon.min_subtotal);

    const startDate = coupon.valid_from ? new Date(coupon.valid_from.toDate ? coupon.valid_from.toDate() : coupon.valid_from).toISOString() : new Date().toISOString();
    const endDate = coupon.valid_until ? new Date(coupon.valid_until.toDate ? coupon.valid_until.toDate() : coupon.valid_until).toISOString() : new Date(Date.now() + 30 * 86400000).toISOString();

    const payload = {
        code,
        type,
        value,
        minimum_order_value: minBasketValue,
        start_time: startDate,
        end_time: endDate,
        is_active: coupon.active !== false,
        vendor_ids: [targetVendorId],
    };

    const endpoint = chainId
        ? `/v2/chains/${encodeURIComponent(chainId)}/vendors/${encodeURIComponent(targetVendorId)}/promotions`
        : `/v2/promotions`;

    try {
        await executeRequest(
            "talabat",
            "pushPromotion",
            () => axiosInstance.put(endpoint, payload, {
                headers: {
                    Authorization: `Bearer ${token}`,
                    "Content-Type": "application/json",
                },
            }),
            { maxRetries: 2 }
        );

        logger.info(`[TalabatPromo] Successfully pushed promotion ${code} to vendor ${targetVendorId}`);
        return {
            success: true,
            aggregator: "talabat",
            vendorId: targetVendorId,
            couponCode: code,
            message: `Promotion ${code} pushed to Talabat`,
        };
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`talabat:${apiKey}`);
        logger.error(`[TalabatPromo] Failed to push promo ${code} to ${targetVendorId}:`, err.message);
        throw err;
    }
}

module.exports = {
    buildTalabatCatalogPayload,
    buildKeetaCatalogPayload,
    buildSnoonuCatalogPayload,
    pushTalabatCatalog,
    pushKeetaCatalog,
    pushSnoonuCatalog,
    pushTalabatPromotion,
};
