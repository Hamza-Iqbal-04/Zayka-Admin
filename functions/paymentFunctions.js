"use strict";

const {
    MYFATOORAH_SECRET_OPTIONS,
    MYFATOORAH_CONFIG_DOC,
    loadMyFatoorahConfig,
    invalidateMyFatoorahConfigCache,
    myFatoorahRequest,
    verifyWebhookSignature,
    validateMyFatoorahBaseUrl,
} = require("./integrations/myFatoorahClient");
const { creditCompanyWalletTopUp } = require("./companyWalletFunctions");
const { isActiveStaff } = require("./posRoleAccess");

function firstNonEmpty(...args) {
    for (const val of args) {
        if (val !== undefined && val !== null && val !== "") return val;
    }
    return null;
}

function escapeHtml(value) {
    return String(value ?? "")
        .replace(/&/g, "&amp;")
        .replace(/</g, "&lt;")
        .replace(/>/g, "&gt;")
        .replace(/"/g, "&quot;")
        .replace(/'/g, "&#39;");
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
    const emailVerified = auth.token?.email_verified === true;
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
    if (email && emailVerified && (orderEmail === email || ownerCandidates.map((x) => x.toLowerCase()).includes(email))) {
        return true;
    }

    const orderPhone = (orderData.customerPhone || orderData.phone || "").toString().trim();
    if (phone && (orderPhone === phone || ownerCandidates.includes(phone))) {
        return true;
    }

    return false;
}

function getAllowedCallbackHosts(location = "us-central1", projectId = "") {
    let resolvedProjectId = String(projectId || process.env.GCLOUD_PROJECT || process.env.GCP_PROJECT || "").trim();
    let authDomain = "";
    try {
        if (process.env.FIREBASE_CONFIG) {
            const parsedCfg = JSON.parse(process.env.FIREBASE_CONFIG);
            if (!resolvedProjectId && parsedCfg.projectId) resolvedProjectId = String(parsedCfg.projectId).trim();
            if (parsedCfg.authDomain) authDomain = String(parsedCfg.authDomain).trim().toLowerCase();
        }
    } catch (_) {
        // Ignore malformed FIREBASE_CONFIG.
    }
    if (!resolvedProjectId) resolvedProjectId = "mddprod-2954f";
    const loc = String(location || "us-central1").trim();

    const hosts = new Set([
        `${resolvedProjectId}.web.app`.toLowerCase(),
        `${resolvedProjectId}.firebaseapp.com`.toLowerCase(),
        `qr-${resolvedProjectId}.web.app`.toLowerCase(),
        `qr-${resolvedProjectId}.firebaseapp.com`.toLowerCase(),
        `kiosk-${resolvedProjectId}.web.app`.toLowerCase(),
        `kiosk-${resolvedProjectId}.firebaseapp.com`.toLowerCase(),
        `${loc}-${resolvedProjectId}.cloudfunctions.net`.toLowerCase(),
    ]);
    if (authDomain) hosts.add(authDomain);

    if (resolvedProjectId === "mddprod-2954f") {
        hosts.add("mddprod-admin.web.app");
        hosts.add("mddprod-admin.firebaseapp.com");
    } else if (resolvedProjectId === "mddprod-staging") {
        hosts.add("mddprod-staging-admin.web.app");
        hosts.add("mddprod-staging-admin.firebaseapp.com");
    } else if (resolvedProjectId === "chowking-qa") {
        hosts.add("chowking.web.app");
        hosts.add("chowking.firebaseapp.com");
    } else if (resolvedProjectId === "qa-chowking") {
        hosts.add("chowking-kiosk.web.app");
        hosts.add("chowking-kiosk.firebaseapp.com");
    }

    const extra = String(process.env.MYFATOORAH_ALLOWED_CALLBACK_ORIGINS || "").trim();
    if (extra) {
        for (const entry of extra.split(",")) {
            const cleaned = entry.trim();
            if (!cleaned) continue;
            try {
                hosts.add(new URL(cleaned).hostname.toLowerCase());
            } catch (_) {
                hosts.add(cleaned.toLowerCase());
            }
        }
    }
    return hosts;
}

function validateCallbackUrl(rawUrl, HttpsError, location, projectId) {
    if (!rawUrl) return null;
    const str = String(rawUrl).trim();
    if (!str) return null;
    let parsed;
    try {
        parsed = new URL(str);
    } catch (_) {
        throw new HttpsError("invalid-argument", "Invalid callback URL.");
    }
    const hostname = parsed.hostname.toLowerCase();
    const isEmulator = process.env.FUNCTIONS_EMULATOR === "true";
    const isLocalDev = isEmulator && (hostname === "localhost" || hostname === "127.0.0.1");
    if (isLocalDev && (parsed.protocol === "http:" || parsed.protocol === "https:")) {
        return parsed.toString();
    }
    if (parsed.protocol !== "https:") {
        throw new HttpsError("invalid-argument", "Callback URL must use HTTPS.");
    }
    const allowedHosts = getAllowedCallbackHosts(location, projectId);
    if (!allowedHosts.has(hostname)) {
        throw new HttpsError("invalid-argument", `Callback URL origin is not allowlisted: ${hostname}`);
    }
    return parsed.toString();
}

function extractVerifiedCurrency(statusData = {}) {
    return String(
        firstNonEmpty(
            statusData?.CurrencyIso,
            statusData?.DisplayCurrencyIso,
            statusData?.Currency,
            statusData?.InvoiceTransactions?.[0]?.Currency
        ) || ""
    ).trim().toUpperCase();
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
        const isSuperAdmin = [
            "super_admin", "superadmin", "dev_admin", "devadmin",
            "developer", "developer_admin", "owner", "master",
        ].includes(role);
        if (!staff || !isActiveStaff(staff.data || {}) || !isSuperAdmin) {
            throw new HttpsError("permission-denied", `Super admin permission is required for ${action}.`);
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
        const defaultUrl = environment === "sandbox" ? "https://apitest.myfatoorah.com" : "https://api-qa.myfatoorah.com";
        const validatedBaseUrl = validateMyFatoorahBaseUrl(baseUrl || defaultUrl, environment);
        const currency = firstNonEmpty(payload.currency) ? String(payload.currency).trim().toUpperCase() : "";

        const updates = {
            environment,
            baseUrl: validatedBaseUrl,
            updatedAt: FieldValue.serverTimestamp(),
            updatedByUid: request.auth.uid,
        };
        if (apiKey && !apiKey.includes("•")) updates.apiKey = apiKey;
        if (webhookSecret && !webhookSecret.includes("•")) updates.webhookSecret = webhookSecret;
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

    exports.testMyFatoorahConnection = onCall({ region: GCP_LOCATION, maxInstances: 5, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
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
        let expectedCurrency = String(cfg.currency || "QAR").trim().toUpperCase() || "QAR";
        const orderId = firstNonEmpty(request.data?.orderId);
        if (orderId) {
            const cleanOrderId = String(orderId).trim();
            if (cleanOrderId.includes("/") || cleanOrderId.includes("\\")) {
                throw new HttpsError("invalid-argument", "Invalid orderId.");
            }
            const orderSnap = await db.collection("Orders").doc(cleanOrderId).get();
            if (orderSnap.exists) {
                const orderData = orderSnap.data() || {};
                if (orderData.currency) {
                    expectedCurrency = String(orderData.currency).trim().toUpperCase();
                }
            }
        }
        const requestedCurrency = firstNonEmpty(request.data?.currencyIso)
            ? String(request.data.currencyIso).trim().toUpperCase()
            : expectedCurrency;
        if (requestedCurrency !== expectedCurrency) {
            throw new HttpsError("invalid-argument", `Currency ${requestedCurrency} does not match expected currency ${expectedCurrency}.`);
        }
        const data = await myFatoorahRequest("/v2/InitiatePayment", {
            InvoiceAmount: invoiceAmount,
            CurrencyIso: expectedCurrency,
        });

        return { paymentMethods: data.PaymentMethods || [] };
    });

    exports.customerMyFatoorahExecutePayment = onCall({ region: GCP_LOCATION, maxInstances: 5, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
        if (!request.auth) throw new HttpsError("unauthenticated", "Authentication required.");

        const orderId = String(request.data?.orderId || request.data?.customerReference || "").trim();
        if (!orderId || orderId.includes("/") || orderId.includes("\\")) {
            throw new HttpsError("invalid-argument", "Order ID is required.");
        }

        const orderRef = db.collection("Orders").doc(orderId);
        const orderSnap = await orderRef.get();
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

        const projectId = context.GCP_PROJECT_ID || process.env.GCLOUD_PROJECT || "mddprod-2954f";
        const callbackUrl = validateCallbackUrl(firstNonEmpty(request.data?.callbackUrl), HttpsError, GCP_LOCATION, projectId);
        const errorUrl = validateCallbackUrl(firstNonEmpty(request.data?.errorUrl), HttpsError, GCP_LOCATION, projectId);

        // Reuse existing active invoice when still pending to prevent duplicate invoices.
        const existingInvoiceId = firstNonEmpty(orderData.activeMyFatoorahInvoiceId);
        if (existingInvoiceId) {
            try {
                const existingStatus = await myFatoorahRequest("/v2/GetPaymentStatus", {
                    Key: String(existingInvoiceId),
                    KeyType: "InvoiceId",
                });
                const st = String(existingStatus?.InvoiceStatus || "").trim().toLowerCase();
                if (st === "paid" || st === "captured") {
                    throw new HttpsError("already-exists", "An active invoice for this order has already been paid.");
                }
                if (st === "pending" && orderData.activeMyFatoorahPaymentUrl) {
                    return {
                        isSuccess: true,
                        reused: true,
                        paymentUrl: orderData.activeMyFatoorahPaymentUrl,
                        invoiceId: existingInvoiceId,
                        invoiceValue: serverOrderTotal,
                    };
                }
            } catch (err) {
                if (err instanceof HttpsError && err.code === "already-exists") throw err;
                logger.warn(`[customerMyFatoorahExecutePayment] Could not verify existing invoice ${existingInvoiceId}:`, err?.message || err);
            }
        }

        const cfg = await loadMyFatoorahConfig();
        const orderCurrency = String(firstNonEmpty(orderData.currency, cfg.currency, "QAR")).trim().toUpperCase();
        const data = await myFatoorahRequest("/v2/ExecutePayment", {
            PaymentMethodId: paymentMethodId,
            InvoiceValue: serverOrderTotal,
            DisplayCurrencyIso: orderCurrency,
            CustomerName: firstNonEmpty(request.data?.customerName, orderData.customerName, "Customer"),
            CustomerEmail: firstNonEmpty(request.data?.customerEmail, orderData.customerEmail),
            CustomerMobile: firstNonEmpty(request.data?.customerMobile, orderData.customerPhone),
            CustomerReference: orderId,
            ...(callbackUrl ? { CallBackUrl: callbackUrl } : {}),
            ...(errorUrl ? { ErrorUrl: errorUrl } : {}),
            Language: firstNonEmpty(request.data?.language, "EN"),
        });

        const newInvoiceId = firstNonEmpty(data.InvoiceId, data.InvoiceID);
        if (newInvoiceId) {
            await orderRef.set({
                activeMyFatoorahInvoiceId: String(newInvoiceId),
                ...(data.PaymentURL ? { activeMyFatoorahPaymentUrl: String(data.PaymentURL) } : {}),
                activeMyFatoorahInvoiceCreatedAt: FieldValue.serverTimestamp(),
            }, { merge: true });
        }

        return {
            isSuccess: true,
            paymentUrl: data.PaymentURL,
            invoiceId: newInvoiceId,
            invoiceValue: serverOrderTotal,
        };
    });

    exports.customerMyFatoorahGetPaymentStatus = onCall({ region: GCP_LOCATION, maxInstances: 5, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
        if (!request.auth) throw new HttpsError("unauthenticated", "Authentication required.");

        const paymentId = firstNonEmpty(request.data?.paymentId);
        if (!paymentId) throw new HttpsError("invalid-argument", "Payment id is required.");

        const keyType = firstNonEmpty(request.data?.keyType, "PaymentId");

        const staff = typeof loadCallableStaffData === "function"
            ? await loadCallableStaffData(request.auth).catch(() => null)
            : null;
        const isStaff = Boolean(staff && isActiveStaff(staff.data || {}));

        const data = await myFatoorahRequest("/v2/GetPaymentStatus", {
            Key: paymentId,
            KeyType: keyType,
        });

        if (!isStaff) {
            const ref = String(firstNonEmpty(data.CustomerReference) || "").trim();
            if (!ref || ref.startsWith("wallet_topup:") || ref.includes("/") || ref.includes("\\")) {
                throw new HttpsError("permission-denied", "You do not have permission to view this payment status.");
            }
            const orderSnap = await db.collection("Orders").doc(ref).get();
            if (!orderSnap.exists || !orderMatchesAuthUser(orderSnap.data() || {}, request.auth)) {
                throw new HttpsError("permission-denied", "You do not have permission to view this payment status.");
            }
        }

        const result = {
            invoiceStatus: data.InvoiceStatus || "",
            invoiceValue: data.InvoiceValue || null,
            invoiceId: data.InvoiceId || data.InvoiceID || null,
        };
        if (isStaff) {
            result.raw = data;
        }
        return result;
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
                    const statusLabel = escapeHtml(statusData.InvoiceStatus || "Pending");
                    return res.status(200).send(
                        `<html><body style="font-family:sans-serif;text-align:center;padding:40px">` +
                        `<h2>${ok ? "Wallet Top-Up Confirmed" : "Payment Status: " + statusLabel}</h2>` +
                        `<p>${ok ? "Your Qore Delivery Wallet has been credited. You may close this tab." : "Please return to the Admin dashboard to verify."}</p>` +
                        `<script>try{if(window.opener)window.opener.focus();}catch(e){}</script></body></html>`
                    );
                }
                const statusLabel = escapeHtml(statusData.InvoiceStatus || "Received");
                return res.status(200).send(
                    `<html><body style="font-family:sans-serif;text-align:center;padding:40px"><h2>Payment Status: ${statusLabel}</h2><p>You may close this tab.</p></body></html>`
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
            if (orderId && String(orderId).startsWith("wallet_topup:") && verifiedInvoiceId) {
                const topupResult = await creditCompanyWalletTopUp({
                    db,
                    FieldValue,
                    logger,
                    invoiceId: verifiedInvoiceId,
                    statusData,
                });
                if (!topupResult || topupResult.success !== true) {
                    const status = String(topupResult?.status || "Unknown");
                    const terminalStatuses = new Set([
                        "MissingInvoiceId",
                        "NotFound",
                        "AmountMismatch",
                        "CurrencyMismatch",
                        "ReferenceMismatch",
                        "InvalidExpectedAmount",
                        "Failed",
                        "Pending",
                    ]);
                    logger.error("[myFatoorahWebhook] Company wallet top-up credit failed", {
                        invoiceId: String(verifiedInvoiceId),
                        orderId: String(orderId),
                        status,
                        message: topupResult?.message || "",
                    });
                    if (new Set(["AmountMismatch", "CurrencyMismatch", "ReferenceMismatch", "InvalidExpectedAmount"]).has(status)) {
                        try {
                            await db.collection("audit_logs").add({
                                action: "company_wallet_topup_webhook_error",
                                invoiceId: String(verifiedInvoiceId),
                                customerReference: String(orderId),
                                status,
                                message: String(topupResult?.message || ""),
                                createdAt: FieldValue.serverTimestamp(),
                            });
                        } catch (auditErr) {
                            logger.warn("[myFatoorahWebhook] Failed to write audit log:", auditErr?.message || auditErr);
                        }
                    }
                    if (!terminalStatuses.has(status) && topupResult?.retryable !== false) {
                        return res.status(500).send("Retryable wallet credit failure");
                    }
                }
                return res.status(200).send("OK");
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
            const paidCurrency = extractVerifiedCurrency(statusData);
            const cfg = await loadMyFatoorahConfig();
            const deterministicPaymentDocId = `myfatoorah_${verifiedPaymentId}`;

            await db.runTransaction(async (transaction) => {
                const paymentLedgerRef = db.collection("processed_payment_ids").doc(deterministicPaymentDocId);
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

                const expectedCurrency = String(firstNonEmpty(orderData.currency, cfg.currency, "QAR") || "QAR").trim().toUpperCase();
                if (expectedCurrency && (!paidCurrency || paidCurrency !== expectedCurrency)) {
                    logger.error(`[myFatoorahWebhook] Currency mismatch for ${orderId}: paid=${paidCurrency || "MISSING"}, expected=${expectedCurrency}`);
                    return;
                }

                const expectedOrderTotal = posPaymentMoney(
                    firstNonEmpty(orderData.totalAmount, orderData.grandTotal, orderData.total, orderData.amount)
                );
                if (expectedOrderTotal > 0 && paidAmount + 0.01 < expectedOrderTotal) {
                    logger.error(`[myFatoorahWebhook] Paid amount mismatch for ${orderId}: paid=${paidAmount}, expected=${expectedOrderTotal}`);
                    return;
                }

                const isOverpaid = expectedOrderTotal > 0 && paidAmount > expectedOrderTotal + 0.01;
                const overpaidAmount = isOverpaid ? posPaymentMoney(paidAmount - expectedOrderTotal) : 0;

                if (orderData.status !== "pending_payment") {
                    const existingTxId = String(orderData.paymentProviderTransactionId || "").trim();
                    const existingPayments = Array.isArray(orderData.payments) ? orderData.payments : [];
                    const samePaymentRecorded = (existingTxId && existingTxId === verifiedPaymentId) ||
                        existingPayments.some((p) => String(p?.paymentId || "") === deterministicPaymentDocId);
                    if (!samePaymentRecorded) {
                        const alertMsg = `Duplicate MyFatoorah payment ${verifiedPaymentId} (${paidAmount} ${paidCurrency}) received for order ${orderId} already in status "${orderData.status}". Manual refund review required.`;
                        logger.error(`[myFatoorahWebhook] ${alertMsg}`);
                        transaction.set(paymentLedgerRef, {
                            provider: "myfatoorah",
                            paymentId: verifiedPaymentId,
                            invoiceId: verifiedInvoiceId ? String(verifiedInvoiceId) : null,
                            orderId,
                            amount: paidAmount,
                            currency: paidCurrency,
                            status: "duplicate_paid_needs_refund",
                            createdAt: FieldValue.serverTimestamp(),
                        });
                        const auditRef = db.collection("audit_logs").doc(`mf_dup_${deterministicPaymentDocId}`);
                        transaction.set(auditRef, {
                            action: "myfatoorah_duplicate_paid_refund_required",
                            orderId,
                            paymentId: verifiedPaymentId,
                            invoiceId: verifiedInvoiceId ? String(verifiedInvoiceId) : null,
                            existingPaymentId: existingTxId || null,
                            orderStatus: orderData.status || "",
                            amount: paidAmount,
                            currency: paidCurrency,
                            createdAt: FieldValue.serverTimestamp(),
                        });
                        const notifRef = db.collection("app_notifications").doc(`mf_dup_${deterministicPaymentDocId}`);
                        transaction.set(notifRef, {
                            type: "myfatoorah_duplicate_paid",
                            severity: "critical",
                            title: "Duplicate Online Payment — Refund Required",
                            message: alertMsg,
                            orderId,
                            branchId: String(orderData.branchId || ""),
                            read: false,
                            createdAt: FieldValue.serverTimestamp(),
                        });
                    } else {
                        logger.log(`[myFatoorahWebhook] Order ${orderId} already transitioned to ${orderData.status} with payment ${verifiedPaymentId}. Ignoring.`);
                    }
                    return;
                }

                if (isOverpaid) {
                    logger.warn(`[myFatoorahWebhook] Overpayment for order ${orderId}: paid=${paidAmount}, expected=${expectedOrderTotal}, diff=${overpaidAmount}`);
                    const overpayAuditRef = db.collection("audit_logs").doc(`mf_overpay_${deterministicPaymentDocId}`);
                    transaction.set(overpayAuditRef, {
                        action: "myfatoorah_overpayment_detected",
                        orderId,
                        paymentId: verifiedPaymentId,
                        invoiceId: verifiedInvoiceId ? String(verifiedInvoiceId) : null,
                        paidAmount,
                        expectedOrderTotal,
                        overpaidAmount,
                        currency: paidCurrency,
                        createdAt: FieldValue.serverTimestamp(),
                    });
                }

                const existingPayments = Array.isArray(orderData.payments) ? orderData.payments : [];
                const alreadyHasEntry = existingPayments.some((p) => String(p?.paymentId || "") === deterministicPaymentDocId);
                const paymentEntry = {
                    paymentId: deterministicPaymentDocId,
                    method: "myfatoorah",
                    provider: "myfatoorah",
                    transactionId: verifiedPaymentId,
                    invoiceId: verifiedInvoiceId ? String(verifiedInvoiceId) : null,
                    amount: paidAmount,
                    currency: paidCurrency,
                    status: "paid",
                    recordedAt: new Date().toISOString(),
                };
                const nextPayments = alreadyHasEntry ? existingPayments : [...existingPayments, paymentEntry];

                transaction.set(paymentLedgerRef, {
                    provider: "myfatoorah",
                    paymentId: verifiedPaymentId,
                    invoiceId: verifiedInvoiceId ? String(verifiedInvoiceId) : null,
                    orderId,
                    amount: paidAmount,
                    currency: paidCurrency,
                    overpaid: isOverpaid,
                    ...(isOverpaid ? { overpaidAmount } : {}),
                    createdAt: FieldValue.serverTimestamp(),
                });

                transaction.update(orderRef, {
                    status: "pending",
                    isPaid: true,
                    paymentStatus: "paid",
                    paidAmount,
                    amountPaid: paidAmount,
                    collectedAmount: paidAmount,
                    receivedAmount: paidAmount,
                    balanceDue: 0,
                    paidAt: FieldValue.serverTimestamp(),
                    payments: nextPayments,
                    overpaid: isOverpaid,
                    ...(isOverpaid ? { overpaidAmount } : {}),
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
