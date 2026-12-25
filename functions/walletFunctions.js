const crypto = require("node:crypto");
const { isPosRole, hasPosPermission, isActiveStaff } = require("./posRoleAccess");

const WALLET_ACCOUNTS = "wallet_accounts";
const WALLET_TRANSACTIONS = "wallet_transactions";
const WALLET_HOLDS = "wallet_holds";
const WALLET_SETTINGS = "wallet_settings";
const CONFIG_COLLECTION = "config";
const AUDIT_LOGS = "audit_logs";
const APP_NOTIFICATIONS = "app_notifications";
const MAX_NON_SUPER_ADMIN_ADJUST_POINTS = 10000;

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
let WalletFieldValue = null;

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
    WalletFieldValue = FieldValue;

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
        return selectAndVerifyWalletIdentity(input, actor, { allowCreate, requireSelfForCustomer });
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
            if (rateChanged && !canBypassBranch(actor.role)) {
                throw new HttpsError("permission-denied", "Only super admins can change point currency value.", {
                    reason: "wallet_rate_change_super_admin_only",
                });
            }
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
            const auditRef = db.collection(AUDIT_LOGS).doc(`wallet_settings_${Date.now()}_${crypto.randomBytes(4).toString("hex")}`);
            tx.set(auditRef, {
                action: "wallet_update_settings",
                resource: `${CONFIG_COLLECTION}/${WALLET_SETTINGS}`,
                before: current,
                after: settings,
                rateChanged,
                actor: actorSnapshot(actor),
                actorId: actor.id,
                actorUid: actor.uid,
                createdAt: FieldValue.serverTimestamp(),
                immutable: true,
            });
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
        const payload = request.data || {};
        const branchId = cleanText(payload.branchId, 120);
        const actor = await actorFromRequest(request, { branchId, action: "wallet_get_balance", allowCustomer: true });
        if (actor.kind === "staff") {
            requireWalletSettingsReader(actor, "wallet_get_balance");
        }
        const identity = await resolveWalletIdentity(payload, actor, { requireSelfForCustomer: actor.kind === "customer" });
        const settings = (await loadWalletSettings()).settings;
        const accountSnap = await walletAccountRef(identity.walletId).get();
        const account = accountSnap.exists
            ? normalizeAccountData(accountSnap.data() || {}, identity.walletId)
            : emptyAccount(identity, []);
        if (actor.kind === "staff" && accountSnap.exists) {
            assertActorCanAccessWalletAccount(actor, account, "wallet_get_balance");
        }
        return walletBalanceResponse(account, settings);
    });

    exports.walletAdminAdjustPoints = onCall(walletRuntimeOptions, async (request) => {
        await requireWalletFeature("walletAdminAdjustPoints");
        const payload = request.data || {};
        const branchId = cleanText(payload.branchId, 120);
        const actor = await actorFromRequest(request, { branchId, action: "wallet_admin_adjust" });
        requireManager(actor, "wallet_admin_adjust");
        if (!canBypassBranch(actor.role) && !branchId) {
            throw new HttpsError("invalid-argument", "Branch ID is required for wallet adjustments.", {
                reason: "branch_required",
            });
        }
        const operationId = requiredOperationId(payload.operationId);
        const pointsDelta = signedInt(payload.pointsDelta, "Point adjustment");
        if (pointsDelta === 0) {
            throw new HttpsError("invalid-argument", "Point adjustment cannot be zero.", {
                reason: "wallet_adjustment_zero",
            });
        }
        if (!canBypassBranch(actor.role) && Math.abs(pointsDelta) > MAX_NON_SUPER_ADMIN_ADJUST_POINTS) {
            throw new HttpsError("permission-denied", `Adjustment exceeds per-call limit of ${MAX_NON_SUPER_ADMIN_ADJUST_POINTS} points for non-super-admins.`, {
                reason: "wallet_adjustment_cap_exceeded",
                limit: MAX_NON_SUPER_ADMIN_ADJUST_POINTS,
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
            if (existing.exists) {
                const exData = existing.data() || {};
                if (cleanText(exData.walletId, 180) !== identity.walletId) {
                    throw new HttpsError("already-exists", "Operation ID already used for a different wallet.", {
                        reason: "wallet_operation_id_collision",
                    });
                }
                const exBranch = cleanText(exData.branchId, 120);
                if (exBranch && actor.kind === "staff" && !canBypassBranch(actor.role)) {
                    assertActorCanAccessBranch(actor, exBranch, "wallet_admin_adjust");
                }
                return exData;
            }
            const account = await readAccount(tx, identity, {
                createIfMissing: true,
                branchIds: branchId ? [branchId] : actor.branchIds,
            });
            if (account.exists) {
                assertActorCanAccessWalletAccount(actor, account.data, "wallet_admin_adjust");
            }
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
            const auditRef = db.collection(AUDIT_LOGS).doc(`wallet_adj_${safeDocId(operationId, "op")}`);
            tx.set(auditRef, {
                action: "wallet_admin_adjust_points",
                operationId: safeDocId(operationId, "wallet_op"),
                walletId: identity.walletId,
                branchId,
                pointsDelta,
                balanceBefore: account.data.balancePoints,
                balanceAfter: nextBalance,
                reason,
                actor: actorSnapshot(actor),
                actorId: actor.id,
                actorUid: actor.uid,
                createdAt: FieldValue.serverTimestamp(),
                immutable: true,
            });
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
        const startAfterDocId = cleanText(payload.startAfterDocId, 180);
        let listQuery = db.collection(WALLET_TRANSACTIONS)
            .where("walletId", "==", identity.walletId)
            .orderBy("createdAt", "desc");
        if (startAfterDocId) {
            const cursorSnap = await db.collection(WALLET_TRANSACTIONS).doc(startAfterDocId).get();
            if (cursorSnap.exists && cleanText((cursorSnap.data() || {}).walletId, 180) === identity.walletId) {
                listQuery = listQuery.startAfter(cursorSnap);
            }
        }
        const snap = await listQuery.limit(200).get();
        const rows = snap.docs
            .map((doc) => ({ id: doc.id, ...(doc.data() || {}) }))
            .filter((row) => !typeFilter || cleanText(row.type, 60).toLowerCase() === typeFilter)
            .filter((row) => !statusFilter || cleanText(row.status, 60).toLowerCase() === statusFilter)
            .sort((a, b) => (toMillis(b.createdAt) || safeInt(b.createdAtMs)) - (toMillis(a.createdAt) || safeInt(a.createdAtMs)))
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
            if (existing.exists) {
                const exData = existing.data() || {};
                if (cleanText(exData.reversalOfTransactionId, 180) !== transactionId) {
                    throw new HttpsError("already-exists", "Operation ID already used for a different reversal.", {
                        reason: "wallet_operation_id_collision",
                    });
                }
                const exBranch = cleanText(exData.branchId, 120);
                if (exBranch && actor.kind === "staff" && !canBypassBranch(actor.role)) {
                    assertActorCanAccessBranch(actor, exBranch, "wallet_reverse_adjustment");
                }
                return exData;
            }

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
                        consumedExpiryLots: consumed.consumed || [],
                    },
                }),
                reversalOfTransactionId: transactionId,
            };
            tx.update(walletAccountRef(walletId), {
                balancePoints: nextBalance,
                availablePoints: Math.max(0, nextBalance - account.heldPoints),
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
        if (actor.kind === "staff" && !branchId && !canBypassBranch(actor.role)) {
            throw new HttpsError("invalid-argument", "Branch ID is required for staff wallet holds.", {
                reason: "wallet_branch_required",
            });
        }
        const operationId = requiredOperationId(payload.operationId);
        const points = positiveInt(payload.points, "Redeem points");
        const clientOrderAmountMinor = nonNegativeInt(payload.orderAmountMinor, 0);
        const requestedOrderId = cleanText(payload.orderId || payload.orderDraftId, 180);
        const sourceApp = resolveHoldSourceApp(payload.sourceApp, actor);
        const identity = await resolveWalletIdentity(payload.customer || payload, actor, { requireSelfForCustomer: actor.kind === "customer" });

        return db.runTransaction(async (tx) => {
            const settings = (await loadWalletSettings(tx)).settings;
            assertAppAllowed(settings, sourceApp);
            const opRef = transactionRef(operationId);
            const existing = await tx.get(opRef);
            if (existing.exists) {
                const exData = existing.data() || {};
                if (cleanText(exData.walletId, 180) !== identity.walletId) {
                    throw new HttpsError("already-exists", "Operation ID already used for a different wallet.", {
                        reason: "wallet_operation_id_collision",
                    });
                }
                const exBranch = cleanText(exData.branchId, 120);
                if (exBranch && actor.kind === "staff" && !canBypassBranch(actor.role)) {
                    assertActorCanAccessBranch(actor, exBranch, "wallet_create_hold");
                }
                return exData;
            }

            let authoritativeOrderAmountMinor = clientOrderAmountMinor;
            if (requestedOrderId) {
                const orderSnap = await tx.get(db.collection("Orders").doc(requestedOrderId));
                if (orderSnap.exists) {
                    const orderData = orderSnap.data() || {};
                    const orderBranch = cleanText(orderData.branchId || firstFrom(orderData.branchIds), 120);
                    if (branchId && orderBranch && orderBranch !== branchId && (actor.kind !== "staff" || !canBypassBranch(actor.role))) {
                        throw new HttpsError("permission-denied", "Order does not belong to this branch.", {
                            reason: "branch_denied",
                        });
                    }
                    if (actor.kind === "customer") {
                        verifyHoldMatchesOrder({ walletId: identity.walletId, branchId: orderBranch }, orderData, requestedOrderId);
                    }
                    const serverTotal = positiveAmount(
                        orderData.totalAmount ?? orderData.grandTotal ?? orderData.total ?? orderData.amount
                    );
                    if (serverTotal > 0) {
                        const orderCurr = cleanText(orderData.currency || settings.currency || "QAR", 10).toUpperCase();
                        const divisor = currencyMinorDivisor(orderCurr);
                        authoritativeOrderAmountMinor = Math.round(serverTotal * divisor);
                    }
                }
            }
            validateRedemptionCaps(points, authoritativeOrderAmountMinor, settings);

            const account = await readAccount(tx, identity, { createIfMissing: false });
            if (!account.exists) {
                throw new HttpsError("not-found", "Wallet not found for this customer.", {
                    reason: "wallet_not_found",
                });
            }
            if (actor.kind === "staff") {
                assertActorCanAccessWalletAccount(actor, account.data, "wallet_create_hold");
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

            const derivedHoldId = safeDocId(operationId, "wallet_hold");
            const requestedHoldId = payload.holdId ? safeDocId(payload.holdId, "") : "";
            const holdId = requestedHoldId && requestedHoldId === derivedHoldId ? requestedHoldId : derivedHoldId;
            const existingHold = await tx.get(holdRef(holdId));
            if (existingHold.exists) {
                const existingHoldData = existingHold.data() || {};
                if (cleanText(existingHoldData.operationId, 220) !== operationId) {
                    throw new HttpsError("already-exists", "Wallet hold id collides with an existing hold.", {
                        reason: "wallet_hold_id_collision",
                    });
                }
                return {
                    ...existingHoldData,
                    holdId,
                    points: safeInt(existingHoldData.points),
                    valueMinor: safeInt(existingHoldData.valueMinor),
                    expiresAt: existingHoldData.expiresAt ? new Date(toMillis(existingHoldData.expiresAt)).toISOString() : null,
                };
            }
            if (requestedHoldId && requestedHoldId !== holdId) {
                const customHoldSnap = await tx.get(holdRef(requestedHoldId));
                if (customHoldSnap.exists && cleanText((customHoldSnap.data() || {}).operationId, 220) !== operationId) {
                    throw new HttpsError("already-exists", "Requested wallet hold id is already in use.", {
                        reason: "wallet_hold_id_collision",
                    });
                }
            }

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
                orderDraftId: cleanText(payload.orderDraftId || payload.orderId, 160),
                sourceApp,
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
                    orderAmountMinor: authoritativeOrderAmountMinor,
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
        // Settlement/capture of an existing hold must remain allowed even if finance.wallet
        // is turned off mid-checkout so customer points are never stranded.
        const payload = request.data || {};
        const actor = await actorFromRequest(request, { branchId: cleanText(payload.branchId, 120), action: "wallet_capture", allowCustomer: true });
        requireWalletPaymentActor(actor, "wallet_capture");
        const orderId = cleanText(payload.orderId, 180);
        let orderContext = null;
        if (orderId) {
            const orderSnap = await db.collection("Orders").doc(orderId).get();
            if (orderSnap.exists) {
                orderContext = { orderId, order: orderSnap.data() || {} };
            }
        }
        return captureHold(payload, actor, { orderContext });
    });

    async function captureHold(payload, actor, options = {}) {
        const { allowExpired = false, orderContext = null } = options;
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
            if (existing.exists) {
                const exData = existing.data() || {};
                if (cleanText(exData.holdId, 180) !== holdId) {
                    throw new HttpsError("already-exists", "Operation ID already used for a different hold.", {
                        reason: "wallet_operation_id_collision",
                    });
                }
                assertHoldOwnership(exData, actor, "wallet_capture");
                return exData;
            }
            const holdSnap = await tx.get(holdRef(holdId));
            if (!holdSnap.exists) {
                throw new HttpsError("not-found", "Wallet hold was not found.", {
                    reason: "wallet_hold_not_found",
                });
            }
            const hold = holdSnap.data() || {};
            assertHoldOwnership(hold, actor, "wallet_capture");
            if (orderContext && orderContext.order) {
                verifyHoldMatchesOrder(hold, orderContext.order, orderContext.orderId || payload.orderId || "");
            }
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
                availablePoints: Math.max(0, nextBalance - nextHeld),
                expiryLots: consumed.lots,
                nextExpiryAt: nextExpiryDate(consumed.lots) || FieldValue.delete(),
                lastTransactionAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });
            const captureOrderId = cleanText(payload.orderId || hold.orderId, 180);
            tx.update(holdRef(holdId), {
                status: "captured",
                capturedAt: FieldValue.serverTimestamp(),
                captureOperationId: operationId,
                orderId: captureOrderId,
                orderIds: normalizeIdList(payload.orderIds),
                updatedAt: FieldValue.serverTimestamp(),
            });
            if (captureOrderId) {
                const orderRef = db.collection("Orders").doc(captureOrderId);
                const orderSnap = await tx.get(orderRef);
                if (orderSnap.exists) {
                    tx.update(orderRef, {
                        walletCaptureStatus: "captured",
                        walletCapturedAt: FieldValue.serverTimestamp(),
                    });
                }
            }
            tx.set(opRef, transaction);
            return transaction;
        });
    }

    exports.walletReleaseRedemptionHold = onCall(walletRuntimeOptions, async (request) => {
        // Allow releasing an in-flight hold even when finance.wallet is disabled mid-hold.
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
            if (existing.exists) {
                const exData = existing.data() || {};
                if (cleanText(exData.holdId, 180) !== holdId) {
                    throw new HttpsError("already-exists", "Operation ID already used for a different hold.", {
                        reason: "wallet_operation_id_collision",
                    });
                }
                assertHoldOwnership(exData, actor, "wallet_release_hold");
                return exData;
            }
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
            const lockedSettings = {
                ...settings,
                currency: hold.currency || settings.currency,
                pointValueMinor: safeInt(hold.pointValueMinor) || settings.pointValueMinor,
                currentRateVersion: safeInt(hold.rateVersion) || settings.currentRateVersion,
            };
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
                settings: lockedSettings,
                holdId,
                sourceApp: cleanText(hold.sourceApp || payload.sourceApp || "pos", 60),
                reason: cleanText(payload.reason || status, 300),
            });
            if (account) {
                const nextHeld = Math.max(0, account.heldPoints - points);
                tx.update(walletAccountRef(hold.walletId), {
                    heldPoints: nextHeld,
                    availablePoints: Math.max(0, account.balancePoints - nextHeld),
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
        // Allow refunding already-captured holds even if finance.wallet was disabled later.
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
            if (existing.exists) {
                const exData = existing.data() || {};
                if (cleanText(exData.holdId, 180) !== originalHoldId) {
                    throw new HttpsError("already-exists", "Operation ID already used for a different hold refund.", {
                        reason: "wallet_operation_id_collision",
                    });
                }
                assertHoldOwnership(exData, actor, "wallet_refund");
                return exData;
            }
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
            if (capturedPoints > 0 && alreadyRefunded >= capturedPoints) {
                return {
                    ok: true,
                    status: "already_refunded",
                    holdId: originalHoldId,
                    walletId: hold.walletId,
                    refundedPoints: alreadyRefunded,
                };
            }
            const refundOrderId = cleanText(payload.orderId || hold.orderId, 180);
            const refundedByOrder = hold.refundedByOrder && typeof hold.refundedByOrder === "object"
                ? { ...hold.refundedByOrder }
                : {};
            if (refundOrderId && safeInt(refundedByOrder[refundOrderId]) > 0 && payload.points !== undefined) {
                return {
                    ok: true,
                    status: "already_refunded_for_order",
                    holdId: originalHoldId,
                    orderId: refundOrderId,
                    refundedPoints: safeInt(refundedByOrder[refundOrderId]),
                };
            }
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
            let consumedLotsForRefund = [];
            if (hold.captureOperationId) {
                const captureTxSnap = await tx.get(transactionRef(hold.captureOperationId));
                if (captureTxSnap.exists) {
                    const metaConsumed = captureTxSnap.data()?.metadata?.consumedExpiryLots;
                    if (Array.isArray(metaConsumed)) {
                        consumedLotsForRefund = metaConsumed;
                    }
                }
            }
            const lockedSettings = {
                ...settings,
                currency: hold.currency || settings.currency,
                pointValueMinor: safeInt(hold.pointValueMinor) || settings.pointValueMinor,
                currentRateVersion: safeInt(hold.rateVersion) || settings.currentRateVersion,
            };
            const nextBalance = account.data.balancePoints + requested;
            const lots = restoreExpiryLots(
                account.data.expiryLots,
                operationId,
                requested,
                lockedSettings,
                consumedLotsForRefund,
                hold.capturedAt
            );
            const transaction = transactionPayload({
                operationId,
                type: "refund",
                status: "applied",
                walletId: hold.walletId,
                account: account.data,
                actor,
                branchId: branchId || cleanText(hold.branchId, 120),
                pointsDelta: requested,
                settings: lockedSettings,
                holdId: originalHoldId,
                sourceApp: "admin",
                orderId: refundOrderId,
                orderIds: normalizeIdList(payload.orderIds || hold.orderIds),
                reason: cleanText(payload.reason || "Wallet refund", 300),
            });
            tx.update(account.ref, {
                balancePoints: nextBalance,
                availablePoints: Math.max(0, nextBalance - account.data.heldPoints),
                expiryLots: lots,
                nextExpiryAt: nextExpiryDate(lots) || FieldValue.delete(),
                lastTransactionAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });
            if (refundOrderId) {
                refundedByOrder[refundOrderId] = safeInt(refundedByOrder[refundOrderId]) + requested;
            }
            tx.update(holdRef(originalHoldId), {
                refundedPoints: alreadyRefunded + requested,
                refundedByOrder,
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
        const errors = [];
        const safeDiagQuery = async (label, promise) => {
            try {
                return await promise;
            } catch (error) {
                const msg = cleanText(error?.message || String(error), 240);
                logger.warn("[Wallet] Diagnostics query failed", { label, error: msg });
                errors.push({ query: label, error: msg });
                return { size: 0, docs: [] };
            }
        };
        const [activeHolds, expiredHolds, blockedAccounts, recentFailures, pendingCaptureOrders, failedCaptureOrders, permanentFailureOrders] = await Promise.all([
            safeDiagQuery("activeHolds", db.collection(WALLET_HOLDS).where("status", "==", "active").limit(50).get()),
            safeDiagQuery("expiredHolds", db.collection(WALLET_HOLDS).where("status", "==", "active").where("expiresAt", "<=", now).limit(50).get()),
            safeDiagQuery("blockedAccounts", db.collection(WALLET_ACCOUNTS).where("status", "==", "blocked").limit(50).get()),
            safeDiagQuery("recentFailures", db.collection(WALLET_TRANSACTIONS).where("status", "in", ["failed", "rejected"]).limit(50).get()),
            safeDiagQuery("pendingCaptureOrders", db.collection("Orders").where("walletCaptureStatus", "==", "pending").limit(50).get()),
            safeDiagQuery("failedCaptureOrders", db.collection("Orders").where("walletCaptureStatus", "==", "failed").limit(50).get()),
            safeDiagQuery("permanentFailureOrders", db.collection("Orders").where("walletCaptureStatus", "==", "permanent_failure").limit(50).get()),
        ]);
        return {
            activeHolds: activeHolds.size || activeHolds.docs.length,
            staleHolds: expiredHolds.size || expiredHolds.docs.length,
            blockedAccounts: blockedAccounts.size || blockedAccounts.docs.length,
            failedTransactions: recentFailures.size || recentFailures.docs.length,
            pendingCaptureOrders: pendingCaptureOrders.size || pendingCaptureOrders.docs.length,
            failedCaptureOrders: failedCaptureOrders.size || failedCaptureOrders.docs.length,
            permanentFailureOrders: permanentFailureOrders.size || permanentFailureOrders.docs.length,
            staleHoldRows: expiredHolds.docs.map((doc) => ({ id: doc.id, ...safeFirestoreValue(doc.data()) })),
            pendingCaptureRows: pendingCaptureOrders.docs.map((doc) => ({
                id: doc.id,
                walletHoldIds: walletHoldIdsFromOrder(doc.data() || {}),
                walletCaptureStatus: cleanText((doc.data() || {}).walletCaptureStatus, 40),
            })),
            permanentFailureRows: permanentFailureOrders.docs.map((doc) => ({
                id: doc.id,
                walletHoldIds: walletHoldIdsFromOrder(doc.data() || {}),
                walletCaptureLastError: cleanText((doc.data() || {}).walletCaptureLastError, 240),
            })),
            errors,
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
            return settleWalletOrder(after.ref, orderId, data, "order_trigger");
        }
    );

    exports.walletHoldCleanupSweep = onSchedule(
        walletScheduleOptions("every 10 minutes"),
        async () => {
            const now = new Date(Date.now() - 2 * 60 * 1000);
            const snap = await db.collection(WALLET_HOLDS)
                .where("status", "==", "active")
                .where("expiresAt", "<=", now)
                .limit(100)
                .get();
            let released = 0;
            for (const doc of snap.docs) {
                try {
                    const holdData = doc.data() || {};
                    const [byArray, bySingle, byCaptureArray, directOrderSnap] = await Promise.all([
                        db.collection("Orders").where("walletHoldIds", "array-contains", doc.id).limit(5).get(),
                        db.collection("Orders").where("walletHoldId", "==", doc.id).limit(5).get().catch(() => ({ docs: [] })),
                        db.collection("Orders").where("walletCaptureHoldIds", "array-contains", doc.id).limit(5).get().catch(() => ({ docs: [] })),
                        holdData.orderId
                            ? db.collection("Orders").doc(cleanText(holdData.orderId, 180)).get().catch(() => null)
                            : Promise.resolve(null),
                    ]);
                    const candidateDocs = new Map();
                    for (const orderSnap of [...byArray.docs, ...bySingle.docs, ...byCaptureArray.docs]) {
                        candidateDocs.set(orderSnap.id, orderSnap);
                    }
                    if (directOrderSnap && directOrderSnap.exists) {
                        candidateDocs.set(directOrderSnap.id, directOrderSnap);
                    }
                    const paidLinkedOrder = [...candidateDocs.values()].find((orderDoc) => {
                        const orderData = orderDoc.data() || {};
                        return walletHoldIdsFromOrder(orderData).includes(doc.id) &&
                            isPaidOrder(orderData) &&
                            !isRefundedOrder(orderData) &&
                            !isCancelledOrder(orderData);
                    });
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
                }, actor, { allowExpired: true, orderContext: { orderId, order } });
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
        if (failures.length && nextFailureStatus === "permanent_failure") {
            const alertMessage = `Wallet capture permanently failed for order ${orderId} after ${nextAttempts} attempts: ${failures[0].message}`;
            logger.error("[Wallet] Permanent capture failure", { orderId, branchId, failures });
            await Promise.allSettled([
                db.collection(AUDIT_LOGS).add({
                    action: "wallet_capture_permanent_failure",
                    orderId,
                    branchId,
                    holdIds,
                    attempts: nextAttempts,
                    failures,
                    createdAt: FieldValue.serverTimestamp(),
                    immutable: true,
                }),
                db.collection(APP_NOTIFICATIONS).add({
                    type: "wallet_capture_permanent_failure",
                    severity: "critical",
                    title: "Wallet Capture Permanent Failure",
                    message: alertMessage,
                    orderId,
                    branchId,
                    read: false,
                    createdAt: FieldValue.serverTimestamp(),
                }),
            ]);
        }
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
        const nowMs = Date.now();
        const since = new Date(nowMs - 24 * 60 * 60 * 1000);
        const [captureSnap, refundSnap, activeHoldSnap] = await Promise.all([
            tx.get(
                db.collection(WALLET_TRANSACTIONS)
                    .where("walletId", "==", walletId)
                    .where("type", "==", "capture")
                    .where("createdAt", ">=", since)
                    .limit(250)
            ),
            tx.get(
                db.collection(WALLET_TRANSACTIONS)
                    .where("walletId", "==", walletId)
                    .where("type", "==", "refund")
                    .where("createdAt", ">=", since)
                    .limit(250)
            ),
            tx.get(
                db.collection(WALLET_HOLDS)
                    .where("walletId", "==", walletId)
                    .where("status", "==", "active")
                    .limit(250)
            ),
        ]);
        const capturedPoints = captureSnap.docs.reduce(
            (sum, doc) => sum + Math.abs(safeInt((doc.data() || {}).pointsDelta)),
            0
        );
        const refundedPoints = refundSnap.docs.reduce(
            (sum, doc) => sum + Math.max(0, safeInt((doc.data() || {}).pointsDelta)),
            0
        );
        const heldPoints = activeHoldSnap.docs.reduce((sum, doc) => {
            const data = doc.data() || {};
            const expMs = toMillis(data.expiresAt);
            if (expMs > 0 && expMs <= nowMs) return sum;
            return sum + Math.max(0, safeInt(data.points));
        }, 0);
        const used = Math.max(0, capturedPoints - refundedPoints) + heldPoints;
        if (used + points > settings.maxDailyRedeemPoints) {
            throw new HttpsError("failed-precondition", "Daily wallet redemption limit reached.", {
                reason: "wallet_daily_limit_reached",
                used,
                capturedPoints,
                heldPoints,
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
            const expiredLotIds = [];
            const remainingLots = [];
            for (const lot of lots) {
                const points = safeInt(lot.pointsRemaining);
                if (points <= 0) continue;
                const expiresAt = toMillis(lot.expiresAt);
                if (expiresAt > 0 && expiresAt <= nowMs) {
                    expired += points;
                    expiredLotIds.push(cleanText(lot.lotId || `${lot.sourceOperationId}_${expiresAt}`, 180));
                } else {
                    remainingLots.push(lot);
                }
            }
            if (expired <= 0) {
                tx.update(accountRef, { nextExpiryAt: nextExpiryDate(remainingLots) || FieldValue.delete() });
                return { points: 0 };
            }
            expiredLotIds.sort();
            const lotKeyHash = crypto.createHash("sha256").update(expiredLotIds.join("|")).digest("hex").slice(0, 12);
            const operationId = `wallet_expiry_${accountRef.id}_${new Date(nowMs).toISOString().slice(0, 10)}_${lotKeyHash}`;
            const opRef = transactionRef(operationId);
            const existingOp = await tx.get(opRef);
            if (existingOp.exists) {
                return { points: 0, alreadyExpired: true, operationId };
            }
            const expirableAvailable = Math.max(0, account.balancePoints - account.heldPoints);
            const pointsToExpire = Math.min(expired, expirableAvailable);
            const deferredHeldPoints = expired - pointsToExpire;
            if (deferredHeldPoints > 0) {
                remainingLots.push({
                    lotId: `held_deferred_${new Date(nowMs).toISOString().slice(0, 10)}`,
                    sourceOperationId: operationId,
                    pointsRemaining: deferredHeldPoints,
                    expiresAt: new Date(nowMs),
                });
            }
            const nextBalance = account.balancePoints - pointsToExpire;
            tx.update(accountRef, {
                balancePoints: nextBalance,
                availablePoints: Math.max(0, nextBalance - account.heldPoints),
                expiryLots: remainingLots,
                nextExpiryAt: nextExpiryDate(remainingLots) || FieldValue.delete(),
                lastTransactionAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            });
            tx.set(opRef, transactionPayload({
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
                metadata: { expiredLotIds },
            }), { merge: false });
            return { points: pointsToExpire, operationId };
        });
    }
}

function canBypassBranch(role) {
    return ["dev_admin", "devadmin", "developer", "super_admin", "superadmin", "owner", "master"].includes(role);
}

function canManageWallet(actor) {
    const role = actor.role || "";
    if (["dev_admin", "devadmin", "developer", "super_admin", "superadmin", "admin", "owner", "master", "branch_admin", "branchadmin", "branch_manager", "branchmanager", "manager"].includes(role)) {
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
        if (!holdBranch) {
            throw new ErrorWithReason("Wallet hold is missing branch assignment.", "branch_denied", "permission-denied", { action });
        }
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
        if (actorEmail && actor.auth?.token?.email_verified === true) candidateWallets.push(walletIdFor("email", actorEmail));

        if (hold.walletId && candidateWallets.includes(hold.walletId)) return;
        throw new ErrorWithReason("You do not have permission to act on another customer's wallet hold.", "wallet_hold_permission_denied", "permission-denied", { action });
    }
    throw new ErrorWithReason("Unauthorized wallet hold actor.", "wallet_hold_permission_denied", "permission-denied", { action });
}

function assertActorCanAccessWalletAccount(actor, account, action) {
    if (actor.kind !== "staff" || canBypassBranch(actor.role || "")) return;
    const accountBranches = normalizeUnique(account.branchIds);
    if (!accountBranches.length) {
        throw new ErrorWithReason("Wallet account has no branch assignment.", "branch_denied", "permission-denied", { action });
    }
    const actorBranches = new Set(normalizeUnique(actor.branchIds));
    if (accountBranches.some((branchId) => actorBranches.has(branchId))) return;
    throw new ErrorWithReason("You do not have access to this wallet.", "branch_denied", "permission-denied");
}

function selectAndVerifyWalletIdentity(input = {}, actor = {}, { allowCreate = false, requireSelfForCustomer = true } = {}) {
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
        throw new ErrorWithReason("Customer phone, UID, or email is required.", "wallet_identity_required", "invalid-argument");
    }

    if (actor.kind === "customer" && requireSelfForCustomer) {
        const token = actor.auth?.token || {};
        const actorPhone = normalizePhone(token.phone_number);
        const actorEmail = normalizeEmail(token.email);
        const actorUid = cleanText(actor.auth?.uid || actor.uid, 128);
        let matches = false;
        if (candidate.type === "phone") {
            matches = Boolean(actorPhone && candidate.value === actorPhone);
        } else if (candidate.type === "uid") {
            matches = Boolean(actorUid && candidate.value === actorUid);
        } else if (candidate.type === "email") {
            matches = Boolean(actorEmail && token.email_verified === true && candidate.value === actorEmail);
        }
        if (!matches) {
            throw new ErrorWithReason("You can only use your own wallet.", "wallet_customer_identity_mismatch", "permission-denied");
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

function verifyHoldMatchesOrder(hold = {}, order = {}, orderId = "") {
    const holdBranch = cleanText(hold.branchId, 120);
    const orderBranch = cleanText(order.branchId || firstFrom(order.branchIds), 120);
    if (holdBranch && orderBranch && holdBranch !== orderBranch) {
        throw new ErrorWithReason("Wallet hold branch does not match order branch.", "wallet_hold_branch_mismatch", "permission-denied");
    }

    const holdDraftId = cleanText(hold.orderDraftId, 160);
    if (holdDraftId) {
        const orderDraftCandidates = [
            cleanText(order.orderDraftId, 160),
            cleanText(order.draftId, 160),
            cleanText(order.clientOrderId, 160),
            cleanText(orderId, 160),
        ].filter(Boolean);
        if (orderDraftCandidates.length && !orderDraftCandidates.includes(holdDraftId)) {
            throw new ErrorWithReason("Wallet hold does not belong to this order draft.", "wallet_hold_order_draft_mismatch", "permission-denied");
        }
    }

    const holdWalletId = cleanText(hold.walletId, 200);
    const orderWalletCandidates = new Set();
    const orderPhone = normalizePhone(order.customerPhone || order.phone || order.customer?.phone);
    if (orderPhone) orderWalletCandidates.add(walletIdFor("phone", orderPhone));
    for (const rawUid of [order.customerUid, order.userId, order.uid, order.customerId, order.customer?.uid]) {
        const cleanedUid = cleanText(rawUid, 128);
        if (cleanedUid) orderWalletCandidates.add(walletIdFor("uid", cleanedUid));
    }
    const orderEmail = normalizeEmail(order.customerEmail || order.email || order.customer?.email);
    if (orderEmail) orderWalletCandidates.add(walletIdFor("email", orderEmail));

    if (orderWalletCandidates.size > 0 && holdWalletId && !orderWalletCandidates.has(holdWalletId)) {
        throw new ErrorWithReason("Wallet hold customer does not match order customer.", "wallet_hold_customer_mismatch", "permission-denied");
    }
}

function resolveHoldSourceApp(rawSourceApp, actor = {}) {
    const normalized = cleanText(rawSourceApp || "", 60).toLowerCase();
    const key = normalized === "user" ? "user_app" : normalized;
    if (actor.kind === "customer") {
        if (!key) return "user_app";
        if (key === "user_app" || key === "qr") return key;
        throw new ErrorWithReason("Customers cannot redeem using this source app.", "wallet_source_app_denied", "permission-denied");
    }
    if (!key) return "pos";
    if (["pos", "admin", "user_app", "qr"].includes(key)) return key;
    throw new ErrorWithReason("Invalid wallet source app.", "wallet_source_app_invalid", "invalid-argument");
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
    if (settings.maxRedeemPercent < 100) {
        if (orderAmountMinor <= 0) {
            throw new ErrorWithReason("Order amount is required when maximum redemption percentage is below 100%.", "wallet_order_amount_required", "invalid-argument");
        }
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
        consumed.push({ lotId: lot.lotId, points: take, expiresAt: lot.expiresAt || null });
        const left = lot.pointsRemaining - take;
        if (left > 0) next.push({ ...lot, pointsRemaining: left });
    }
    return { lots: compactLots(next), consumed, remaining };
}

function restoreExpiryLots(lots, operationId, points, settings, consumedLots = [], fallbackCapturedAt = null) {
    const next = Array.isArray(lots) ? lots.map(normalizeLot).filter((lot) => lot.pointsRemaining > 0) : [];
    if (!Array.isArray(consumedLots) || consumedLots.length === 0) {
        if (settings.expiryEnabled && settings.expiryDays > 0) {
            const baseMs = toMillis(fallbackCapturedAt) || Date.now();
            next.push({
                lotId: safeDocId(`lot_${operationId}`, "lot"),
                sourceOperationId: operationId,
                pointsRemaining: points,
                createdAt: new Date(),
                expiresAt: new Date(baseMs + settings.expiryDays * 24 * 60 * 60 * 1000),
            });
        }
        return compactLots(next);
    }

    let remaining = points;
    consumedLots.forEach((entry, index) => {
        if (remaining <= 0) return;
        const restorePoints = Math.min(safeInt(entry?.points), remaining);
        if (restorePoints <= 0) return;
        remaining -= restorePoints;
        const originalExpiresAt = entry?.expiresAt || null;
        if (originalExpiresAt || (settings.expiryEnabled && settings.expiryDays > 0)) {
            const fallbackBaseMs = toMillis(fallbackCapturedAt) || Date.now();
            next.push({
                lotId: safeDocId(`lot_${operationId}_${index}`, "lot"),
                sourceOperationId: operationId,
                pointsRemaining: restorePoints,
                createdAt: new Date(),
                expiresAt: originalExpiresAt || new Date(fallbackBaseMs + settings.expiryDays * 24 * 60 * 60 * 1000),
            });
        }
    });
    if (remaining > 0 && settings.expiryEnabled && settings.expiryDays > 0) {
        const fallbackBaseMs = toMillis(fallbackCapturedAt) || Date.now();
        next.push({
            lotId: safeDocId(`lot_${operationId}_rem`, "lot"),
            sourceOperationId: operationId,
            pointsRemaining: remaining,
            createdAt: new Date(),
            expiresAt: new Date(fallbackBaseMs + settings.expiryDays * 24 * 60 * 60 * 1000),
        });
    }
    return compactLots(next);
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
        linkedUid: cleanText(account.linkedUid || account.uid || "", 128),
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
        createdAt: WalletFieldValue && typeof WalletFieldValue.serverTimestamp === "function"
            ? WalletFieldValue.serverTimestamp()
            : new Date(),
        createdAtMs: Date.now(),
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

function currencyMinorDivisor(currency = "QAR") {
    const code = cleanText(currency || "QAR", 10).toUpperCase();
    return ["KWD", "BHD", "OMR", "JOD", "TND"].includes(code) ? 1000 : 100;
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
    visit(order.walletPendingHoldIds);
    visit(order.walletHoldId);
    visit(order.paymentParts);
    visit(order.payments);
    visit(order.splits);
    visit(order.payment);
    return [...ids].sort();
}

function isPaidOrder(order = {}) {
    const paymentStatus = cleanText(order.paymentStatus, 60).toLowerCase();
    return order.isPaid === true ||
        paymentStatus === "paid" ||
        paymentStatus === "settled" ||
        positiveAmount(order.paidAmount) > 0 ||
        positiveAmount(order.amountPaid) > 0 ||
        positiveAmount(order.collectedAmount) > 0;
}

function positiveAmount(value) {
    const n = Number(value);
    return Number.isFinite(n) && n > 0 ? n : 0;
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
        restoreExpiryLots,
        addExpiryLot,
        currencyMinorDivisor,
        pointsToMinor,
        normalizePhone,
        normalizeEmail,
        walletHoldIdsFromOrder,
        isPaidOrder,
        positiveAmount,
        canReverseManualCredit,
        assertHoldOwnership,
        assertActorCanAccessWalletAccount,
        selectAndVerifyWalletIdentity,
        verifyHoldMatchesOrder,
        resolveHoldSourceApp,
        validateRedemptionCaps,
        canUsePos,
    },
};
