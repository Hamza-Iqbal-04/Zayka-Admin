const crypto = require("node:crypto");
const { isPosRole, hasPosPermission, isActiveStaff } = require("./posRoleAccess");

const WALLET_ACCOUNTS = "wallet_accounts";
const WALLET_TRANSACTIONS = "wallet_transactions";
const WALLET_HOLDS = "wallet_holds";
const WALLET_SETTINGS = "wallet_settings";
const CONFIG_COLLECTION = "config";

const DEFAULT_SETTINGS = Object.freeze({
    enabled: true,
    currency: "QAR",
    pointValueMinor: 100,
    currentRateVersion: 1,
    maxRedeemPercent: 100,
    maxDailyRedeemPoints: 0,
    holdTtlMinutes: 10,
    expiryEnabled: false,
    expiryDays: 0,
    minRedeemPoints: 1,
    maxRedeemPointsPerOrder: 0,
    apps: {
        admin: true,
        pos: true,
        user_app: true,
        qr: false,
    },
});

let WalletHttpsErrorClass = null;

function registerWalletFunctions(exports, deps) {
    const {
        db,
        FieldValue,
        HttpsError,
        onCall,
        onSchedule,
        onDocumentWritten,
        logger,
        GCP_LOCATION,
        FIRESTORE_TRIGGER_REGION,
        requireServerFunctionFeature,
        loadCallableStaffData,
        normalizeStaffRole,
        normalizeIdList,
    } = deps;
    WalletHttpsErrorClass = HttpsError;

    const walletRuntimeOptions = Object.freeze({
        region: GCP_LOCATION,
        maxInstances: 2,
        cpu: "gcf_gen1",
        concurrency: 1,
    });
    // Document triggers must use the Firestore database region, not the function runtime region
    const walletDocumentTriggerOptions = Object.freeze({
        ...walletRuntimeOptions,
        region: FIRESTORE_TRIGGER_REGION || GCP_LOCATION,
    });
    const walletScheduleOptions = (schedule) => ({
        ...walletRuntimeOptions,
        schedule,
    });

    const walletAccountRef = (walletId) => db.collection(WALLET_ACCOUNTS).doc(walletId);
    const transactionRef = (operationId) => db.collection(WALLET_TRANSACTIONS).doc(safeDocId(operationId, "wallet_op"));
    const holdRef = (holdId) => db.collection(WALLET_HOLDS).doc(safeDocId(holdId, "wallet_hold"));

    async function requireWalletFeature(action) {
        await requireServerFunctionFeature(action);
    }

    async function loadWalletSettings(tx = null) {
        const ref = db.collection(CONFIG_COLLECTION).doc(WALLET_SETTINGS);
        const snap = tx ? await tx.get(ref) : await ref.get();
        const data = snap.exists ? snap.data() || {} : {};
        const settings = normalizeSettings(data);
        if (settings.enabled !== true) {
            throw new HttpsError("permission-denied", "Wallet is not enabled for this workspace.", {
                reason: "wallet_settings_disabled",
            });
        }
        return { ref, exists: snap.exists, data, settings };
    }

    async function actorFromRequest(request, { branchId = "", action = "wallet_action", allowCustomer = false } = {}) {
        if (!request.auth) {
            throw new HttpsError("unauthenticated", "Authentication required", {
                reason: "auth_required",
                action,
            });
        }

        const staff = await loadCallableStaffData(request.auth);
        if (staff) {
            const staffData = staff.data || {};
            if (!isActiveStaff(staffData)) {
                throw new HttpsError("permission-denied", "Active staff profile required.", {
                    reason: "staff_inactive",
                    action,
                });
            }
            const role = normalizeStaffRole(staffData.role || staffData.roleNormalized || staffData.staffType);
            const branchIds = normalizeIdList([
                ...normalizeIdList(staffData.branchIds),
                ...normalizeIdList(staffData.assignedBranchIds),
                staffData.branchId,
            ]);
            if (branchId && !canBypassBranch(role) && !branchIds.includes(branchId)) {
                throw new HttpsError("permission-denied", "You do not have access to this branch.", {
                    reason: "branch_denied",
                    action,
                    branchId,
                });
            }
            return {
                kind: "staff",
                uid: request.auth.uid,
                id: staff.id || request.auth.uid,
                email: cleanText(staffData.email || request.auth.token.email, 254),
                name: cleanText(staffData.name || staffData.displayName || request.auth.token.name || staff.id, 120),
                role,
                branchIds,
                permissions: staffData.permissions || {},
                auth: request.auth,
            };
        }

        if (!allowCustomer) {
            throw new HttpsError("permission-denied", "Staff access is required.", {
                reason: "staff_required",
                action,
            });
        }

        return {
            kind: "customer",
            uid: request.auth.uid,
            id: request.auth.uid,
            email: cleanText(request.auth.token.email, 254),
            phone: normalizePhone(request.auth.token.phone_number),
            name: cleanText(request.auth.token.name || "Customer", 120),
            role: "customer",
            branchIds: [],
            permissions: {},
            auth: request.auth,
        };
    }

    function requireManager(actor, action) {
        if (actor.kind !== "staff") {
            throw new HttpsError("permission-denied", "Staff access is required.", {
                reason: "staff_required",
                action,
            });
        }
        if (canManageWallet(actor)) return;
        throw new HttpsError("permission-denied", "You do not have permission to manage wallet points.", {
            reason: "wallet_permission_denied",
            action,
        });
    }

    function requireWalletPaymentActor(actor, action) {
        if (actor.kind === "customer") return;
        if (actor.kind === "staff" && (canManageWallet(actor) || canUsePos(actor))) return;
        throw new HttpsError("permission-denied", "You do not have permission to redeem wallet points.", {
            reason: "wallet_redeem_permission_denied",
            action,
        });
    }

    function requireWalletSettingsReader(actor, action) {
        if (actor.kind === "staff" && (canManageWallet(actor) || canUsePos(actor))) return;
        throw new HttpsError("permission-denied", "You do not have permission to view wallet settings.", {
            reason: "wallet_permission_denied",
            action,
        });
    }

    async function resolveWalletIdentity(input, actor, { allowCreate = false, requireSelfForCustomer = true } = {}) {
        const phone = normalizePhone(input.phone || input.customerPhone || input.mobile || input.customer?.phone);
        const email = normalizeEmail(input.email || input.customerEmail || input.customer?.email);
        const uid = cleanText(input.uid || input.customerUid || input.userId, 128);
        const name = cleanText(input.name || input.customerName || input.customer?.name || actor.name || "Customer", 120);
        const candidate = phone
            ? { type: "phone", value: phone }
            : uid
                ? { type: "uid", value: uid }
                : email
                    ? { type: "email", value: email }
                    : null;
        if (!candidate) {
            throw new HttpsError("invalid-argument", "Customer phone, UID, or email is required.", {
                reason: "wallet_identity_required",
            });
        }

        if (actor.kind === "customer" && requireSelfForCustomer) {
            const actorPhone = normalizePhone(actor.auth.token.phone_number);
            const actorEmail = normalizeEmail(actor.auth.token.email);
            const actorUid = actor.auth.uid;
            const matches = (phone && actorPhone && phone === actorPhone) ||
                (email && actorEmail && email === actorEmail) ||
                (uid && uid === actorUid);
            if (!matches) {
                throw new HttpsError("permission-denied", "You can only use your own wallet.", {
                    reason: "wallet_customer_identity_mismatch",
                });
            }
        }

        const walletId = walletIdFor(candidate.type, candidate.value);
        return {
            walletId,
            customerKey: `${candidate.type}:${candidate.value}`,
            identityType: candidate.type,
            normalizedPhone: phone,
            email,
            uid,
            displayName: name,
            allowCreate,
        };
    }

    async function readAccount(tx, identity, { createIfMissing = false, branchIds = [] } = {}) {
        const ref = walletAccountRef(identity.walletId);
        const snap = await tx.get(ref);
        if (snap.exists) {
            const data = snap.data() || {};
            return { ref, exists: true, data: normalizeAccountData(data, identity.walletId) };
        }
        if (!createIfMissing) {
            return { ref, exists: false, data: emptyAccount(identity, branchIds) };
        }
        const data = emptyAccount(identity, branchIds);
        tx.set(ref, {
            ...data,
            createdAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
        });
        return { ref, exists: true, data };
    }

    exports.walletUpdateSettings = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletUpdateSettings");
        const actor = await actorFromRequest(request, { action: "wallet_update_settings" });
        requireManager(actor, "wallet_update_settings");
        const incoming = request.data || {};
        const result = await db.runTransaction(async (tx) => {
            const loaded = await loadWalletSettingsAllowDisabled(tx);
            const current = loaded.settings;
            const pointValueMinor = positiveInt(incoming.pointValueMinor, "Point currency value", {
                min: 1,
                max: 100000,
                fallback: current.pointValueMinor,
            });
            const rateChanged = pointValueMinor !== current.pointValueMinor;
            const settings = normalizeSettings({
                ...current,
                enabled: incoming.enabled === undefined ? current.enabled : incoming.enabled === true,
                currency: cleanText(incoming.currency || current.currency || "QAR", 12).toUpperCase(),
                pointValueMinor,
                currentRateVersion: rateChanged ? current.currentRateVersion + 1 : current.currentRateVersion,
                maxRedeemPercent: positiveInt(incoming.maxRedeemPercent, "Max redeem percentage", {
                    min: 1,
                    max: 100,
                    fallback: current.maxRedeemPercent,
                }),
                maxDailyRedeemPoints: nonNegativeInt(incoming.maxDailyRedeemPoints, current.maxDailyRedeemPoints),
                minRedeemPoints: positiveInt(incoming.minRedeemPoints, "Minimum redeem points", {
                    min: 1,
                    max: 100000000,
                    fallback: current.minRedeemPoints,
                }),
                maxRedeemPointsPerOrder: nonNegativeInt(incoming.maxRedeemPointsPerOrder, current.maxRedeemPointsPerOrder),
                holdTtlMinutes: positiveInt(incoming.holdTtlMinutes, "Hold duration", {
                    min: 1,
                    max: 60,
                    fallback: current.holdTtlMinutes,
                }),
                expiryEnabled: incoming.expiryEnabled === undefined ? current.expiryEnabled : incoming.expiryEnabled === true,
                expiryDays: nonNegativeInt(incoming.expiryDays, current.expiryDays),
                apps: normalizeApps(incoming.apps || current.apps),
            });
            tx.set(loaded.ref, {
                ...settings,
                updatedAt: FieldValue.serverTimestamp(),
                updatedBy: actor.id,
                updatedByUid: actor.uid,
                updatedByName: actor.name,
            }, { merge: true });
            return settings;
        });
        return { ok: true, settings: result };
    });

    exports.walletGetSettings = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletGetSettings");
        const actor = await actorFromRequest(request, { action: "wallet_get_settings" });
        requireWalletSettingsReader(actor, "wallet_get_settings");
        const loaded = await loadWalletSettingsAllowDisabled();
        return { ok: true, settings: loaded.settings, configured: loaded.exists };
    });

    exports.walletGetBalance = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletGetBalance");
        const actor = await actorFromRequest(request, { action: "wallet_get_balance", allowCustomer: true });
        const identity = await resolveWalletIdentity(request.data || {}, actor, { requireSelfForCustomer: actor.kind === "customer" });
        const settings = (await loadWalletSettings()).settings;
        const accountSnap = await walletAccountRef(identity.walletId).get();
        const account = accountSnap.exists
            ? normalizeAccountData(accountSnap.data() || {}, identity.walletId)
            : emptyAccount(identity, []);
        return walletBalanceResponse(account, settings);
    });

    exports.walletAdminAdjustPoints = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletAdminAdjustPoints");
        const payload = request.data || {};
        const branchId = cleanText(payload.branchId, 120);
        const actor = await actorFromRequest(request, { branchId, action: "wallet_admin_adjust" });
        requireManager(actor, "wallet_admin_adjust");
        const operationId = requiredOperationId(payload.operationId);
        const pointsDelta = signedInt(payload.pointsDelta, "Point adjustment");
        if (pointsDelta === 0) {
            throw new HttpsError("invalid-argument", "Point adjustment cannot be zero.", {
                reason: "wallet_adjustment_zero",
            });
        }
        const reason = cleanText(payload.reason, 500);
        if (reason.length < 3) {
            throw new HttpsError("invalid-argument", "Adjustment reason is required.", {
                reason: "wallet_reason_required",
            });
        }
        const identity = await resolveWalletIdentity(payload.customer || payload, actor, { allowCreate: true, requireSelfForCustomer: false });

        return db.runTransaction(async (tx) => {
            const settings = (await loadWalletSettings(tx)).settings;
            const opRef = transactionRef(operationId);
            const existing = await tx.get(opRef);
            if (existing.exists) return existing.data() || {};
            const account = await readAccount(tx, identity, {
                createIfMissing: true,
                branchIds: branchId ? [branchId] : actor.branchIds,
            });
            if (account.data.status === "blocked") {
                throw new HttpsError("failed-precondition", "This wallet is blocked.", {
                    reason: "wallet_blocked",
                });
            }
            const available = availablePoints(account.data);
            if (pointsDelta < 0 && available < Math.abs(pointsDelta)) {
                throw new HttpsError("failed-precondition", "Cannot debit more points than available in the wallet.", {
                    reason: "wallet_insufficient_points",
                    availablePoints: available,
                    requestedDebit: Math.abs(pointsDelta),
                });
            }
            const nextBalance = account.data.balancePoints + pointsDelta;
            let lots = account.data.expiryLots;
            if (pointsDelta > 0) {
                lots = addExpiryLot(account.data.expiryLots, operationId, pointsDelta, settings);
            } else {
                const consumed = consumeExpiryLots(account.data.expiryLots, Math.abs(pointsDelta));
                lots = consumed.lots;
            }
            const nextExpiryAt = nextExpiryDate(lots);
            const transaction = transactionPayload({
                operationId,
                type: pointsDelta > 0 ? "admin_credit" : "admin_debit",
                status: "applied",
                walletId: identity.walletId,
                account: account.data,
                actor,
                branchId,
                pointsDelta,
                settings,
                reason,
                sourceApp: "admin",
                metadata: safeMap(payload.metadata),
            });
            const accountUpdate = {
                balancePoints: nextBalance,
                availablePoints: nextBalance - account.data.heldPoints,
                expiryLots: lots,
                nextExpiryAt: nextExpiryAt || FieldValue.delete(),
                displayName: identity.displayName || account.data.displayName,
                normalizedPhone: identity.normalizedPhone || account.data.normalizedPhone || "",
                email: identity.email || account.data.email || "",
                linkedUid: identity.uid || account.data.linkedUid || "",
                lastTransactionAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            };
            const branchUnion = normalizeIdList([branchId, ...actor.branchIds]);
            if (branchUnion.length) {
                accountUpdate.branchIds = FieldValue.arrayUnion(...branchUnion);
            }
            tx.update(account.ref, accountUpdate);
            tx.set(opRef, transaction);
            return transaction;
        });
    });

    exports.walletListTransactions = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletListTransactions");
        const payload = request.data || {};
        const actor = await actorFromRequest(request, { action: "wallet_list_transactions" });
        requireManager(actor, "wallet_list_transactions");
        const directWalletId = safeDocId(payload.walletId, "");
        const identity = directWalletId
            ? {
                walletId: directWalletId,
                customerKey: "",
                identityType: "walletId",
                normalizedPhone: "",
                email: "",
                uid: "",
                displayName: "",
            }
            : await resolveWalletIdentity(payload.customer || payload, actor, {
                allowCreate: false,
                requireSelfForCustomer: false,
            });
        const accountSnap = await walletAccountRef(identity.walletId).get();
        if (accountSnap.exists) {
            assertActorCanAccessWalletAccount(actor, normalizeAccountData(accountSnap.data() || {}, identity.walletId), "wallet_list_transactions");
        }
        const requestedLimit = nonNegativeInt(payload.limit, 50);
        const limit = Math.min(Math.max(requestedLimit || 50, 1), 100);
        const typeFilter = cleanText(payload.type, 60).toLowerCase();
        const statusFilter = cleanText(payload.status, 60).toLowerCase();
        const snap = await db.collection(WALLET_TRANSACTIONS)
            .where("walletId", "==", identity.walletId)
            .orderBy("createdAt", "desc")
            .limit(200)
            .get();
        const rows = snap.docs
            .map((doc) => ({ id: doc.id, ...(doc.data() || {}) }))
            .filter((row) => !typeFilter || cleanText(row.type, 60).toLowerCase() === typeFilter)
            .filter((row) => !statusFilter || cleanText(row.status, 60).toLowerCase() === statusFilter)
            .sort((a, b) => toMillis(b.createdAt) - toMillis(a.createdAt))
            .slice(0, limit)
            .map((row) => {
                const safe = safeFirestoreValue(row);
                return {
                    ...safe,
                    transactionId: row.id,
                    canReverse: canReverseManualCredit(row),
                };
            });
        const settings = (await loadWalletSettingsAllowDisabled()).settings;
        const account = accountSnap.exists
            ? normalizeAccountData(accountSnap.data() || {}, identity.walletId)
            : emptyAccount(identity, []);
        return {
            ok: true,
            walletId: identity.walletId,
            account: walletBalanceResponse(account, settings),
            transactions: rows,
        };
    });

    exports.walletReverseAdjustment = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletReverseAdjustment");
        const payload = request.data || {};
        const actor = await actorFromRequest(request, { branchId: cleanText(payload.branchId, 120), action: "wallet_reverse_adjustment" });
        requireManager(actor, "wallet_reverse_adjustment");
        const operationId = requiredOperationId(payload.operationId);
        const transactionId = safeDocId(payload.transactionId || payload.originalOperationId, "");
        if (!transactionId) {
            throw new HttpsError("invalid-argument", "Wallet transaction id is required.", {
                reason: "wallet_transaction_required",
            });
        }
        const reason = cleanText(payload.reason, 500);
        if (reason.length < 3) {
            throw new HttpsError("invalid-argument", "Reversal reason is required.", {
                reason: "wallet_reason_required",
            });
        }

        return db.runTransaction(async (tx) => {
            const settings = (await loadWalletSettingsAllowDisabled(tx)).settings;
            const opRef = transactionRef(operationId);
            const existing = await tx.get(opRef);
            if (existing.exists) return existing.data() || {};

            const originalRef = transactionRef(transactionId);
            const originalSnap = await tx.get(originalRef);
            if (!originalSnap.exists) {
                throw new HttpsError("not-found", "Wallet adjustment was not found.", {
                    reason: "wallet_transaction_not_found",
                });
            }
            const original = originalSnap.data() || {};
            if (!canReverseManualCredit(original)) {
                throw new HttpsError("failed-precondition", "This wallet adjustment cannot be reversed.", {
                    reason: "wallet_reversal_not_allowed",
                });
            }
            const originalBranchId = cleanText(original.branchId, 120);
            if (originalBranchId) {
                assertActorCanAccessBranch(actor, originalBranchId, "wallet_reverse_adjustment");
            }
            const walletId = cleanText(original.walletId, 180);
            const accountSnap = await tx.get(walletAccountRef(walletId));
            if (!accountSnap.exists) {
                throw new HttpsError("not-found", "Wallet account was not found.", {
                    reason: "wallet_not_found",
                });
            }
            const account = normalizeAccountData(accountSnap.data() || {}, walletId);
            assertActorCanAccessWalletAccount(actor, account, "wallet_reverse_adjustment");
            const points = safeInt(original.pointsDelta);
            if (points <= 0) {
                throw new HttpsError("failed-precondition", "Only positive point credits can be reversed.", {
                    reason: "wallet_reversal_not_allowed",
                });
            }
            if (availablePoints(account) < points) {
                throw new HttpsError("failed-precondition", "This credit appears to have been spent. Manager review is required.", {
                    reason: "wallet_reversal_manager_review_required",
                    availablePoints: availablePoints(account),
                    requiredPoints: points,
                });
            }
            const consumed = consumeExpiryLots(account.expiryLots, points);
            const nextBalance = account.balancePoints - points;
            const reversal = {
                ...transactionPayload({
                    operationId,
                    type: "adjustment_reversal",
                    status: "applied",
                    walletId,
                    account,
                    actor,
                    branchId: originalBranchId || cleanText(payload.branchId, 120),
                    pointsDelta: -points,
                    settings,
                    sourceApp: "admin",
                    reason,
                    metadata: {
                        reversalOfTransactionId: transactionId,
                        originalOperationId: cleanText(original.operationId || transactionId, 180),
                        consumedExpiryLots: JSON.stringify(consumed.consumed || []),
                    },
                }),
                reversalOfTransactionId: transactionId,
            };
            tx.update(walletAccountRef(walletId), {
                balancePoints: nextBalance,
                availablePoints: nextBalance - account.heldPoints,
                expiryLots: consumed.lots,
                nextExpiryAt: nextExpiryDate(consumed.lots) || FieldValue.delete(),
                lastTransactionAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });
            tx.update(originalRef, {
                reversedAt: FieldValue.serverTimestamp(),
                reversedBy: actorSnapshot(actor),
                reversalTransactionId: operationId,
                reversalReason: reason,
                status: "reversed",
                updatedAt: FieldValue.serverTimestamp(),
            });
            tx.set(opRef, reversal);
            return reversal;
        });
    });

    exports.walletCreateRedemptionHold = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletCreateRedemptionHold");
        const payload = request.data || {};
        const branchId = cleanText(payload.branchId, 120);
        const actor = await actorFromRequest(request, { branchId, action: "wallet_create_hold", allowCustomer: true });
        requireWalletPaymentActor(actor, "wallet_create_hold");
        const operationId = requiredOperationId(payload.operationId);
        const points = positiveInt(payload.points, "Redeem points");
        const orderAmountMinor = nonNegativeInt(payload.orderAmountMinor, 0);
        const identity = await resolveWalletIdentity(payload.customer || payload, actor, { requireSelfForCustomer: actor.kind === "customer" });

        return db.runTransaction(async (tx) => {
            const settings = (await loadWalletSettings(tx)).settings;
            assertAppAllowed(settings, actor.kind === "customer" ? (payload.sourceApp || "user_app") : (payload.sourceApp || "pos"));
            validateRedemptionCaps(points, orderAmountMinor, settings);
            const opRef = transactionRef(operationId);
            const existing = await tx.get(opRef);
            if (existing.exists) return existing.data() || {};

            const account = await readAccount(tx, identity, { createIfMissing: false });
            if (!account.exists) {
                throw new HttpsError("not-found", "Wallet not found for this customer.", {
                    reason: "wallet_not_found",
                });
            }
            if (account.data.status !== "active") {
                throw new HttpsError("failed-precondition", "This wallet is not active.", {
                    reason: `wallet_${account.data.status || "inactive"}`,
                });
            }
            if (availablePoints(account.data) < points) {
                throw new HttpsError("failed-precondition", "Wallet does not have enough available points.", {
                    reason: "wallet_insufficient_points",
                    availablePoints: availablePoints(account.data),
                });
            }
            await assertDailyRedeemLimit(tx, identity.walletId, points, settings);

            const holdId = safeDocId(payload.holdId || operationId, "wallet_hold");
            const expiresAt = new Date(Date.now() + settings.holdTtlMinutes * 60 * 1000);
            const valueMinor = pointsToMinor(points, settings);
            const hold = {
                holdId,
                operationId,
                walletId: identity.walletId,
                customerKey: identity.customerKey,
                points,
                valueMinor,
                currency: settings.currency,
                rateVersion: settings.currentRateVersion,
                pointValueMinor: settings.pointValueMinor,
                branchId,
                orderDraftId: cleanText(payload.orderDraftId, 160),
                sourceApp: cleanText(payload.sourceApp || (actor.kind === "customer" ? "user_app" : "pos"), 60),
                status: "active",
                createdAt: FieldValue.serverTimestamp(),
                expiresAt,
                actor: actorSnapshot(actor),
            };
            const transaction = transactionPayload({
                operationId,
                type: "hold",
                status: "held",
                walletId: identity.walletId,
                account: account.data,
                actor,
                branchId,
                pointsDelta: 0,
                heldDelta: points,
                settings,
                holdId,
                sourceApp: hold.sourceApp,
                metadata: {
                    orderDraftId: hold.orderDraftId,
                    orderAmountMinor,
                },
            });
            tx.set(holdRef(holdId), hold);
            tx.set(opRef, transaction);
            tx.update(account.ref, {
                heldPoints: account.data.heldPoints + points,
                availablePoints: account.data.balancePoints - account.data.heldPoints - points,
                updatedAt: FieldValue.serverTimestamp(),
                lastHoldAt: FieldValue.serverTimestamp(),
            });
            return { ...transaction, holdId, points, valueMinor, expiresAt: expiresAt.toISOString() };
        });
    });

    exports.walletCaptureRedemption = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletCaptureRedemption");
        const payload = request.data || {};
        const actor = await actorFromRequest(request, { branchId: cleanText(payload.branchId, 120), action: "wallet_capture", allowCustomer: true });
        requireWalletPaymentActor(actor, "wallet_capture");
        return captureHold(payload, actor);
    });

    async function captureHold(payload, actor, options = {}) {
        const { allowExpired = false } = options;
        const operationId = requiredOperationId(payload.operationId);
        const holdId = cleanText(payload.holdId, 180);
        if (!holdId) {
            throw new HttpsError("invalid-argument", "Wallet hold id is required.", {
                reason: "wallet_hold_required",
            });
        }
        return db.runTransaction(async (tx) => {
            const settings = (await loadWalletSettingsAllowDisabled(tx)).settings;
            const opRef = transactionRef(operationId);
            const existing = await tx.get(opRef);
            if (existing.exists) return existing.data() || {};
            const holdSnap = await tx.get(holdRef(holdId));
            if (!holdSnap.exists) {
                throw new HttpsError("not-found", "Wallet hold was not found.", {
                    reason: "wallet_hold_not_found",
                });
            }
            const hold = holdSnap.data() || {};
            assertHoldOwnership(hold, actor, "wallet_capture");
            if (hold.status === "captured") {
                return {
                    ok: true,
                    status: "captured",
                    holdId,
                    walletId: hold.walletId,
                    points: safeInt(hold.points),
                    valueMinor: safeInt(hold.valueMinor),
                };
            }
            if (hold.status !== "active") {
                throw new HttpsError("failed-precondition", "Wallet hold is no longer active.", {
                    reason: "wallet_hold_not_active",
                    status: hold.status || "unknown",
                });
            }
            if (!allowExpired && toMillis(hold.expiresAt) < Date.now()) {
                throw new HttpsError("failed-precondition", "Wallet hold expired. Please retry payment.", {
                    reason: "wallet_hold_expired",
                });
            }
            const accountSnap = await tx.get(walletAccountRef(hold.walletId));
            if (!accountSnap.exists) {
                throw new HttpsError("not-found", "Wallet account was not found.", {
                    reason: "wallet_not_found",
                });
            }
            const account = normalizeAccountData(accountSnap.data() || {}, hold.walletId);
            const points = safeInt(hold.points);
            if (account.heldPoints < points || account.balancePoints < points) {
                throw new HttpsError("failed-precondition", "Wallet hold cannot be captured because the balance changed.", {
                    reason: "wallet_hold_balance_invalid",
                });
            }
            const consumed = consumeExpiryLots(account.expiryLots, points);
            const nextBalance = account.balancePoints - points;
            const nextHeld = account.heldPoints - points;
            const transaction = transactionPayload({
                operationId,
                type: "capture",
                status: "captured",
                walletId: hold.walletId,
                account,
                actor,
                branchId: cleanText(payload.branchId || hold.branchId, 120),
                pointsDelta: -points,
                heldDelta: -points,
                settings: {
                    ...settings,
                    currency: hold.currency || settings.currency,
                    pointValueMinor: safeInt(hold.pointValueMinor) || settings.pointValueMinor,
                    currentRateVersion: safeInt(hold.rateVersion) || settings.currentRateVersion,
                },
                holdId,
                sourceApp: cleanText(hold.sourceApp || payload.sourceApp || "pos", 60),
                orderId: cleanText(payload.orderId, 180),
                orderIds: normalizeIdList(payload.orderIds),
                metadata: {
                    consumedExpiryLots: consumed.consumed,
                },
            });
            tx.update(walletAccountRef(hold.walletId), {
                balancePoints: nextBalance,
                heldPoints: nextHeld,
                availablePoints: nextBalance - nextHeld,
                expiryLots: consumed.lots,
                nextExpiryAt: nextExpiryDate(consumed.lots) || FieldValue.delete(),
                lastTransactionAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });
            tx.update(holdRef(holdId), {
                status: "captured",
                capturedAt: FieldValue.serverTimestamp(),
                captureOperationId: operationId,
                orderId: cleanText(payload.orderId, 180),
                orderIds: normalizeIdList(payload.orderIds),
                updatedAt: FieldValue.serverTimestamp(),
            });
            tx.set(opRef, transaction);
            return transaction;
        });
    }

    exports.walletReleaseRedemptionHold = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletReleaseRedemptionHold");
        const payload = request.data || {};
        const actor = await actorFromRequest(request, { branchId: cleanText(payload.branchId, 120), action: "wallet_release_hold", allowCustomer: true });
        requireWalletPaymentActor(actor, "wallet_release_hold");
        return releaseHold(payload, actor, "released");
    });

    async function releaseHold(payload, actor, status = "released") {
        const operationId = requiredOperationId(payload.operationId);
        const holdId = cleanText(payload.holdId, 180);
        if (!holdId) {
            throw new HttpsError("invalid-argument", "Wallet hold id is required.", {
                reason: "wallet_hold_required",
            });
        }
        return db.runTransaction(async (tx) => {
            const settings = (await loadWalletSettingsAllowDisabled(tx)).settings;
            const opRef = transactionRef(operationId);
            const existing = await tx.get(opRef);
            if (existing.exists) return existing.data() || {};
            const holdSnap = await tx.get(holdRef(holdId));
            if (!holdSnap.exists) {
                return { ok: true, status: "missing", holdId };
            }
            const hold = holdSnap.data() || {};
            assertHoldOwnership(hold, actor, "wallet_release_hold");
            if (hold.status !== "active") {
                return { ok: true, status: hold.status || "handled", holdId };
            }
            const accountSnap = await tx.get(walletAccountRef(hold.walletId));
            const account = accountSnap.exists
                ? normalizeAccountData(accountSnap.data() || {}, hold.walletId)
                : null;
            const points = safeInt(hold.points);
            const transaction = transactionPayload({
                operationId,
                type: "release",
                status,
                walletId: hold.walletId,
                account: account || {},
                actor,
                branchId: cleanText(payload.branchId || hold.branchId, 120),
                pointsDelta: 0,
                heldDelta: -points,
                settings,
                holdId,
                sourceApp: cleanText(hold.sourceApp || payload.sourceApp || "pos", 60),
                reason: cleanText(payload.reason || status, 300),
            });
            if (account) {
                const nextHeld = Math.max(0, account.heldPoints - points);
                tx.update(walletAccountRef(hold.walletId), {
                    heldPoints: nextHeld,
                    availablePoints: account.balancePoints - nextHeld,
                    updatedAt: FieldValue.serverTimestamp(),
                });
            }
            tx.update(holdRef(holdId), {
                status,
                releasedAt: FieldValue.serverTimestamp(),
                releaseOperationId: operationId,
                releaseReason: cleanText(payload.reason || status, 300),
                updatedAt: FieldValue.serverTimestamp(),
            });
            tx.set(opRef, transaction);
            return transaction;
        });
    }

    exports.walletRefundTransaction = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletRefundTransaction");
        const payload = request.data || {};
        const branchId = cleanText(payload.branchId, 120);
        const actor = await actorFromRequest(request, { branchId, action: "wallet_refund" });
        requireManager(actor, "wallet_refund");
        const operationId = requiredOperationId(payload.operationId);
        const originalHoldId = cleanText(payload.holdId || payload.originalHoldId, 180);
        if (!originalHoldId) {
            throw new HttpsError("invalid-argument", "Original wallet hold id is required.", {
                reason: "wallet_original_hold_required",
            });
        }
        return refundCapturedHold(payload, actor);
    });

    async function refundCapturedHold(payload, actor) {
        const branchId = cleanText(payload.branchId, 120);
        const operationId = requiredOperationId(payload.operationId);
        const originalHoldId = cleanText(payload.holdId || payload.originalHoldId, 180);
        return db.runTransaction(async (tx) => {
            const settings = (await loadWalletSettingsAllowDisabled(tx)).settings;
            const opRef = transactionRef(operationId);
            const existing = await tx.get(opRef);
            if (existing.exists) return existing.data() || {};
            const holdSnap = await tx.get(holdRef(originalHoldId));
            if (!holdSnap.exists || (holdSnap.data() || {}).status !== "captured") {
                throw new HttpsError("failed-precondition", "Only captured wallet payments can be refunded.", {
                    reason: "wallet_refund_not_captured",
                });
            }
            const hold = holdSnap.data() || {};
            assertHoldOwnership(hold, actor, "wallet_refund");
            const alreadyRefunded = safeInt(hold.refundedPoints);
            const capturedPoints = safeInt(hold.points);
            const requested = payload.points === undefined ? capturedPoints - alreadyRefunded : positiveInt(payload.points, "Refund points");
            if (requested <= 0 || requested + alreadyRefunded > capturedPoints) {
                throw new HttpsError("failed-precondition", "Refund points exceed the captured wallet payment.", {
                    reason: "wallet_refund_exceeds_capture",
                });
            }
            const account = await readAccount(tx, {
                walletId: hold.walletId,
                customerKey: hold.customerKey || "",
                normalizedPhone: "",
                email: "",
                uid: "",
                displayName: "",
            }, { createIfMissing: false });
            if (!account.exists) {
                throw new HttpsError("not-found", "Wallet account was not found.", {
                    reason: "wallet_not_found",
                });
            }
            const nextBalance = account.data.balancePoints + requested;
            const lots = addExpiryLot(account.data.expiryLots, operationId, requested, settings);
            const transaction = transactionPayload({
                operationId,
                type: "refund",
                status: "applied",
                walletId: hold.walletId,
                account: account.data,
                actor,
                branchId: branchId || cleanText(hold.branchId, 120),
                pointsDelta: requested,
                settings,
                holdId: originalHoldId,
                sourceApp: "admin",
                orderId: cleanText(payload.orderId || hold.orderId, 180),
                orderIds: normalizeIdList(payload.orderIds || hold.orderIds),
                reason: cleanText(payload.reason || "Wallet refund", 300),
            });
            tx.update(account.ref, {
                balancePoints: nextBalance,
                availablePoints: nextBalance - account.data.heldPoints,
                expiryLots: lots,
                nextExpiryAt: nextExpiryDate(lots) || FieldValue.delete(),
                lastTransactionAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });
            tx.update(holdRef(originalHoldId), {
                refundedPoints: alreadyRefunded + requested,
                refundOperationIds: FieldValue.arrayUnion(operationId),
                updatedAt: FieldValue.serverTimestamp(),
            });
            tx.set(opRef, transaction);
            return transaction;
        });
    }

    exports.walletDiagnostics = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletDiagnostics");
        const actor = await actorFromRequest(request, { action: "wallet_diagnostics" });
        requireManager(actor, "wallet_diagnostics");
        const now = new Date();
        const [activeHolds, expiredHolds, blockedAccounts, recentFailures, pendingCaptureOrders, failedCaptureOrders] = await Promise.all([
            db.collection(WALLET_HOLDS).where("status", "==", "active").limit(50).get(),
            db.collection(WALLET_HOLDS).where("status", "==", "active").where("expiresAt", "<=", now).limit(50).get(),
            db.collection(WALLET_ACCOUNTS).where("status", "==", "blocked").limit(50).get(),
            db.collection(WALLET_TRANSACTIONS).where("status", "in", ["failed", "rejected"]).limit(50).get().catch(() => ({ docs: [] })),
            db.collection("Orders").where("walletCaptureStatus", "==", "pending").limit(50).get().catch(() => ({ docs: [] })),
            db.collection("Orders").where("walletCaptureStatus", "==", "failed").limit(50).get().catch(() => ({ docs: [] })),
        ]);
        return {
            activeHolds: activeHolds.size,
            staleHolds: expiredHolds.size,
            blockedAccounts: blockedAccounts.size,
            failedTransactions: recentFailures.size || 0,
            pendingCaptureOrders: pendingCaptureOrders.size || 0,
            failedCaptureOrders: failedCaptureOrders.size || 0,
            staleHoldRows: expiredHolds.docs.map((doc) => ({ id: doc.id, ...safeFirestoreValue(doc.data()) })),
            pendingCaptureRows: pendingCaptureOrders.docs.map((doc) => ({
                id: doc.id,
                walletHoldIds: walletHoldIdsFromOrder(doc.data() || {}),
                walletCaptureStatus: cleanText((doc.data() || {}).walletCaptureStatus, 40),
            })),
        };
    });

    exports.onWalletPaidOrderWritten = onDocumentWritten(
        { ...walletDocumentTriggerOptions, document: "Orders/{orderId}" },
        async (event) => {
            const after = event.data?.after;
            if (!after?.exists) return null;
            const orderId = event.params.orderId;
            const data = after.data() || {};
            if (!walletHoldIdsFromOrder(data).length) return null;
            if (cleanText(data.walletCaptureStatus, 40) === "captured" && !isRefundedOrder(data) && !isCancelledOrder(data)) return null;
            if (!(await safeFeatureEnabled("onWalletPaidOrderWritten"))) return null;
            return settleWalletOrder(after.ref, orderId, data, "order_trigger");
        }
    );

    exports.walletHoldCleanupSweep = onSchedule(
        walletScheduleOptions("every 10 minutes"),
        async () => {
            if (!(await safeFeatureEnabled("walletHoldCleanupSweep"))) return null;
            const now = new Date();
            const snap = await db.collection(WALLET_HOLDS)
                .where("status", "==", "active")
                .where("expiresAt", "<=", now)
                .limit(100)
                .get();
            let released = 0;
            for (const doc of snap.docs) {
                try {
                    const linkedOrders = await db.collection("Orders")
                        .where("walletHoldIds", "array-contains", doc.id)
                        .limit(5)
                        .get();
                    const paidLinkedOrder = linkedOrders.docs.find((orderDoc) => isPaidOrder(orderDoc.data() || {}) && !isRefundedOrder(orderDoc.data() || {}));
                    if (paidLinkedOrder) {
                        await settleWalletOrder(paidLinkedOrder.ref, paidLinkedOrder.id, paidLinkedOrder.data() || {}, "hold_cleanup");
                        continue;
                    }
                    await releaseHold({
                        holdId: doc.id,
                        operationId: `wallet_hold_expire_${doc.id}`,
                        reason: "hold_expired",
                    }, systemActor(), "expired");
                    released++;
                } catch (error) {
                    logger.warn("[Wallet] Failed to release stale hold", { holdId: doc.id, error: error?.message || error });
                }
            }
            logger.log("[Wallet] Hold cleanup completed", { released });
            return { released };
        }
    );

    exports.walletPendingCaptureSweep = onSchedule(
        walletScheduleOptions("every 15 minutes"),
        async () => {
            if (!(await safeFeatureEnabled("walletPendingCaptureSweep"))) return null;
            const snapshots = await Promise.all([
                db.collection("Orders").where("walletCaptureStatus", "==", "pending").limit(50).get(),
                db.collection("Orders").where("walletCaptureStatus", "==", "failed").limit(50).get(),
            ]);
            let processed = 0;
            for (const snap of snapshots) {
                for (const doc of snap.docs) {
                    try {
                        await settleWalletOrder(doc.ref, doc.id, doc.data() || {}, "capture_sweep");
                        processed++;
                    } catch (error) {
                        logger.warn("[Wallet] Pending capture sweep failed", { orderId: doc.id, error: error?.message || error });
                    }
                }
            }
            logger.log("[Wallet] Pending capture sweep completed", { processed });
            return { processed };
        }
    );

    exports.walletExpirePointsSweep = onSchedule(
        walletScheduleOptions("every 24 hours"),
        async () => {
            if (!(await safeFeatureEnabled("walletExpirePointsSweep"))) return null;
            const settings = (await loadWalletSettingsAllowDisabled()).settings;
            if (!settings.expiryEnabled) return { expiredAccounts: 0, expiredPoints: 0 };
            const now = new Date();
            const snap = await db.collection(WALLET_ACCOUNTS)
                .where("nextExpiryAt", "<=", now)
                .limit(100)
                .get();
            let expiredAccounts = 0;
            let expiredPoints = 0;
            for (const doc of snap.docs) {
                try {
                    const result = await expireAccountLots(doc.ref, settings);
                    if (result.points > 0) {
                        expiredAccounts++;
                        expiredPoints += result.points;
                    }
                } catch (error) {
                    logger.warn("[Wallet] Failed to expire wallet points", { walletId: doc.id, error: error?.message || error });
                }
            }
            logger.log("[Wallet] Expiry sweep completed", { expiredAccounts, expiredPoints });
            return { expiredAccounts, expiredPoints };
        }
    );

    async function safeFeatureEnabled(functionName) {
        try {
            await requireWalletFeature(functionName);
            return true;
        } catch (error) {
            logger.warn("[Wallet] Skipping disabled wallet background action", {
                functionName,
                reason: error?.details?.reason || error?.code || "wallet_disabled",
            });
            return false;
        }
    }

    async function settleWalletOrder(orderRef, orderId, order, source) {
        const holdIds = walletHoldIdsFromOrder(order);
        if (!holdIds.length) return { orderId, status: "no_wallet_holds" };

        const branchId = cleanText(order.branchId || firstFrom(order.branchIds), 120);
        const actor = systemActor();
        if (isRefundedOrder(order) || isCancelledOrder(order)) {
            const results = [];
            const isCancelled = isCancelledOrder(order);
            const defaultReason = isCancelled ? "order_cancelled" : "order_refunded";
            for (const holdId of holdIds) {
                try {
                    const holdSnap = await holdRef(holdId).get();
                    const hold = holdSnap.exists ? holdSnap.data() || {} : {};
                    if (hold.status === "captured") {
                        await refundCapturedHold({
                            operationId: `wallet_refund_order_${orderId}_${holdId}`,
                            holdId,
                            branchId,
                            orderId,
                            orderIds: [orderId],
                            reason: defaultReason,
                        }, actor);
                        results.push({ holdId, status: "refunded" });
                    } else if (hold.status === "active") {
                        await releaseHold({
                            holdId,
                            operationId: `wallet_release_refund_${orderId}_${holdId}`,
                            branchId,
                            reason: isCancelled ? "order_cancelled_before_capture" : "order_refunded_before_capture",
                        }, actor, "released");
                        results.push({ holdId, status: "released" });
                    } else {
                        results.push({ holdId, status: cleanText(hold.status || "handled", 40) });
                    }
                } catch (error) {
                    results.push({
                        holdId,
                        status: "failed",
                        reason: errorReason(error),
                        message: cleanText(error?.message || "Wallet refund failed", 240),
                    });
                }
            }
            const failed = results.some((item) => item.status === "failed");
            await orderRef.set({
                walletRefundStatus: failed ? "failed" : (isCancelled ? "cancelled_refunded" : "refunded"),
                walletCaptureStatus: failed ? "failed" : (isCancelled ? "cancelled_refunded" : "refunded"),
                walletSettlementResults: results,
                walletCaptureUpdatedAt: FieldValue.serverTimestamp(),
                walletCaptureSource: source,
                walletCaptureLastError: failed
                    ? (results.find((item) => item.status === "failed")?.message || "Wallet refund failed")
                    : FieldValue.delete(),
            }, { merge: true });
            return { orderId, status: failed ? "failed" : "refunded", results };
        }

        if (!isPaidOrder(order)) {
            const released = [];
            for (const holdId of holdIds) {
                try {
                    const result = await releaseHold({
                        holdId,
                        operationId: `wallet_release_order_${orderId}_${holdId}`,
                        branchId,
                        reason: isCancelledOrder(order) ? "order_cancelled_before_capture" : "order_not_paid",
                    }, actor, "released");
                    released.push({ holdId, status: cleanText(result.status || "released", 40) });
                } catch (error) {
                    logger.warn("[Wallet] Failed to release order-linked hold", { orderId, holdId, error: error?.message || error });
                }
            }
            await orderRef.set({
                walletCaptureStatus: "released",
                walletCaptureUpdatedAt: FieldValue.serverTimestamp(),
                walletCaptureSource: source,
                walletSettlementResults: released,
                walletCaptureLastError: FieldValue.delete(),
            }, { merge: true });
            return { orderId, status: "released", released };
        }

        const operations = [];
        const failures = [];
        for (const holdId of holdIds) {
            const operationId = `wallet_capture_order_${orderId}_${holdId}`;
            try {
                await captureHold({
                    operationId,
                    holdId,
                    branchId,
                    orderId,
                    orderIds: [orderId],
                    sourceApp: "pos",
                }, actor, { allowExpired: true });
                operations.push(operationId);
            } catch (error) {
                failures.push({
                    holdId,
                    reason: errorReason(error),
                    message: cleanText(error?.message || "Wallet capture failed", 240),
                });
            }
        }

        const currentAttempts = safeInt(order.walletCaptureAttempts);
        const maxCaptureAttempts = 5;
        const nextAttempts = currentAttempts + 1;
        const nextFailureStatus = nextAttempts >= maxCaptureAttempts ? "permanent_failure" : "failed";

        const update = {
            walletCaptureStatus: failures.length ? nextFailureStatus : "captured",
            walletCaptureAttempts: failures.length ? nextAttempts : currentAttempts,
            walletCaptureUpdatedAt: FieldValue.serverTimestamp(),
            walletCaptureSource: source,
            walletCaptureHoldIds: holdIds,
            walletSettlementResults: failures.length ? failures : holdIds.map((holdId) => ({ holdId, status: "captured" })),
            walletCaptureLastError: failures.length ? failures[0].message : FieldValue.delete(),
        };
        if (operations.length) {
            update.walletCaptureOperationIds = FieldValue.arrayUnion(...operations);
        }
        await orderRef.set(update, { merge: true });
        return { orderId, status: update.walletCaptureStatus, operations, failures };
    }

    async function loadWalletSettingsAllowDisabled(tx = null) {
        const ref = db.collection(CONFIG_COLLECTION).doc(WALLET_SETTINGS);
        const snap = tx ? await tx.get(ref) : await ref.get();
        const data = snap.exists ? snap.data() || {} : {};
        return { ref, exists: snap.exists, data, settings: normalizeSettings(data) };
    }

    async function assertDailyRedeemLimit(tx, walletId, points, settings) {
        if (!settings.maxDailyRedeemPoints) return;
        const since = new Date(Date.now() - 24 * 60 * 60 * 1000);
        const snap = await tx.get(
            db.collection(WALLET_TRANSACTIONS)
                .where("walletId", "==", walletId)
                .where("type", "==", "capture")
                .where("createdAt", ">=", since)
                .limit(100)
        );
        const used = snap.docs.reduce((sum, doc) => sum + Math.abs(safeInt((doc.data() || {}).pointsDelta)), 0);
        if (used + points > settings.maxDailyRedeemPoints) {
            throw new HttpsError("failed-precondition", "Daily wallet redemption limit reached.", {
                reason: "wallet_daily_limit_reached",
                used,
                requested: points,
                limit: settings.maxDailyRedeemPoints,
            });
        }
    }

    async function expireAccountLots(accountRef, settings) {
        return db.runTransaction(async (tx) => {
            const snap = await tx.get(accountRef);
            if (!snap.exists) return { points: 0 };
            const account = normalizeAccountData(snap.data() || {}, snap.id);
            const nowMs = Date.now();
            const lots = Array.isArray(account.expiryLots) ? account.expiryLots : [];
            let expired = 0;
            const remainingLots = [];
            for (const lot of lots) {
                const points = safeInt(lot.pointsRemaining);
                if (points <= 0) continue;
                const expiresAt = toMillis(lot.expiresAt);
                if (expiresAt > 0 && expiresAt <= nowMs) {
                    expired += points;
                } else {
                    remainingLots.push(lot);
                }
            }
            if (expired <= 0) {
                tx.update(accountRef, { nextExpiryAt: nextExpiryDate(remainingLots) || FieldValue.delete() });
                return { points: 0 };
            }
            const expirableAvailable = Math.max(0, account.balancePoints - account.heldPoints);
            const pointsToExpire = Math.min(expired, expirableAvailable);
            const operationId = `wallet_expiry_${accountRef.id}_${new Date().toISOString().slice(0, 10)}`;
            const nextBalance = account.balancePoints - pointsToExpire;
            tx.update(accountRef, {
                balancePoints: nextBalance,
                availablePoints: nextBalance - account.heldPoints,
                expiryLots: remainingLots,
                nextExpiryAt: nextExpiryDate(remainingLots) || FieldValue.delete(),
                lastTransactionAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });
            tx.set(transactionRef(operationId), transactionPayload({
                operationId,
                type: "expiry",
                status: "applied",
                walletId: accountRef.id,
                account,
                actor: systemActor(),
                pointsDelta: -pointsToExpire,
                settings,
                sourceApp: "system",
                reason: "points_expired",
            }), { merge: false });
            return { points: pointsToExpire };
        });
    }
}

function canBypassBranch(role) {
    return ["dev_admin", "super_admin", "superadmin"].includes(role);
}

function canManageWallet(actor) {
    const role = actor.role || "";
    if (["dev_admin", "super_admin", "superadmin", "branch_admin", "branchadmin", "branch_manager", "branchmanager", "manager"].includes(role)) {
        return true;
    }
    return hasPermission(actor.permissions, ["canManageWallet", "wallet", "finance.wallet"]);
}

function canUsePos(actor) {
    const role = String(actor?.role || actor?.roleNormalized || "")
        .trim()
        .toLowerCase()
        .replace(/[\s-]+/g, "_");
    if ([
        "dev_admin", "super_admin", "superadmin",
        "branch_admin", "branchadmin", "branch_manager", "branchmanager", "manager",
    ].includes(role) || isPosRole(role)) {
        return true;
    }
    return hasPosPermission(actor?.permissions);
}

function hasPermission(permissions, keys) {
    const source = permissions && typeof permissions === "object"
        ? (permissions.permissions && typeof permissions.permissions === "object" ? permissions.permissions : permissions)
        : {};
    return keys.some((key) => source[key] === true);
}

function assertActorCanAccessBranch(actor, branchId, action) {
    const normalizedBranch = cleanText(branchId, 120);
    if (!normalizedBranch || actor.kind !== "staff" || canBypassBranch(actor.role || "")) return;
    if (normalizeUnique(actor.branchIds).includes(normalizedBranch)) return;
    throw new ErrorWithReason("You do not have access to this branch.", "branch_denied", "permission-denied");
}

function assertHoldOwnership(hold = {}, actor = {}, action = "wallet_hold_action") {
    if (!actor || actor.kind === "system") return;
    if (actor.kind === "staff") {
        const role = cleanText(actor.role, 80);
        if (["super_admin", "superadmin", "dev_admin"].includes(role)) return;
        const holdBranch = cleanText(hold.branchId, 120);
        if (!holdBranch) return;
        const actorBranches = new Set(normalizeUnique(actor.branchIds));
        if (actorBranches.has(holdBranch)) return;
        throw new ErrorWithReason("You do not have access to this branch wallet hold.", "branch_denied", "permission-denied", { action });
    }
    if (actor.kind === "customer") {
        const actorUid = cleanText(actor.uid, 180);
        const holdActorUid = cleanText(hold.actor?.uid, 180);
        if (holdActorUid && actorUid && holdActorUid === actorUid) return;

        const candidateWallets = [];
        if (actorUid) candidateWallets.push(walletIdFor("uid", actorUid));
        const actorPhone = normalizePhone(actor.phone || actor.auth?.token?.phone_number);
        if (actorPhone) candidateWallets.push(walletIdFor("phone", actorPhone));
        const actorEmail = normalizeEmail(actor.email || actor.auth?.token?.email);
        if (actorEmail) candidateWallets.push(walletIdFor("email", actorEmail));

        if (hold.walletId && candidateWallets.includes(hold.walletId)) return;
        throw new ErrorWithReason("You do not have permission to act on another customer's wallet hold.", "wallet_hold_permission_denied", "permission-denied", { action });
    }
    throw new ErrorWithReason("Unauthorized wallet hold actor.", "wallet_hold_permission_denied", "permission-denied", { action });
}

function assertActorCanAccessWalletAccount(actor, account, action) {
    if (actor.kind !== "staff" || canBypassBranch(actor.role || "")) return;
    const accountBranches = normalizeUnique(account.branchIds);
    if (!accountBranches.length) return;
    const actorBranches = new Set(normalizeUnique(actor.branchIds));
    if (accountBranches.some((branchId) => actorBranches.has(branchId))) return;
    throw new ErrorWithReason("You do not have access to this wallet.", "branch_denied", "permission-denied");
}

function canReverseManualCredit(transaction = {}) {
    return cleanText(transaction.type, 80) === "admin_credit" &&
        cleanText(transaction.status, 80) === "applied" &&
        safeInt(transaction.pointsDelta) > 0 &&
        !cleanText(transaction.reversalTransactionId, 180) &&
        !transaction.reversedAt;
}

function normalizeSettings(raw = {}) {
    const merged = {
        ...DEFAULT_SETTINGS,
        ...(raw && typeof raw === "object" ? raw : {}),
        apps: normalizeApps(raw.apps || DEFAULT_SETTINGS.apps),
    };
    return {
        enabled: merged.enabled === true,
        currency: cleanText(merged.currency || "QAR", 12).toUpperCase() || "QAR",
        pointValueMinor: positiveInt(merged.pointValueMinor, "Point currency value", { min: 1, max: 100000, fallback: DEFAULT_SETTINGS.pointValueMinor }),
        currentRateVersion: positiveInt(merged.currentRateVersion, "Rate version", { min: 1, max: 1000000, fallback: 1 }),
        maxRedeemPercent: positiveInt(merged.maxRedeemPercent, "Max redeem percent", { min: 1, max: 100, fallback: 100 }),
        maxDailyRedeemPoints: nonNegativeInt(merged.maxDailyRedeemPoints, 0),
        minRedeemPoints: positiveInt(merged.minRedeemPoints, "Minimum redeem points", { min: 1, max: 100000000, fallback: 1 }),
        maxRedeemPointsPerOrder: nonNegativeInt(merged.maxRedeemPointsPerOrder, 0),
        holdTtlMinutes: positiveInt(merged.holdTtlMinutes, "Hold duration", { min: 1, max: 60, fallback: 10 }),
        expiryEnabled: merged.expiryEnabled === true,
        expiryDays: nonNegativeInt(merged.expiryDays, 0),
        apps: normalizeApps(merged.apps),
    };
}

function normalizeApps(raw = {}) {
    const source = raw && typeof raw === "object" ? raw : {};
    return {
        admin: source.admin !== false,
        pos: source.pos !== false,
        user_app: source.user_app !== false,
        qr: source.qr === true,
    };
}

function validateRedemptionCaps(points, orderAmountMinor, settings) {
    if (points < settings.minRedeemPoints) {
        throw new ErrorWithReason("Minimum wallet redemption has not been reached.", "wallet_min_redeem_not_met");
    }
    if (settings.maxRedeemPointsPerOrder && points > settings.maxRedeemPointsPerOrder) {
        throw new ErrorWithReason("Wallet redemption exceeds the per-order limit.", "wallet_order_limit_exceeded");
    }
    if (orderAmountMinor > 0 && settings.maxRedeemPercent < 100) {
        const maxValueMinor = Math.floor((orderAmountMinor * settings.maxRedeemPercent) / 100);
        if (pointsToMinor(points, settings) > maxValueMinor) {
            throw new ErrorWithReason("Wallet redemption exceeds the allowed percentage for this order.", "wallet_percent_limit_exceeded");
        }
    }
}

function assertAppAllowed(settings, sourceApp) {
    const app = cleanText(sourceApp || "", 60).toLowerCase();
    const key = app === "user" ? "user_app" : app;
    if (settings.apps[key] === false) {
        throw new ErrorWithReason("Wallet is not enabled for this app.", "wallet_app_disabled");
    }
}

class ErrorWithReason extends Error {
    constructor(message, reason, code = "failed-precondition") {
        super(message);
        if (WalletHttpsErrorClass) {
            return new WalletHttpsErrorClass(code, message, { reason });
        }
        this.reason = reason;
        this.code = code;
    }
}

function walletIdFor(type, value) {
    const hash = crypto.createHash("sha256").update(`${type}:${value}`).digest("hex").slice(0, 40);
    return `${type}_${hash}`;
}

function walletBalanceResponse(account, settings) {
    return {
        walletId: account.walletId,
        customerKey: account.customerKey,
        displayName: account.displayName,
        normalizedPhone: account.normalizedPhone,
        email: account.email,
        balancePoints: account.balancePoints,
        heldPoints: account.heldPoints,
        availablePoints: availablePoints(account),
        status: account.status,
        currency: settings.currency,
        pointValueMinor: settings.pointValueMinor,
        rateVersion: settings.currentRateVersion,
        balanceValueMinor: pointsToMinor(account.balancePoints, settings),
        availableValueMinor: pointsToMinor(availablePoints(account), settings),
        settings,
    };
}

function emptyAccount(identity, branchIds = []) {
    return {
        walletId: identity.walletId,
        customerKey: identity.customerKey,
        identityType: identity.identityType || "",
        normalizedPhone: identity.normalizedPhone || "",
        email: identity.email || "",
        linkedUid: identity.uid || "",
        displayName: identity.displayName || "Customer",
        balancePoints: 0,
        heldPoints: 0,
        availablePoints: 0,
        status: "active",
        branchIds: normalizeUnique(branchIds),
        expiryLots: [],
    };
}

function normalizeAccountData(data, walletId) {
    const balancePoints = safeInt(data.balancePoints);
    const heldPoints = safeInt(data.heldPoints);
    return {
        walletId,
        customerKey: cleanText(data.customerKey, 220),
        identityType: cleanText(data.identityType, 30),
        normalizedPhone: normalizePhone(data.normalizedPhone || data.phone),
        email: normalizeEmail(data.email),
        linkedUid: cleanText(data.linkedUid || data.uid, 128),
        displayName: cleanText(data.displayName || data.name || "Customer", 120),
        balancePoints,
        heldPoints,
        availablePoints: Math.max(0, balancePoints - heldPoints),
        status: cleanText(data.status || "active", 40),
        branchIds: normalizeUnique(data.branchIds),
        expiryLots: Array.isArray(data.expiryLots) ? data.expiryLots.map(normalizeLot).filter((lot) => lot.pointsRemaining > 0) : [],
    };
}

function normalizeLot(lot = {}) {
    return {
        lotId: cleanText(lot.lotId, 180),
        pointsRemaining: safeInt(lot.pointsRemaining),
        sourceOperationId: cleanText(lot.sourceOperationId, 180),
        createdAt: lot.createdAt || null,
        expiresAt: lot.expiresAt || null,
    };
}

function addExpiryLot(lots, operationId, points, settings) {
    const next = Array.isArray(lots) ? lots.map(normalizeLot).filter((lot) => lot.pointsRemaining > 0) : [];
    if (settings.expiryEnabled && settings.expiryDays > 0) {
        next.push({
            lotId: safeDocId(`lot_${operationId}`, "lot"),
            sourceOperationId: operationId,
            pointsRemaining: points,
            createdAt: new Date(),
            expiresAt: new Date(Date.now() + settings.expiryDays * 24 * 60 * 60 * 1000),
        });
    }
    return compactLots(next);
}

function consumeExpiryLots(lots, points) {
    let remaining = points;
    const consumed = [];
    const sorted = compactLots(Array.isArray(lots) ? lots.map(normalizeLot) : []);
    const next = [];
    for (const lot of sorted) {
        if (remaining <= 0) {
            next.push(lot);
            continue;
        }
        const take = Math.min(lot.pointsRemaining, remaining);
        remaining -= take;
        consumed.push({ lotId: lot.lotId, points: take });
        const left = lot.pointsRemaining - take;
        if (left > 0) next.push({ ...lot, pointsRemaining: left });
    }
    return { lots: compactLots(next), consumed, remaining };
}

function compactLots(lots) {
    return lots
        .filter((lot) => safeInt(lot.pointsRemaining) > 0)
        .sort((a, b) => {
            const aMs = toMillis(a.expiresAt) || Number.MAX_SAFE_INTEGER;
            const bMs = toMillis(b.expiresAt) || Number.MAX_SAFE_INTEGER;
            return aMs - bMs;
        })
        .slice(0, 200);
}

function nextExpiryDate(lots) {
    const ms = compactLots(lots)
        .map((lot) => toMillis(lot.expiresAt))
        .filter((value) => value > 0)
        .sort((a, b) => a - b)[0];
    return ms ? new Date(ms) : null;
}

function transactionPayload({
    operationId,
    type,
    status,
    walletId,
    account,
    actor,
    branchId = "",
    pointsDelta = 0,
    heldDelta = 0,
    settings,
    holdId = "",
    sourceApp = "admin",
    orderId = "",
    orderIds = [],
    reason = "",
    metadata = {},
}) {
    const valueMinor = pointsToMinor(Math.abs(pointsDelta || heldDelta || 0), settings);
    return {
        operationId: safeDocId(operationId, "wallet_op"),
        type,
        status,
        walletId,
        customerKey: cleanText(account.customerKey, 220),
        customerName: cleanText(account.displayName, 120),
        customerPhone: normalizePhone(account.normalizedPhone),
        customerEmail: normalizeEmail(account.email),
        pointsDelta,
        heldDelta,
        valueMinor,
        currency: settings.currency,
        pointValueMinor: settings.pointValueMinor,
        rateVersion: settings.currentRateVersion,
        branchId: cleanText(branchId, 120),
        branchIds: branchId ? [cleanText(branchId, 120)] : [],
        holdId: cleanText(holdId, 180),
        sourceApp: cleanText(sourceApp, 60),
        orderId: cleanText(orderId, 180),
        orderIds: normalizeUnique(orderIds),
        reason: cleanText(reason, 500),
        metadata: safeMap(metadata),
        actor: actorSnapshot(actor),
        actorId: actor.id,
        actorUid: actor.uid,
        createdAt: new Date(),
    };
}

function actorSnapshot(actor) {
    return {
        kind: actor.kind || "staff",
        id: cleanText(actor.id, 180),
        uid: cleanText(actor.uid, 180),
        name: cleanText(actor.name, 120),
        email: cleanText(actor.email, 254),
        role: cleanText(actor.role, 80),
    };
}

function systemActor() {
    return {
        kind: "system",
        id: "system",
        uid: "system",
        name: "System",
        email: "",
        role: "system",
        branchIds: [],
        permissions: {},
    };
}

function pointsToMinor(points, settings) {
    return safeInt(points) * safeInt(settings.pointValueMinor);
}

function availablePoints(account) {
    return Math.max(0, safeInt(account.balancePoints) - safeInt(account.heldPoints));
}

function walletHoldIdsFromOrder(order = {}) {
    const ids = new Set();
    const visit = (value) => {
        if (!value) return;
        if (Array.isArray(value)) {
            value.forEach(visit);
            return;
        }
        if (typeof value === "object") {
            const holdId = cleanText(value.walletHoldId || value.holdId, 180);
            if (holdId) ids.add(holdId);
            visit(value.paymentParts);
            visit(value.payments);
            visit(value.splits);
            visit(value.payment);
            return;
        }
        const text = cleanText(value, 180);
        if (text) ids.add(text);
    };
    visit(order.walletHoldIds);
    visit(order.walletCaptureHoldIds);
    visit(order.walletHoldId);
    visit(order.paymentParts);
    visit(order.payments);
    visit(order.payment);
    return [...ids].sort();
}

function isPaidOrder(order = {}) {
    const paymentStatus = cleanText(order.paymentStatus, 60).toLowerCase();
    return order.isPaid === true ||
        paymentStatus === "paid" ||
        paymentStatus === "settled" ||
        safeInt(order.paidAmount || order.amountPaid || order.collectedAmount) > 0;
}

function isCancelledOrder(order = {}) {
    const status = cleanText(order.status || order.orderStatus, 60).toLowerCase();
    return ["cancelled", "canceled", "voided", "rejected", "force_cleared"].includes(status);
}

function isRefundedOrder(order = {}) {
    const status = cleanText(order.status || order.orderStatus, 60).toLowerCase();
    return status === "refunded" || cleanText(order.refundStatus, 60).toLowerCase() === "approved";
}

function firstFrom(value) {
    return Array.isArray(value) && value.length ? value[0] : "";
}

function errorReason(error) {
    return cleanText(error?.details?.reason || error?.code || error?.reason || "wallet_capture_failed", 120);
}

function requiredOperationId(value) {
    const id = safeDocId(value, "");
    if (!id || id.length < 8) {
        throw new ErrorWithReason("A valid operation id is required.", "wallet_operation_id_required");
    }
    return id;
}

function safeDocId(value, fallback) {
    const cleaned = cleanText(value, 220).replace(/[^a-zA-Z0-9_.:-]/g, "_");
    return cleaned || fallback;
}

function signedInt(value, label) {
    const n = Number(value);
    if (!Number.isInteger(n) || Math.abs(n) > 1000000000) {
        throw new ErrorWithReason(`${label} must be a whole number.`, "wallet_invalid_points");
    }
    return n;
}

function positiveInt(value, label, options = {}) {
    const { min = 1, max = 1000000000, fallback } = options;
    if ((value === undefined || value === null || value === "") && fallback !== undefined) {
        return fallback;
    }
    const n = Number(value);
    if (!Number.isInteger(n) || n < min || n > max) {
        throw new ErrorWithReason(`${label} must be a whole number between ${min} and ${max}.`, "wallet_invalid_integer");
    }
    return n;
}

function nonNegativeInt(value, fallback = 0) {
    if (value === undefined || value === null || value === "") return fallback;
    const n = Number(value);
    if (!Number.isInteger(n) || n < 0 || n > 1000000000) return fallback;
    return n;
}

function safeInt(value) {
    const n = Number(value);
    return Number.isFinite(n) ? Math.trunc(n) : 0;
}

function cleanText(value, max = 120) {
    const text = value === undefined || value === null ? "" : String(value).trim();
    return text.length > max ? text.slice(0, max) : text;
}

function normalizeEmail(value) {
    const email = cleanText(value, 254).toLowerCase();
    return /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email) ? email : "";
}

function normalizePhone(value) {
    const phone = cleanText(value, 40).replace(/[^0-9+]/g, "");
    return phone.replace(/^\+/, "").length >= 7 ? phone : "";
}

function normalizeUnique(value) {
    if (Array.isArray(value)) {
        return [...new Set(value.map((item) => cleanText(item, 160)).filter(Boolean))].sort();
    }
    const single = cleanText(value, 160);
    return single ? [single] : [];
}

function safeMap(value) {
    if (!value || typeof value !== "object" || Array.isArray(value)) return {};
    const out = {};
    for (const [key, raw] of Object.entries(value)) {
        if (["string", "number", "boolean"].includes(typeof raw) || raw === null) {
            out[cleanText(key, 80)] = raw;
        } else if (Array.isArray(raw)) {
            out[cleanText(key, 80)] = raw.slice(0, 25).map((entry) => cleanText(entry, 200));
        }
    }
    return out;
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

function safeFirestoreValue(value) {
    if (value === null || value === undefined) return value;
    if (typeof value?.toDate === "function") return value.toDate().toISOString();
    if (value instanceof Date) return value.toISOString();
    if (Array.isArray(value)) return value.map(safeFirestoreValue);
    if (typeof value === "object") {
        return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, safeFirestoreValue(item)]));
    }
    return value;
}

module.exports = {
    registerWalletFunctions,
    __private: {
        normalizeSettings,
        walletIdFor,
        consumeExpiryLots,
        addExpiryLot,
        pointsToMinor,
        normalizePhone,
        normalizeEmail,
        walletHoldIdsFromOrder,
        isPaidOrder,
        canReverseManualCredit,
        assertHoldOwnership,
        canUsePos,
    },
};
