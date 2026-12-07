"use strict";

const {
    MYFATOORAH_SECRET_OPTIONS,
    MYFATOORAH_CONFIG_DOC,
    loadMyFatoorahConfig,
    invalidateMyFatoorahConfigCache,
    myFatoorahRequest,
    verifyWebhookSignature,
} = require("./integrations/myFatoorahClient");
const { creditCompanyWalletTopUp } = require("./companyWalletFunctions");

function firstNonEmpty(...args) {
    for (const val of args) {
        if (val !== undefined && val !== null && val !== "") return val;
    }
    return null;
}

function posPaymentMoney(value) {
    const n = typeof value === "number" ? value : Number(value);
    return Number.isFinite(n) ? Math.round(n * 100) / 100 : 0;
}

function maskSecret(str) {
    const clean = str ? String(str).trim() : "";
    if (!clean) return null;
    if (clean.length <= 4) return "****";
    return `${clean.slice(0, 4)}${"*".repeat(Math.min(clean.length - 4, 20))}`;
}

function orderMatchesAuthUser(orderData = {}, auth = {}) {
    const uid = auth.uid || "";
    const email = (auth.token?.email || "").toString().trim().toLowerCase();
    const phone = (auth.token?.phone_number || "").toString().trim();

    const ownerCandidates = [
        orderData.customerId,
        orderData.userId,
        orderData.uid,
        orderData.customerUid,
    ]
        .filter((v) => v !== undefined && v !== null && String(v).trim() !== "")
        .map((v) => String(v).trim());

    if (uid && ownerCandidates.includes(uid)) return true;

    const orderEmail = (orderData.customerEmail || orderData.email || "").toString().trim().toLowerCase();
    if (email && (orderEmail === email || ownerCandidates.map((x) => x.toLowerCase()).includes(email))) {
        return true;
    }

    const orderPhone = (orderData.customerPhone || orderData.phone || "").toString().trim();
    if (phone && (orderPhone === phone || ownerCandidates.includes(phone))) {
        return true;
    }

    return false;
}

function registerPaymentFunctions(exports, context) {
    const {
        onCall,
        onRequest,
        HttpsError,
        logger,
        GCP_LOCATION,
        db,
        FieldValue,
        loadCallableStaffData,
        normalizeStaffRole,
    } = context;

    async function assertPaymentAdmin(request, action) {
        if (!request.auth) {
            throw new HttpsError("unauthenticated", "Authentication required.");
        }
        if (typeof loadCallableStaffData !== "function" || typeof normalizeStaffRole !== "function") {
            throw new HttpsError("failed-precondition", "Admin verification helper is unavailable.");
        }
        const staff = await loadCallableStaffData(request.auth);
        const role = normalizeStaffRole(staff?.data?.role || staff?.data?.staffType || "");
        const perms = staff?.data?.permissions || {};
        const isSuperAdmin = ["super_admin", "superadmin", "dev_admin"].includes(role);
        const isAdmin = isSuperAdmin || (role === "branch_admin" && perms.canManageSettings === true);
        if (!staff || staff.data?.isActive === false || !isAdmin) {
            throw new HttpsError("permission-denied", `Admin permission is required for ${action}.`);
        }
        return staff;
    }

    exports.getMyFatoorahConfigStatus = onCall({ region: GCP_LOCATION, maxInstances: 5 }, async (request) => {
        await assertPaymentAdmin(request, "getMyFatoorahConfigStatus");
        const cfg = await loadMyFatoorahConfig();
        const docSnap = await db.doc(MYFATOORAH_CONFIG_DOC).get();
        const fsData = docSnap.exists ? (docSnap.data() || {}) : {};
        return {
            success: true,
            configured: Boolean(cfg.apiKey),
            source: cfg.source,
            environment: cfg.environment,
            baseUrl: cfg.baseUrl,
            currency: cfg.currency,
            hasApiKey: Boolean(cfg.apiKey),
            hasWebhookSecret: Boolean(cfg.webhookSecret),
            apiKeyPreview: maskSecret(fsData.apiKey || cfg.apiKey),
            webhookSecretPreview: maskSecret(fsData.webhookSecret || cfg.webhookSecret),
        };
    });

    exports.setMyFatoorahConfig = onCall({ region: GCP_LOCATION, maxInstances: 5 }, async (request) => {
        await assertPaymentAdmin(request, "setMyFatoorahConfig");
        const payload = request.data || {};
        const apiKey = firstNonEmpty(payload.apiKey) ? String(payload.apiKey).trim() : "";
        const webhookSecret = firstNonEmpty(payload.webhookSecret) ? String(payload.webhookSecret).trim() : "";
        const baseUrl = firstNonEmpty(payload.baseUrl) ? String(payload.baseUrl).trim().replace(/\/+$/, "") : "";
        const environment = String(payload.environment || "").toLowerCase() === "sandbox" ? "sandbox" : "production";
        const currency = firstNonEmpty(payload.currency) ? String(payload.currency).trim().toUpperCase() : "";

        const updates = {
            environment,
            updatedAt: FieldValue.serverTimestamp(),
            updatedByUid: request.auth.uid,
        };
        if (apiKey && !apiKey.includes("•")) updates.apiKey = apiKey;
        if (webhookSecret && !webhookSecret.includes("•")) updates.webhookSecret = webhookSecret;
        if (baseUrl) updates.baseUrl = baseUrl;
        if (currency) updates.currency = currency;

        await db.doc(MYFATOORAH_CONFIG_DOC).set(updates, { merge: true });
        invalidateMyFatoorahConfigCache();
        const latest = await loadMyFatoorahConfig();
        return {
            success: true,
            configured: Boolean(latest.apiKey),
            environment: latest.environment,
            baseUrl: latest.baseUrl,
            currency: latest.currency,
            hasWebhookSecret: Boolean(latest.webhookSecret),
        };
    });

    exports.testMyFatoorahConnection = onCall({ region: GCP_LOCATION, maxInstances: 5 }, async (request) => {
        await assertPaymentAdmin(request, "testMyFatoorahConnection");
        const cfg = await loadMyFatoorahConfig();
        if (!cfg.apiKey) {
            return { success: false, message: "MyFatoorah API key is not configured." };
        }
        try {
            const data = await myFatoorahRequest("/v2/InitiatePayment", {
                InvoiceAmount: 10,
                CurrencyIso: cfg.currency || "QAR",
            });
            const count = Array.isArray(data?.PaymentMethods) ? data.PaymentMethods.length : 0;
            return {
                success: true,
                environment: cfg.environment,
                currency: cfg.currency,
                paymentMethodCount: count,
                message: `Connected to MyFatoorah (${cfg.environment}, ${cfg.currency}). ${count} payment method(s) active.`,
            };
        } catch (err) {
            return {
                success: false,
                message: err?.message || "MyFatoorah connection test failed.",
            };
        }
    });

    exports.customerMyFatoorahInitiatePayment = onCall({ region: GCP_LOCATION, maxInstances: 5, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
        if (!request.auth) throw new HttpsError("unauthenticated", "Authentication required.");

        const invoiceAmount = posPaymentMoney(request.data?.invoiceAmount);
        if (invoiceAmount <= 0) {
            throw new HttpsError("invalid-argument", "A valid invoice amount is required.");
        }

        const cfg = await loadMyFatoorahConfig();
        const data = await myFatoorahRequest("/v2/InitiatePayment", {
            InvoiceAmount: invoiceAmount,
            CurrencyIso: firstNonEmpty(request.data?.currencyIso, cfg.currency, "QAR"),
        });

        return { paymentMethods: data.PaymentMethods || [] };
    });

    exports.customerMyFatoorahExecutePayment = onCall({ region: GCP_LOCATION, maxInstances: 5, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
        if (!request.auth) throw new HttpsError("unauthenticated", "Authentication required.");

        const orderId = request.data?.orderId || request.data?.customerReference;
        if (!orderId) {
            throw new HttpsError("invalid-argument", "Order ID is required.");
        }

        const orderSnap = await db.collection("Orders").doc(orderId).get();
        if (!orderSnap.exists) {
            throw new HttpsError("not-found", "Order not found.");
        }

        const orderData = orderSnap.data() || {};
        if (!orderMatchesAuthUser(orderData, request.auth)) {
            logger.warn(`[customerMyFatoorahExecutePayment] Permission denied for Order ${orderId}.`, {
                uid: request.auth.uid,
            });
            throw new HttpsError("permission-denied", "You do not have permission to pay for this order.");
        }

        if (orderData.status !== "pending_payment") {
            throw new HttpsError("failed-precondition", `Order cannot be paid in status: ${orderData.status}`);
        }

        // Authoritative server-side amount (never trust client-supplied invoiceValue).
        const serverOrderTotal = posPaymentMoney(
            firstNonEmpty(orderData.totalAmount, orderData.grandTotal, orderData.total, orderData.amount)
        );
        if (serverOrderTotal <= 0) {
            throw new HttpsError("failed-precondition", "Order total must be greater than zero.");
        }

        const paymentMethodId = Number(request.data?.paymentMethodId);
        if (!Number.isFinite(paymentMethodId) || paymentMethodId <= 0) {
            throw new HttpsError("invalid-argument", "A valid paymentMethodId is required.");
        }

        const cfg = await loadMyFatoorahConfig();
        const data = await myFatoorahRequest("/v2/ExecutePayment", {
            PaymentMethodId: paymentMethodId,
            InvoiceValue: serverOrderTotal,
            DisplayCurrencyIso: firstNonEmpty(orderData.currency, request.data?.displayCurrencyIso, cfg.currency, "QAR"),
            CustomerName: firstNonEmpty(request.data?.customerName, orderData.customerName, "Customer"),
            CustomerEmail: firstNonEmpty(request.data?.customerEmail, orderData.customerEmail),
            CustomerMobile: firstNonEmpty(request.data?.customerMobile, orderData.customerPhone),
            CustomerReference: orderId,
            CallBackUrl: firstNonEmpty(request.data?.callbackUrl),
            ErrorUrl: firstNonEmpty(request.data?.errorUrl),
            Language: firstNonEmpty(request.data?.language, "EN"),
        });

        return {
            isSuccess: true,
            paymentUrl: data.PaymentURL,
            invoiceId: data.InvoiceId,
            invoiceValue: serverOrderTotal,
            raw: data,
        };
    });

    exports.customerMyFatoorahGetPaymentStatus = onCall({ region: GCP_LOCATION, maxInstances: 5, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
        if (!request.auth) throw new HttpsError("unauthenticated", "Authentication required.");

        const paymentId = firstNonEmpty(request.data?.paymentId);
        if (!paymentId) throw new HttpsError("invalid-argument", "Payment id is required.");

        const keyType = firstNonEmpty(request.data?.keyType, "PaymentId");

        const data = await myFatoorahRequest("/v2/GetPaymentStatus", {
            Key: paymentId,
            KeyType: keyType,
        });

        return {
            invoiceStatus: data.InvoiceStatus || "",
            invoiceValue: data.InvoiceValue || null,
            invoiceId: data.InvoiceId || data.InvoiceID || null,
            raw: data,
        };
    });

    exports.myFatoorahWebhook = onRequest({ region: GCP_LOCATION, maxInstances: 10, secrets: MYFATOORAH_SECRET_OPTIONS }, async (req, res) => {
        // Browser redirect callback verification (server verifies directly with MyFatoorah /v2/GetPaymentStatus)
        if (req.method === "GET") {
            const callbackPaymentId = firstNonEmpty(req.query?.paymentId, req.query?.PaymentId, req.query?.Id);
            if (!callbackPaymentId) {
                return res.status(200).send("<html><body><h3>Payment Status Checked</h3><p>You can close this window.</p></body></html>");
            }
            try {
                const statusData = await myFatoorahRequest("/v2/GetPaymentStatus", {
                    Key: String(callbackPaymentId),
                    KeyType: "PaymentId",
                });
                const ref = String(statusData.CustomerReference || "").trim();
                const invoiceId = firstNonEmpty(statusData.InvoiceId, statusData.InvoiceID);
                if (ref.startsWith("wallet_topup:") && invoiceId) {
                    const topupResult = await creditCompanyWalletTopUp({ db, FieldValue, logger, invoiceId, statusData });
                    const ok = topupResult?.success === true;
                    return res.status(200).send(
                        `<html><body style="font-family:sans-serif;text-align:center;padding:40px">` +
                        `<h2>${ok ? "Wallet Top-Up Confirmed" : "Payment Status: " + String(statusData.InvoiceStatus || "Pending")}</h2>` +
                        `<p>${ok ? "Your Qore Delivery Wallet has been credited. You may close this tab." : "Please return to the Admin dashboard to verify."}</p>` +
                        `<script>try{if(window.opener)window.opener.focus();}catch(e){}</script></body></html>`
                    );
                }
                return res.status(200).send(
                    `<html><body style="font-family:sans-serif;text-align:center;padding:40px"><h2>Payment Status: ${String(statusData.InvoiceStatus || "Received")}</h2><p>You may close this tab.</p></body></html>`
                );
            } catch (err) {
                logger.warn("[myFatoorahWebhook] GET callback check failed:", err?.message || err);
                return res.status(200).send("<html><body style=\"font-family:sans-serif;text-align:center;padding:40px\"><h3>Unable to verify payment yet</h3><p>Please return to the app and click Verify.</p></body></html>");
            }
        }

        if (req.method !== "POST") {
            return res.status(405).send("Method Not Allowed");
        }

        const isValidSig = await verifyWebhookSignature(req);
        if (!isValidSig) {
            logger.warn("[myFatoorahWebhook] Invalid signature");
            return res.status(403).send("Invalid signature");
        }

        const payload = req.body || {};
        const eventData = payload.Data && typeof payload.Data === "object" ? payload.Data : {};
        const v2Invoice = eventData.Invoice && typeof eventData.Invoice === "object" ? eventData.Invoice : {};
        const v2Tx = eventData.Transaction && typeof eventData.Transaction === "object" ? eventData.Transaction : {};

        const paymentId = firstNonEmpty(eventData.PaymentId, v2Tx.PaymentId);
        const invoiceId = firstNonEmpty(eventData.InvoiceId, eventData.InvoiceID, v2Invoice.Id);
        const rawReference = firstNonEmpty(eventData.CustomerReference, v2Invoice.ExternalIdentifier);

        if (!paymentId && !invoiceId) {
            logger.warn("[myFatoorahWebhook] Missing PaymentId/InvoiceId in payload.");
            return res.status(200).send("OK");
        }

        try {
            const statusData = await myFatoorahRequest("/v2/GetPaymentStatus", {
                Key: String(paymentId || invoiceId),
                KeyType: paymentId ? "PaymentId" : "InvoiceId",
            });

            const orderId = firstNonEmpty(statusData.CustomerReference, rawReference);
            const verifiedInvoiceId = firstNonEmpty(statusData.InvoiceId, statusData.InvoiceID, invoiceId);

            // Handle Company Delivery Wallet Top-Ups cleanly via shared idempotent helper
            if ((orderId && String(orderId).startsWith("wallet_topup:")) || verifiedInvoiceId) {
                const isWalletRef = orderId && String(orderId).startsWith("wallet_topup:");
                if (isWalletRef && verifiedInvoiceId) {
                    await creditCompanyWalletTopUp({
                        db,
                        FieldValue,
                        logger,
                        invoiceId: verifiedInvoiceId,
                        statusData,
                    });
                    return res.status(200).send("OK");
                }
            }

            const verifiedStatus = statusData.InvoiceStatus || "";
            if (verifiedStatus !== "Paid" && verifiedStatus !== "Captured") {
                logger.log(`[myFatoorahWebhook] Verified status is ${verifiedStatus}. Ignoring.`);
                return res.status(200).send("OK");
            }

            if (!orderId) {
                logger.warn("[myFatoorahWebhook] Verified payment missing CustomerReference.");
                return res.status(200).send("OK");
            }

            const verifiedPaymentId = String(paymentId || statusData.InvoiceId || invoiceId);
            const paidAmount = posPaymentMoney(statusData.InvoiceValue);

            await db.runTransaction(async (transaction) => {
                const paymentLedgerRef = db.collection("processed_payment_ids").doc(`myfatoorah_${verifiedPaymentId}`);
                const paymentLedgerSnap = await transaction.get(paymentLedgerRef);
                if (paymentLedgerSnap.exists) {
                    const existingRef = paymentLedgerSnap.data()?.orderId;
                    if (existingRef && existingRef !== orderId) {
                        logger.error(`[myFatoorahWebhook] Replay blocked: Payment ${verifiedPaymentId} already claimed by ${existingRef}, attempted ${orderId}.`);
                    }
                    return;
                }

                const orderRef = db.collection("Orders").doc(orderId);
                const orderSnap = await transaction.get(orderRef);

                if (!orderSnap.exists) {
                    logger.warn(`[myFatoorahWebhook] Order ${orderId} not found.`);
                    return;
                }

                const orderData = orderSnap.data() || {};
                const verifiedCustomerRef = firstNonEmpty(statusData.CustomerReference);
                if (verifiedCustomerRef && String(verifiedCustomerRef).trim() !== String(orderId).trim()) {
                    logger.error(`[myFatoorahWebhook] CustomerReference mismatch for ${orderId}: got ${verifiedCustomerRef}`);
                    return;
                }

                const expectedOrderTotal = posPaymentMoney(
                    firstNonEmpty(orderData.totalAmount, orderData.grandTotal, orderData.total, orderData.amount)
                );
                if (expectedOrderTotal > 0 && paidAmount + 0.01 < expectedOrderTotal) {
                    logger.error(`[myFatoorahWebhook] Paid amount mismatch for ${orderId}: paid=${paidAmount}, expected=${expectedOrderTotal}`);
                    return;
                }

                if (orderData.status !== "pending_payment") {
                    logger.log(`[myFatoorahWebhook] Order ${orderId} already transitioned to ${orderData.status}. Ignoring.`);
                    return;
                }

                transaction.set(paymentLedgerRef, {
                    provider: "myfatoorah",
                    paymentId: verifiedPaymentId,
                    invoiceId: verifiedInvoiceId ? String(verifiedInvoiceId) : null,
                    orderId,
                    amount: paidAmount,
                    createdAt: FieldValue.serverTimestamp(),
                });

                transaction.update(orderRef, {
                    status: "pending",
                    paymentStatus: "paid",
                    paymentProvider: "myfatoorah",
                    paymentProviderStatus: verifiedStatus,
                    paymentProviderInvoiceId: verifiedInvoiceId || null,
                    paymentProviderTransactionId: verifiedPaymentId,
                    paymentDate: FieldValue.serverTimestamp(),
                    _cloudFunctionUpdate: true,
                });
            });

            return res.status(200).send("OK");
        } catch (error) {
            logger.error("[myFatoorahWebhook] Error processing webhook:", error);
            return res.status(500).send("Internal Server Error");
        }
    });
}

module.exports = {
    registerPaymentFunctions,
    __private: {
        orderMatchesAuthUser,
        posPaymentMoney,
    },
};
