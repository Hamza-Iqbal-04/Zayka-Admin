"use strict";

const { myFatoorahRequest, loadMyFatoorahConfig } = require("./integrations/myFatoorahClient");
const { isActiveStaff } = require("./posRoleAccess");
const { normalizeServerFeatureMap, serverFunctionAllows } = require("./featureGate");

const COMPANY_WALLETS = "company_wallets";
const WALLET_TOPUPS = "wallet_topups";
const COMPANY_WALLET_TRANSACTIONS = "company_wallet_transactions";
const PROCESSED_PAYMENT_IDS = "processed_payment_ids";

function cleanStr(value) {
    return value === undefined || value === null ? "" : String(value).trim();
}

function roundMoney(value) {
    const n = typeof value === "number" ? value : Number(value);
    return Number.isFinite(n) ? Math.round(n * 100) / 100 : 0;
}

function isSafeDocId(value) {
    const s = cleanStr(value);
    if (!s || s === "." || s === "..") return false;
    return !s.includes("/") && !s.includes("\\");
}

function assertSafeDocId(value, label = "id") {
    const s = cleanStr(value);
    if (!isSafeDocId(s)) {
        throw new Error(`Invalid ${label}`);
    }
    return s;
}

function walletDocId(branchId) {
    const bId = assertSafeDocId(branchId, "branchId");
    return `branch_wallet_${bId}`;
}

function toMillis(value) {
    if (!value) return 0;
    if (value instanceof Date) return value.getTime();
    if (typeof value.toDate === "function") return value.toDate().getTime();
    if (typeof value === "number") return value;
    if (typeof value === "string") {
        const parsed = Date.parse(value);
        return Number.isFinite(parsed) ? parsed : 0;
    }
    return 0;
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
    if (!isSafeDocId(invId)) {
        return { success: false, status: "InvalidInvoiceId", message: "Invoice ID contains invalid characters." };
    }

    const verifiedStatus = cleanStr(statusData?.InvoiceStatus);
    if (!isPaidMyFatoorahStatus(verifiedStatus)) {
        if (isFailedMyFatoorahStatus(verifiedStatus)) {
            await db.runTransaction(async (tx) => {
                const topupRef = db.collection(WALLET_TOPUPS).doc(invId);
                const topupSnap = await tx.get(topupRef);
                if (topupSnap.exists && topupSnap.data()?.status === "completed") {
                    logger?.warn?.(`[CompanyWallet] Refusing to regress completed top-up ${invId} to failed (${verifiedStatus}).`);
                    return;
                }
                tx.set(topupRef, {
                    status: "failed",
                    gatewayStatus: verifiedStatus,
                    updatedAt: FieldValue.serverTimestamp(),
                }, { merge: true });
            });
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
    const paidCurrency = cleanStr(
        statusData?.CurrencyIso ||
        statusData?.DisplayCurrencyIso ||
        statusData?.Currency ||
        statusData?.InvoiceTransactions?.[0]?.Currency
    ).toUpperCase();
    const paidReference = cleanStr(statusData?.CustomerReference);
    const paymentId = cleanStr(
        statusData?.PaymentId ||
        statusData?.InvoiceTransactions?.[0]?.PaymentId
    );

    return db.runTransaction(async (tx) => {
        const topupRef = db.collection(WALLET_TOPUPS).doc(invId);
        const topupSnap = await tx.get(topupRef);
        if (!topupSnap.exists) {
            return { success: false, status: "NotFound", message: "Top-up invoice record not found." };
        }
        const topup = topupSnap.data() || {};
        const topupCurrency = cleanStr(topup.currency).toUpperCase();
        if (topup.status === "completed") {
            return {
                success: true,
                alreadyCredited: true,
                invoiceId: invId,
                branchId: cleanStr(topup.branchId),
                amount: roundMoney(topup.amount),
                currency: topupCurrency || paidCurrency || "QAR",
            };
        }

        const expectedAmount = roundMoney(topup.amount);
        if (expectedAmount <= 0) {
            logger?.error?.(`[CompanyWallet] Invalid expected top-up amount for ${invId}: expected=${expectedAmount}`);
            return {
                success: false,
                status: "InvalidExpectedAmount",
                message: "Top-up invoice amount must be greater than zero.",
            };
        }

        if (topupCurrency && (!paidCurrency || paidCurrency !== topupCurrency)) {
            logger?.error?.(`[CompanyWallet] Currency mismatch for top-up ${invId}: paid=${paidCurrency || "MISSING"}, expected=${topupCurrency}`);
            return {
                success: false,
                status: "CurrencyMismatch",
                message: "Verified payment currency does not match invoice currency.",
            };
        }

        const expectedReference = cleanStr(topup.customerReference);
        if (expectedReference && (!paidReference || paidReference !== expectedReference)) {
            logger?.error?.(`[CompanyWallet] CustomerReference mismatch for top-up ${invId}: got=${paidReference || "MISSING"}, expected=${expectedReference}`);
            return {
                success: false,
                status: "ReferenceMismatch",
                message: "Verified payment reference does not match invoice reference.",
            };
        }

        if (paidAmount + 0.01 < expectedAmount) {
            logger?.error?.(`[CompanyWallet] Underpaid top-up ${invId}: paid=${paidAmount}, expected=${expectedAmount}`);
            return {
                success: false,
                status: "AmountMismatch",
                message: "Verified payment amount is less than invoice amount.",
            };
        }

        const isOverpaid = paidAmount > expectedAmount + 0.01;
        const overpaidAmount = isOverpaid ? roundMoney(paidAmount - expectedAmount) : 0;
        if (isOverpaid) {
            logger?.warn?.(`[CompanyWallet] Overpaid top-up ${invId}: paid=${paidAmount}, expected=${expectedAmount}, diff=${overpaidAmount}`);
        }

        const branchId = cleanStr(topup.branchId);
        const wId = cleanStr(topup.walletId) || walletDocId(branchId);
        const walletRef = db.collection(COMPANY_WALLETS).doc(wId);
        const txLedgerRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`topup_${invId}`);
        const processedKey = `myfatoorah_${paymentId || `topup_${invId}`}`;
        const processedPaymentRef = db.collection(PROCESSED_PAYMENT_IDS).doc(processedKey);

        const [walletSnap, ledgerSnap, processedSnap] = await Promise.all([
            tx.get(walletRef),
            tx.get(txLedgerRef),
            tx.get(processedPaymentRef),
        ]);

        if (processedSnap.exists) {
            const claimedInvoiceId = cleanStr(processedSnap.data()?.invoiceId);
            const claimedOrderId = cleanStr(processedSnap.data()?.orderId);
            if ((claimedInvoiceId && claimedInvoiceId !== invId) || (claimedOrderId && claimedOrderId !== expectedReference)) {
                logger?.error?.(`[CompanyWallet] Replay blocked: ${processedKey} already claimed by invoice=${claimedInvoiceId} order=${claimedOrderId}`);
                return {
                    success: false,
                    status: "ReferenceMismatch",
                    message: "Payment ID has already been processed for another reference.",
                };
            }
        }

        if (ledgerSnap.exists || processedSnap.exists) {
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
                currency: topupCurrency || cleanStr(walletSnap.data()?.currency) || "QAR",
            };
        }

        const currentBalance = walletSnap.exists ? roundMoney(walletSnap.data()?.balance) : 0;
        const creditAmount = expectedAmount;
        const nextBalance = roundMoney(currentBalance + creditAmount);
        const currency = topupCurrency || cleanStr(walletSnap.data()?.currency) || paidCurrency || "QAR";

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
            currency,
            referenceId: invId,
            paymentId: paymentId || null,
            overpaid: isOverpaid,
            ...(isOverpaid ? { overpaidAmount, paidAmount } : {}),
            description: `Wallet top-up via MyFatoorah (#${invId})`,
            timestamp: FieldValue.serverTimestamp(),
        });

        tx.set(processedPaymentRef, {
            provider: "myfatoorah",
            kind: "company_wallet_topup",
            paymentId: paymentId || null,
            invoiceId: invId,
            orderId: expectedReference || invId,
            branchId,
            amount: paidAmount,
            creditedAmount: creditAmount,
            currency,
            overpaid: isOverpaid,
            ...(isOverpaid ? { overpaidAmount } : {}),
            createdAt: FieldValue.serverTimestamp(),
        });

        tx.set(topupRef, {
            status: "completed",
            gatewayStatus: verifiedStatus,
            paidAmount,
            paidCurrency: paidCurrency || currency,
            paymentId: paymentId || null,
            overpaid: isOverpaid,
            ...(isOverpaid ? { overpaidAmount } : {}),
            completedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
        }, { merge: true });

        return {
            success: true,
            alreadyCredited: false,
            invoiceId: invId,
            branchId,
            amount: creditAmount,
            currency,
            balanceAfter: nextBalance,
            overpaid: isOverpaid,
            ...(isOverpaid ? { overpaidAmount } : {}),
        };
    });
}

/**
 * Step 1 of atomic dispatch billing: reserves delivery fee before calling external provider.
 * Rejects overdraft cleanly if balance < amount.
 */
async function reserveDeliveryFeeForDispatch({
    db,
    FieldValue,
    logger,
    branchId,
    orderId,
    amount,
    feeAmount,
    reason = "",
    description = "",
    currency = "",
}) {
    const cleanBranch = cleanStr(branchId);
    const cleanOrder = cleanStr(orderId);
    const reserveAmount = roundMoney(amount !== undefined ? amount : feeAmount);
    if (!cleanBranch || !cleanOrder || reserveAmount <= 0) {
        return { reserved: false, reason: "zero_or_missing_params" };
    }
    if (!isSafeDocId(cleanBranch) || !isSafeDocId(cleanOrder)) {
        return { reserved: false, reason: "invalid_params" };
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
            const existing = ledgerSnap.data() || {};
            const existingStatus = cleanStr(existing.status || "reserved");
            if (existingStatus === "released") {
                return { reserved: false, alreadyReleased: true, reason: "already_released" };
            }
            return {
                reserved: true,
                alreadyReserved: true,
                status: existingStatus,
                amount: roundMoney(existing.amount),
                balanceAfter: roundMoney(existing.balanceAfter),
            };
        }

        const currentBalance = walletSnap.exists ? roundMoney(walletSnap.data()?.balance) : 0;
        const nextBalance = roundMoney(currentBalance - reserveAmount);
        if (nextBalance < 0) {
            logger?.warn?.(`[CompanyWallet] Insufficient balance for ${wId} order ${cleanOrder}: balance=${currentBalance}, required=${reserveAmount}`);
            return {
                reserved: false,
                insufficientBalance: true,
                reason: "insufficient_balance",
                balance: currentBalance,
                required: reserveAmount,
            };
        }

        const resolvedCurrency = cleanStr(currency || walletSnap.data()?.currency || "QAR") || "QAR";
        tx.set(walletRef, {
            branchId: cleanBranch,
            balance: nextBalance,
            currency: resolvedCurrency,
            updatedAt: FieldValue.serverTimestamp(),
            ...(walletSnap.exists ? {} : { createdAt: FieldValue.serverTimestamp() }),
        }, { merge: true });

        tx.set(ledgerRef, {
            walletId: wId,
            branchId: cleanBranch,
            type: "debit",
            status: "reserved",
            amount: reserveAmount,
            balanceAfter: nextBalance,
            currency: resolvedCurrency,
            referenceId: cleanOrder,
            description: cleanStr(description || reason) || `Reserved Rafeeq dispatch fee for order ${cleanOrder}`,
            reservedAt: FieldValue.serverTimestamp(),
            timestamp: FieldValue.serverTimestamp(),
        });

        logger?.info?.(`[CompanyWallet] Reserved ${reserveAmount} ${resolvedCurrency} from ${wId} for order ${cleanOrder} (new balance: ${nextBalance})`);
        return { reserved: true, amount: reserveAmount, currency: resolvedCurrency, balanceAfter: nextBalance };
    });
}

/**
 * Step 2 of atomic dispatch billing: confirms a previously reserved fee after provider accepts.
 */
async function confirmDeliveryFeeReservation({
    db,
    FieldValue,
    logger,
    branchId,
    orderId,
    externalOrderId = "",
}) {
    const cleanBranch = cleanStr(branchId);
    const cleanOrder = cleanStr(orderId);
    const cleanExternal = cleanStr(externalOrderId);
    if (!cleanBranch || !cleanOrder) {
        return { confirmed: false, reason: "missing_params" };
    }
    if (!isSafeDocId(cleanBranch) || !isSafeDocId(cleanOrder)) {
        return { confirmed: false, reason: "invalid_params" };
    }

    const ledgerRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`debit_rafeeq_${cleanOrder}`);
    return db.runTransaction(async (tx) => {
        const ledgerSnap = await tx.get(ledgerRef);
        if (!ledgerSnap.exists) {
            return { confirmed: false, reason: "no_reservation_found" };
        }
        const existing = ledgerSnap.data() || {};
        const status = cleanStr(existing.status || "reserved");
        if (status === "confirmed") {
            return {
                confirmed: true,
                alreadyConfirmed: true,
                amount: roundMoney(existing.amount),
                externalOrderId: cleanStr(existing.externalOrderId || cleanExternal),
            };
        }
        if (status === "released") {
            return { confirmed: false, reason: "reservation_already_released" };
        }

        tx.update(ledgerRef, {
            status: "confirmed",
            externalOrderId: cleanExternal || null,
            description: cleanExternal
                ? `Rafeeq dispatch fee (#${cleanExternal})`
                : (cleanStr(existing.description) || `Rafeeq dispatch fee for order ${cleanOrder}`),
            confirmedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
        });
        logger?.info?.(`[CompanyWallet] Confirmed fee reservation for order ${cleanOrder} (external: ${cleanExternal})`);
        return {
            confirmed: true,
            alreadyConfirmed: false,
            amount: roundMoney(existing.amount),
            externalOrderId: cleanExternal,
        };
    });
}

/**
 * Step 3 (rollback) of atomic dispatch billing: idempotently credits back a reserved fee
 * ONLY if reserved and not already released or confirmed.
 */
async function releaseDeliveryFeeReservation({
    db,
    FieldValue,
    logger,
    branchId,
    orderId,
    reason = "",
}) {
    const cleanBranch = cleanStr(branchId);
    const cleanOrder = cleanStr(orderId);
    if (!cleanBranch || !cleanOrder) {
        return { released: false, reason: "missing_params" };
    }
    if (!isSafeDocId(cleanBranch) || !isSafeDocId(cleanOrder)) {
        return { released: false, reason: "invalid_params" };
    }

    const wId = walletDocId(cleanBranch);
    const walletRef = db.collection(COMPANY_WALLETS).doc(wId);
    const debitRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`debit_rafeeq_${cleanOrder}`);
    const releaseRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`refund_rafeeq_fail_${cleanOrder}`);

    return db.runTransaction(async (tx) => {
        const [debitSnap, releaseSnap, walletSnap] = await Promise.all([
            tx.get(debitRef),
            tx.get(releaseRef),
            tx.get(walletRef),
        ]);
        if (!debitSnap.exists) {
            return { released: false, reason: "no_reservation_found" };
        }
        const debit = debitSnap.data() || {};
        const status = cleanStr(debit.status || "reserved");
        if (releaseSnap.exists || status === "released") {
            return { released: false, alreadyReleased: true, reason: "already_released" };
        }
        if (status === "confirmed") {
            return { released: false, reason: "already_confirmed" };
        }

        const amount = roundMoney(debit.amount);
        if (amount <= 0) return { released: false, reason: "zero_reservation" };

        const currentBalance = walletSnap.exists ? roundMoney(walletSnap.data()?.balance) : 0;
        const nextBalance = roundMoney(currentBalance + amount);
        const currency = cleanStr(debit.currency || walletSnap.data()?.currency || "QAR") || "QAR";

        tx.set(walletRef, {
            branchId: cleanBranch,
            balance: nextBalance,
            currency,
            updatedAt: FieldValue.serverTimestamp(),
        }, { merge: true });

        tx.update(debitRef, {
            status: "released",
            releaseReason: cleanStr(reason) || "dispatch_failed",
            releasedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
        });

        tx.set(releaseRef, {
            walletId: wId,
            branchId: cleanBranch,
            type: "credit",
            status: "released",
            amount,
            balanceAfter: nextBalance,
            currency,
            referenceId: cleanOrder,
            description: cleanStr(reason) || `Released failed Rafeeq dispatch fee (${cleanOrder})`,
            timestamp: FieldValue.serverTimestamp(),
        });

        logger?.info?.(`[CompanyWallet] Released reserved ${amount} ${currency} to ${wId} for order ${cleanOrder}`);
        return { released: true, amount, currency, balanceAfter: nextBalance };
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
    allowOverdraft = false,
}) {
    const cleanBranch = cleanStr(branchId);
    const cleanOrder = cleanStr(orderId);
    const amount = roundMoney(feeAmount);
    if (!cleanBranch || !cleanOrder || amount <= 0) {
        return { deducted: false, reason: "zero_or_missing_params" };
    }
    if (!isSafeDocId(cleanBranch) || !isSafeDocId(cleanOrder)) {
        return { deducted: false, reason: "invalid_params" };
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
        if (nextBalance < 0 && allowOverdraft !== true) {
            const err = new Error(`Insufficient company wallet balance (${currentBalance}) for dispatch fee (${amount}).`);
            err.code = "failed-precondition";
            err.reason = "insufficient_balance";
            throw err;
        }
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
            status: "confirmed",
            amount,
            balanceAfter: nextBalance,
            currency,
            referenceId: cleanOrder,
            description: cleanStr(description) || `Rafeeq dispatch fee for order ${cleanOrder}`,
            timestamp: FieldValue.serverTimestamp(),
        });

        logger?.info?.(`[CompanyWallet] Debited ${amount} ${currency} from ${wId} for order ${cleanOrder} (new balance: ${nextBalance})`);
        return { deducted: true, amount, currency, balanceAfter: nextBalance };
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
    if (!isSafeDocId(cleanBranch) || !isSafeDocId(cleanOrder)) {
        return { refunded: false, reason: "invalid_params" };
    }

    const wId = walletDocId(cleanBranch);
    const walletRef = db.collection(COMPANY_WALLETS).doc(wId);
    const debitRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`debit_rafeeq_${cleanOrder}`);
    const releaseRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`refund_rafeeq_fail_${cleanOrder}`);
    const refundRef = db.collection(COMPANY_WALLET_TRANSACTIONS).doc(`refund_rafeeq_${cleanOrder}`);

    return db.runTransaction(async (tx) => {
        const [debitSnap, releaseSnap, refundSnap, walletSnap] = await Promise.all([
            tx.get(debitRef),
            tx.get(releaseRef),
            tx.get(refundRef),
            tx.get(walletRef),
        ]);
        if (!debitSnap.exists) {
            return { refunded: false, reason: "no_debit_found" };
        }
        if (refundSnap.exists) {
            return { refunded: false, reason: "already_refunded" };
        }
        const debit = debitSnap.data() || {};
        const debitStatus = cleanStr(debit.status);
        if (releaseSnap.exists || debitStatus === "released") {
            return { refunded: false, reason: "already_released" };
        }
        if (debitStatus !== "confirmed") {
            return { refunded: false, reason: "reservation_not_confirmed" };
        }
        const amount = roundMoney(debit.amount);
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

/**
 * Inspects stale reserved dispatch fee rows older than maxAgeMs.
 * Confirms reservations whose linked order already has an externalOrderId.
 * Flags ambiguous reservations for manual review instead of auto-releasing them.
 */
async function sweepStuckCompanyWalletReservations({
    db,
    FieldValue,
    logger,
    maxAgeMs = 30 * 60 * 1000,
    limit = 50,
    nowMs = Date.now(),
}) {
    const snap = await db.collection(COMPANY_WALLET_TRANSACTIONS)
        .where("status", "==", "reserved")
        .limit(limit)
        .get();

    let confirmed = 0;
    let flagged = 0;
    for (const doc of snap.docs || []) {
        const data = doc.data() || {};
        const createdMs = toMillis(data.reservedAt) || toMillis(data.timestamp);
        if (!createdMs || nowMs - createdMs < maxAgeMs) continue;

        const branchId = cleanStr(data.branchId);
        const orderId = cleanStr(data.referenceId);
        if (!isSafeDocId(branchId) || !isSafeDocId(orderId)) continue;

        const orderSnap = await db.collection("Orders").doc(orderId).get().catch(() => null);
        const orderData = orderSnap?.exists ? (orderSnap.data() || {}) : {};
        const externalOrderId = cleanStr(orderData?.externalDelivery?.externalOrderId || orderData?.rafeeqOrderId);

        if (externalOrderId) {
            const res = await confirmDeliveryFeeReservation({
                db,
                FieldValue,
                logger,
                branchId,
                orderId,
                externalOrderId,
            });
            if (res?.confirmed && !res.alreadyConfirmed) confirmed++;
            continue;
        }

        if (data.needsReview === true) continue;
        await doc.ref.set({
            needsReview: true,
            reviewFlaggedAt: FieldValue.serverTimestamp(),
            reviewReason: "stale_reservation_ambiguous_dispatch",
            updatedAt: FieldValue.serverTimestamp(),
        }, { merge: true });
        logger?.warn?.(`[CompanyWallet] Flagged stale reservation ${doc.id} for manual review (order=${orderId}, branch=${branchId})`);
        await Promise.allSettled([
            db.collection("audit_logs").add({
                action: "company_wallet_stale_reservation_review",
                transactionId: doc.id,
                orderId,
                branchId,
                amount: roundMoney(data.amount),
                createdAt: FieldValue.serverTimestamp(),
            }),
            db.collection("app_notifications").add({
                type: "company_wallet_stale_reservation",
                severity: "warning",
                title: "Stale Company Wallet Reservation",
                message: `Reserved dispatch fee for order ${orderId} (branch ${branchId}) has been pending for over 30 minutes without a confirmed external order ID. Verify with Rafeeq before releasing.`,
                orderId,
                branchId,
                read: false,
                createdAt: FieldValue.serverTimestamp(),
            }),
        ]);
        flagged++;
    }
    return { confirmed, flagged };
}

function registerCompanyWalletFunctions(exports, deps) {
    const {
        onCall,
        onSchedule,
        HttpsError,
        logger,
        GCP_LOCATION,
        GCP_PROJECT_ID,
        db,
        FieldValue,
        loadCallableStaffData,
        normalizeStaffRole,
        requireServerFunctionFeature,
    } = deps;

    const runtimeOptions = Object.freeze({
        region: GCP_LOCATION || "us-central1",
        maxInstances: 5,
    });

    async function assertCompanyWalletFeature(action) {
        if (typeof requireServerFunctionFeature === "function") {
            await requireServerFunctionFeature(action);
            return;
        }
        const featuresSnap = await db.collection("config").doc("app_features").get();
        const features = normalizeServerFeatureMap(featuresSnap.exists ? (featuresSnap.data() || {}) : {});
        if (!serverFunctionAllows(features, action)) {
            throw new HttpsError("permission-denied", "Wallet feature is disabled for this workspace.", {
                reason: "wallet_feature_disabled",
                action,
            });
        }
    }

    async function assertBranchWalletAccess(request, branchId, action) {
        if (!request.auth) {
            throw new HttpsError("unauthenticated", "Authentication required.");
        }
        const cleanBranch = cleanStr(branchId);
        if (!cleanBranch) {
            throw new HttpsError("invalid-argument", "branchId is required.");
        }
        if (!isSafeDocId(cleanBranch)) {
            throw new HttpsError("invalid-argument", "Invalid branchId.");
        }
        const staff = await loadCallableStaffData(request.auth);
        const staffData = staff?.data || {};
        if (!staff || !isActiveStaff(staffData)) {
            throw new HttpsError("permission-denied", `Active staff access is required for ${action}.`);
        }
        const role = normalizeStaffRole(staffData.role || staffData.staffType || "");
        const isSuper = ["super_admin", "superadmin", "dev_admin"].includes(role);
        if (!isSuper) {
            const branches = [
                ...(Array.isArray(staffData.branchIds) ? staffData.branchIds : []),
                ...(Array.isArray(staffData.assignedBranchIds) ? staffData.assignedBranchIds : []),
                ...(staffData.branchId ? [staffData.branchId] : []),
            ].map((b) => cleanStr(b)).filter(Boolean);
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
        await assertCompanyWalletFeature("getCompanyWalletBalance");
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
        await assertCompanyWalletFeature("getCompanyWalletTransactions");
        const { walletId } = await assertBranchWalletAccess(
            request,
            request.data?.branchId,
            "getCompanyWalletTransactions"
        );
        const rawLimit = Number(request.data?.limit || 50);
        const limit = Number.isFinite(rawLimit) ? Math.min(Math.max(Math.trunc(rawLimit), 1), 200) : 50;

        let query = db.collection(COMPANY_WALLET_TRANSACTIONS)
            .where("walletId", "==", walletId)
            .orderBy("timestamp", "desc");
        const startAfterDocId = cleanStr(request.data?.startAfterDocId);
        if (startAfterDocId) {
            if (!isSafeDocId(startAfterDocId)) {
                throw new HttpsError("invalid-argument", "Invalid startAfterDocId.");
            }
            const cursorSnap = await db.collection(COMPANY_WALLET_TRANSACTIONS).doc(startAfterDocId).get();
            if (cursorSnap.exists && cleanStr(cursorSnap.data()?.walletId) === walletId) {
                query = query.startAfter(cursorSnap);
            }
        }
        const snap = await query.limit(limit).get();

        return snap.docs.map((doc) => formatTransactionRow(doc.id, doc.data() || {}));
    });

    exports.initiateWalletTopUp = onCall(runtimeOptions, async (request) => {
        await assertCompanyWalletFeature("initiateWalletTopUp");
        const { branchId, walletId, email } = await assertBranchWalletAccess(
            request,
            request.data?.branchId,
            "initiateWalletTopUp"
        );
        const cfg = await loadMyFatoorahConfig();
        const topupCurrency = cleanStr(cfg.currency || "QAR").toUpperCase() || "QAR";
        const amount = roundMoney(request.data?.amount);
        if (!Number.isFinite(amount) || amount < 1 || amount > 50000) {
            throw new HttpsError("invalid-argument", `Top-up amount must be between 1 and 50,000 ${topupCurrency}.`);
        }

        const projectId = cleanStr(GCP_PROJECT_ID || process.env.GCLOUD_PROJECT || "mddprod-2954f");
        const location = cleanStr(GCP_LOCATION || "us-central1");
        const callbackBase = cleanStr(process.env.COMPANY_WALLET_CALLBACK_URL) ||
            `https://${location}-${projectId}.cloudfunctions.net/myFatoorahWebhook`;
        const customerReference = `wallet_topup:${branchId}:${Date.now()}`;

        const responseData = await myFatoorahRequest("/v2/SendPayment", {
            CustomerName: cleanStr(request.auth.token?.name || email || `Branch ${branchId}`),
            NotificationOption: "LNK",
            InvoiceValue: amount,
            DisplayCurrencyIso: topupCurrency,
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
            currency: topupCurrency,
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
        await assertCompanyWalletFeature("verifyAndCreditWallet");
        if (!request.auth) {
            throw new HttpsError("unauthenticated", "Authentication required.");
        }
        const invoiceId = cleanStr(request.data?.invoiceId);
        if (!invoiceId) {
            throw new HttpsError("invalid-argument", "invoiceId is required.");
        }
        if (!isSafeDocId(invoiceId)) {
            throw new HttpsError("invalid-argument", "Invalid invoiceId.");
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
                currency: cleanStr(topup.currency || "QAR").toUpperCase() || "QAR",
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

    if (typeof onSchedule === "function") {
        exports.companyWalletReservationSweep = onSchedule(
            { ...runtimeOptions, schedule: "every 30 minutes" },
            async () => {
                const result = await sweepStuckCompanyWalletReservations({
                    db,
                    FieldValue,
                    logger,
                });
                logger?.info?.("[CompanyWallet] Reservation sweep completed", result);
                return result;
            }
        );
    }
}

module.exports = {
    registerCompanyWalletFunctions,
    isCompanyWalletBillingEnabledForBranch,
    resolveRafeeqDeliveryFee,
    creditCompanyWalletTopUp,
    reserveDeliveryFeeForDispatch,
    confirmDeliveryFeeReservation,
    releaseDeliveryFeeReservation,
    deductDeliveryFeeForDispatch,
    creditRefundForCancelledDispatch,
    sweepStuckCompanyWalletReservations,
    __private: {
        roundMoney,
        walletDocId,
        isSafeDocId,
        isPaidMyFatoorahStatus,
        isFailedMyFatoorahStatus,
        isCompanyWalletBillingEnabledForBranch,
        resolveRafeeqDeliveryFee,
        formatTransactionRow,
    },
};
