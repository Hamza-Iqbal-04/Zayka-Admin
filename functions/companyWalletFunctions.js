"use strict";

const { myFatoorahRequest, loadMyFatoorahConfig } = require("./integrations/myFatoorahClient");

const COMPANY_WALLETS = "company_wallets";
const WALLET_TOPUPS = "wallet_topups";
const COMPANY_WALLET_TRANSACTIONS = "company_wallet_transactions";

function cleanStr(value) {
    return value === undefined || value === null ? "" : String(value).trim();
}

function roundMoney(value) {
    const n = typeof value === "number" ? value : Number(value);
    return Number.isFinite(n) ? Math.round(n * 100) / 100 : 0;
}

function walletDocId(branchId) {
    const bId = cleanStr(branchId);
    if (!bId) throw new Error("branchId is required");
    return `branch_wallet_${bId}`;
}

function isPaidMyFatoorahStatus(status) {
    const s = cleanStr(status).toLowerCase();
    return s === "paid" || s === "captured" || s === "success";
}

function isFailedMyFatoorahStatus(status) {
    const s = cleanStr(status).toLowerCase();
    return s === "failed" || s === "expired" || s === "canceled" || s === "cancelled";
}

function isCompanyWalletBillingEnabledForBranch(integrationConfig = {}, branchId = "") {
    const bId = cleanStr(branchId);
    const overrides = integrationConfig.branchWalletBillingEnabled &&
        typeof integrationConfig.branchWalletBillingEnabled === "object"
        ? integrationConfig.branchWalletBillingEnabled
        : {};
    if (bId && typeof overrides[bId] === "boolean") {
        return overrides[bId];
    }
    return integrationConfig.walletBillingEnabled !== false;
}

function resolveRafeeqDeliveryFee(aggregatorConfig = {}, integrationConfig = {}, branchId = "") {
    const bId = cleanStr(branchId);
    const branchFees = integrationConfig.branchDeliveryFees &&
        typeof integrationConfig.branchDeliveryFees === "object"
        ? integrationConfig.branchDeliveryFees
        : {};
    if (bId && branchFees[bId] !== undefined && branchFees[bId] !== null) {
        const fee = roundMoney(branchFees[bId]);
        if (fee > 0) return fee;
    }
    const configFee = roundMoney(integrationConfig.deliveryFeeAmount);
    if (configFee > 0) return configFee;

    const branchRates = aggregatorConfig?.branchRates && typeof aggregatorConfig.branchRates === "object"
        ? aggregatorConfig.branchRates
        : {};
    if (bId && branchRates[bId]?.riderRatePerDelivery !== undefined) {
        const branchRate = roundMoney(branchRates[bId].riderRatePerDelivery);
        if (branchRate > 0) return branchRate;
    }
    const globalRate = roundMoney(aggregatorConfig?.riderRatePerDelivery);
    return globalRate > 0 ? globalRate : 0;
}

function serializeTimestamp(ts) {
    if (!ts) return null;
    if (typeof ts.toDate === "function") return ts.toDate().toISOString();
    if (ts instanceof Date) return ts.toISOString();
    return ts;
}

function formatTransactionRow(id, data = {}) {
    return {
        id,
        type: cleanStr(data.type) || "unknown",
        amount: roundMoney(data.amount),
        balanceAfter: roundMoney(data.balanceAfter),
        referenceId: cleanStr(data.referenceId),
        description: cleanStr(data.description),
        timestamp: serializeTimestamp(data.timestamp),
    };
}

/**
 * Idempotently credits a pending wallet_topups/{invoiceId} document inside a transaction.
 */
async function creditCompanyWalletTopUp({ db, FieldValue, logger, invoiceId, statusData }) {
    const invId = cleanStr(invoiceId || statusData?.InvoiceId || statusData?.InvoiceID);
    if (!invId) {
        return { success: false, status: "MissingInvoiceId", message: "Invoice ID is required." };
    }

    const verifiedStatus = cleanStr(statusData?.InvoiceStatus);
    if (!isPaidMyFatoorahStatus(verifiedStatus)) {
        if (isFailedMyFatoorahStatus(verifiedStatus)) {
            await db.collection(WALLET_TOPUPS).doc(invId).set({
                status: "failed",
                gatewayStatus: verifiedStatus,
                updatedAt: FieldValue.serverTimestamp(),
            }, { merge: true });
            return {
                success: false,
                status: "Failed",
                message: `Payment ${verifiedStatus.toLowerCase()}.`,
            };
        }
        return {
            success: false,
            status: verifiedStatus || "Pending",
            message: "Payment not yet confirmed.",
        };
    }

    const paidAmount = roundMoney(statusData?.InvoiceValue);

    return db.runTransaction(async (tx) => {
        const topupRef = db.collection(WALLET_TOPUPS).doc(invId);
        const topupSnap = await tx.get(topupRef);
        if (!topupSnap.exists) {
            return { success: false, status: "NotFound", message: "Top-up invoice record not found." };
        }
        const topup = topupSnap.data() || {};
        if (topup.status === "completed") {
            return {
                success: true,
                alreadyCredited: true,
                invoiceId: invId,
                branchId: cleanStr(topup.branchId),
                amount: roundMoney(topup.amount),
            };
        }

        const expectedAmount = roundMoney(topup.amount);
        if (expectedAmount > 0 && paidAmount + 0.01 < expectedAmount) {
            logger.error(`[CompanyWallet] Underpaid top-up ${invId}: paid=${paidAmount}, expected=${expectedAmount}`);
            return {
                success: false,
                status: "AmountMismatch",
                message: "Verified payment amount is less than invoice amount.",
            };
        }

        const branchId = cleanStr(topup.branchId);
        const wId = cleanStr(topup.walletId) || walletDocId(branchId);
        const walletRef = db.collection(COMPANY_WALLETS).doc(wId);
        const txLedgerRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`topup_${invId}`);

        const [walletSnap, ledgerSnap] = await Promise.all([
            tx.get(walletRef),
            tx.get(txLedgerRef),
        ]);

        if (ledgerSnap.exists) {
            tx.update(topupRef, {
                status: "completed",
                completedAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });
            return {
                success: true,
                alreadyCredited: true,
                invoiceId: invId,
                branchId,
                amount: expectedAmount,
            };
        }

        const currentBalance = walletSnap.exists ? roundMoney(walletSnap.data()?.balance) : 0;
        const creditAmount = expectedAmount > 0 ? expectedAmount : paidAmount;
        const nextBalance = roundMoney(currentBalance + creditAmount);
        const currency = cleanStr(topup.currency || walletSnap.data()?.currency || "QAR") || "QAR";

        tx.set(walletRef, {
            branchId,
            balance: nextBalance,
            currency,
            updatedAt: FieldValue.serverTimestamp(),
            ...(walletSnap.exists ? {} : { createdAt: FieldValue.serverTimestamp() }),
        }, { merge: true });

        tx.set(txLedgerRef, {
            walletId: wId,
            branchId,
            type: "credit",
            amount: creditAmount,
            balanceAfter: nextBalance,
            referenceId: invId,
            description: `Wallet top-up via MyFatoorah (#${invId})`,
            timestamp: FieldValue.serverTimestamp(),
        });

        tx.set(topupRef, {
            status: "completed",
            gatewayStatus: verifiedStatus,
            paidAmount,
            completedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
        }, { merge: true });

        return {
            success: true,
            alreadyCredited: false,
            invoiceId: invId,
            branchId,
            amount: creditAmount,
            balanceAfter: nextBalance,
        };
    });
}

/**
 * Idempotently deducts per-dispatch delivery fee from a branch wallet after Rafeeq accepts an order.
 */
async function deductDeliveryFeeForDispatch({
    db,
    FieldValue,
    logger,
    branchId,
    orderId,
    feeAmount,
    description = "",
}) {
    const cleanBranch = cleanStr(branchId);
    const cleanOrder = cleanStr(orderId);
    const amount = roundMoney(feeAmount);
    if (!cleanBranch || !cleanOrder || amount <= 0) {
        return { deducted: false, reason: "zero_or_missing_params" };
    }

    const wId = walletDocId(cleanBranch);
    const walletRef = db.collection(COMPANY_WALLETS).doc(wId);
    const ledgerRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`debit_rafeeq_${cleanOrder}`);

    return db.runTransaction(async (tx) => {
        const [walletSnap, ledgerSnap] = await Promise.all([
            tx.get(walletRef),
            tx.get(ledgerRef),
        ]);
        if (ledgerSnap.exists) {
            return { deducted: false, alreadyDeducted: true, amount };
        }
        const currentBalance = walletSnap.exists ? roundMoney(walletSnap.data()?.balance) : 0;
        const nextBalance = roundMoney(currentBalance - amount);
        const currency = cleanStr(walletSnap.data()?.currency || "QAR") || "QAR";

        tx.set(walletRef, {
            branchId: cleanBranch,
            balance: nextBalance,
            currency,
            updatedAt: FieldValue.serverTimestamp(),
            ...(walletSnap.exists ? {} : { createdAt: FieldValue.serverTimestamp() }),
        }, { merge: true });

        tx.set(ledgerRef, {
            walletId: wId,
            branchId: cleanBranch,
            type: "debit",
            amount,
            balanceAfter: nextBalance,
            referenceId: cleanOrder,
            description: cleanStr(description) || `Rafeeq dispatch fee for order ${cleanOrder}`,
            timestamp: FieldValue.serverTimestamp(),
        });

        logger?.info?.(`[CompanyWallet] Debited ${amount} ${currency} from ${wId} for order ${cleanOrder} (new balance: ${nextBalance})`);
        return { deducted: true, amount, balanceAfter: nextBalance };
    });
}

/**
 * Idempotently refunds a previously debited dispatch fee if a delivery is cancelled before pickup.
 */
async function creditRefundForCancelledDispatch({
    db,
    FieldValue,
    logger,
    branchId,
    orderId,
    reason = "",
}) {
    const cleanBranch = cleanStr(branchId);
    const cleanOrder = cleanStr(orderId);
    if (!cleanBranch || !cleanOrder) return { refunded: false, reason: "missing_params" };

    const wId = walletDocId(cleanBranch);
    const walletRef = db.collection(COMPANY_WALLETS).doc(wId);
    const debitRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`debit_rafeeq_${cleanOrder}`);
    const refundRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`refund_rafeeq_${cleanOrder}`);

    return db.runTransaction(async (tx) => {
        const [debitSnap, refundSnap, walletSnap] = await Promise.all([
            tx.get(debitRef),
            tx.get(refundRef),
            tx.get(walletRef),
        ]);
        if (!debitSnap.exists || refundSnap.exists) {
            return { refunded: false, reason: refundSnap.exists ? "already_refunded" : "no_debit_found" };
        }
        const amount = roundMoney(debitSnap.data()?.amount);
        if (amount <= 0) return { refunded: false, reason: "zero_debit" };

        const currentBalance = walletSnap.exists ? roundMoney(walletSnap.data()?.balance) : 0;
        const nextBalance = roundMoney(currentBalance + amount);
        const currency = cleanStr(walletSnap.data()?.currency || "QAR") || "QAR";

        tx.set(walletRef, {
            branchId: cleanBranch,
            balance: nextBalance,
            currency,
            updatedAt: FieldValue.serverTimestamp(),
        }, { merge: true });

        tx.set(refundRef, {
            walletId: wId,
            branchId: cleanBranch,
            type: "credit",
            amount,
            balanceAfter: nextBalance,
            referenceId: cleanOrder,
            description: cleanStr(reason) || `Refund for cancelled Rafeeq delivery (${cleanOrder})`,
            timestamp: FieldValue.serverTimestamp(),
        });

        logger?.info?.(`[CompanyWallet] Refunded ${amount} ${currency} to ${wId} for cancelled order ${cleanOrder}`);
        return { refunded: true, amount, balanceAfter: nextBalance };
    });
}

function registerCompanyWalletFunctions(exports, deps) {
    const {
        onCall,
        HttpsError,
        logger,
        GCP_LOCATION,
        GCP_PROJECT_ID,
        db,
        FieldValue,
        loadCallableStaffData,
        normalizeStaffRole,
    } = deps;

    const runtimeOptions = Object.freeze({
        region: GCP_LOCATION || "us-central1",
        maxInstances: 5,
    });

    async function assertBranchWalletAccess(request, branchId, action) {
        if (!request.auth) {
            throw new HttpsError("unauthenticated", "Authentication required.");
        }
        const cleanBranch = cleanStr(branchId);
        if (!cleanBranch) {
            throw new HttpsError("invalid-argument", "branchId is required.");
        }
        const staff = await loadCallableStaffData(request.auth);
        const staffData = staff?.data || {};
        if (!staff || staffData.isActive === false || String(staffData.status || "active").toLowerCase() === "inactive") {
            throw new HttpsError("permission-denied", `Active staff access is required for ${action}.`);
        }
        const role = normalizeStaffRole(staffData.role || staffData.staffType || "");
        const isSuper = ["super_admin", "superadmin", "dev_admin"].includes(role);
        if (!isSuper) {
            const branches = Array.isArray(staffData.branchIds)
                ? staffData.branchIds.map(String)
                : (staffData.branchId ? [String(staffData.branchId)] : []);
            const hasBranch = branches.includes("*") || branches.includes("all") || branches.includes(cleanBranch);
            const isAdminRole = ["branch_admin", "admin", "manager"].includes(role) ||
                staffData.permissions?.canManageWallet === true ||
                staffData.permissions?.canManageSettings === true;
            if (!hasBranch || !isAdminRole) {
                throw new HttpsError("permission-denied", `You do not have wallet permission for branch ${cleanBranch}.`);
            }
        }
        return {
            branchId: cleanBranch,
            walletId: walletDocId(cleanBranch),
            staff,
            email: cleanStr(staffData.email || request.auth.token?.email || request.auth.uid),
        };
    }

    exports.getCompanyWalletBalance = onCall(runtimeOptions, async (request) => {
        const { branchId, walletId } = await assertBranchWalletAccess(
            request,
            request.data?.branchId,
            "getCompanyWalletBalance"
        );
        const snap = await db.collection(COMPANY_WALLETS).doc(walletId).get();
        if (!snap.exists) {
            return { branchId, balance: 0, currency: "QAR" };
        }
        const data = snap.data() || {};
        return {
            branchId,
            balance: roundMoney(data.balance),
            currency: cleanStr(data.currency || "QAR") || "QAR",
        };
    });

    exports.getCompanyWalletTransactions = onCall(runtimeOptions, async (request) => {
        const { walletId } = await assertBranchWalletAccess(
            request,
            request.data?.branchId,
            "getCompanyWalletTransactions"
        );
        const rawLimit = Number(request.data?.limit || 50);
        const limit = Number.isFinite(rawLimit) ? Math.min(Math.max(Math.trunc(rawLimit), 1), 200) : 50;

        const snap = await db.collection(COMPANY_WALLET_TRANSACTIONS)
            .where("walletId", "==", walletId)
            .orderBy("timestamp", "desc")
            .limit(limit)
            .get();

        return snap.docs.map((doc) => formatTransactionRow(doc.id, doc.data() || {}));
    });

    exports.initiateWalletTopUp = onCall(runtimeOptions, async (request) => {
        const { branchId, walletId, email } = await assertBranchWalletAccess(
            request,
            request.data?.branchId,
            "initiateWalletTopUp"
        );
        const amount = roundMoney(request.data?.amount);
        if (!Number.isFinite(amount) || amount < 1 || amount > 50000) {
            throw new HttpsError("invalid-argument", "Top-up amount must be between 1 and 50,000 QAR.");
        }

        const cfg = await loadMyFatoorahConfig();
        const projectId = cleanStr(GCP_PROJECT_ID || process.env.GCLOUD_PROJECT || "mddprod-2954f");
        const location = cleanStr(GCP_LOCATION || "us-central1");
        const callbackBase = cleanStr(process.env.COMPANY_WALLET_CALLBACK_URL) ||
            `https://${location}-${projectId}.cloudfunctions.net/myFatoorahWebhook`;
        const customerReference = `wallet_topup:${branchId}:${Date.now()}`;

        const responseData = await myFatoorahRequest("/v2/SendPayment", {
            CustomerName: cleanStr(request.auth.token?.name || email || `Branch ${branchId}`),
            NotificationOption: "LNK",
            InvoiceValue: amount,
            DisplayCurrencyIso: cfg.currency || "QAR",
            CustomerReference: customerReference,
            CallBackUrl: callbackBase,
            ErrorUrl: callbackBase,
            Language: "EN",
        });

        const invoiceId = cleanStr(responseData.InvoiceId || responseData.InvoiceID);
        const paymentUrl = cleanStr(responseData.InvoiceURL || responseData.PaymentURL);
        if (!invoiceId || !paymentUrl) {
            throw new HttpsError("failed-precondition", "MyFatoorah did not return an invoice URL.");
        }

        await db.collection(WALLET_TOPUPS).doc(invoiceId).set({
            invoiceId,
            branchId,
            walletId,
            amount,
            currency: cfg.currency || "QAR",
            status: "pending",
            paymentUrl,
            customerReference,
            createdBy: email,
            createdByUid: request.auth.uid,
            createdAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
        });

        return {
            invoiceId,
            paymentUrl,
        };
    });

    exports.verifyAndCreditWallet = onCall(runtimeOptions, async (request) => {
        if (!request.auth) {
            throw new HttpsError("unauthenticated", "Authentication required.");
        }
        const invoiceId = cleanStr(request.data?.invoiceId);
        if (!invoiceId) {
            throw new HttpsError("invalid-argument", "invoiceId is required.");
        }

        const topupSnap = await db.collection(WALLET_TOPUPS).doc(invoiceId).get();
        if (!topupSnap.exists) {
            throw new HttpsError("not-found", "Top-up invoice was not found.");
        }
        const topup = topupSnap.data() || {};
        await assertBranchWalletAccess(request, topup.branchId, "verifyAndCreditWallet");

        if (topup.status === "completed") {
            return {
                success: true,
                alreadyCredited: true,
                invoiceId,
                branchId: cleanStr(topup.branchId),
                amount: roundMoney(topup.amount),
            };
        }

        const statusData = await myFatoorahRequest("/v2/GetPaymentStatus", {
            Key: invoiceId,
            KeyType: "InvoiceId",
        });

        return creditCompanyWalletTopUp({
            db,
            FieldValue,
            logger,
            invoiceId,
            statusData,
        });
    });
}

module.exports = {
    registerCompanyWalletFunctions,
    isCompanyWalletBillingEnabledForBranch,
    resolveRafeeqDeliveryFee,
    creditCompanyWalletTopUp,
    deductDeliveryFeeForDispatch,
    creditRefundForCancelledDispatch,
    __private: {
        roundMoney,
        walletDocId,
        isPaidMyFatoorahStatus,
        isFailedMyFatoorahStatus,
        isCompanyWalletBillingEnabledForBranch,
        resolveRafeeqDeliveryFee,
        formatTransactionRow,
    },
};
