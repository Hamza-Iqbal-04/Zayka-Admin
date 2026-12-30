'use strict';

const crypto = require('crypto');
const { FieldPath } = require('firebase-admin/firestore');
const {
  computePinLookup,
  createSaltedPinSecret,
  verifySaltedPinSecret,
  findStaffDoc,
} = require('./posPinAuth');

function normalizeRoleKey(raw) {
  return (raw || '')
    .toString()
    .trim()
    .toLowerCase()
    .replace(/[\s-]+/g, '_');
}

function isSuperAdminRole(role) {
  const key = normalizeRoleKey(role);
  return (
    key === 'super_admin' ||
    key === 'superadmin' ||
    key === 'dev_admin' ||
    key === 'devadmin' ||
    key === 'developer_admin' ||
    key === 'developer' ||
    key === 'master' ||
    key === 'admin'
  );
}

function staffRoleKey(staffData, authToken) {
  return normalizeRoleKey(
    staffData?.role ||
    staffData?.roleNormalized ||
    staffData?.staffType ||
    authToken?.roleNormalized ||
    authToken?.role ||
    ''
  );
}

const FORCE_CLEAR_PIN_REGEX = /^\d{4,8}$/;
const MAX_FAILED_ATTEMPTS = 5;
const LOCKOUT_DURATION_MS = 5 * 60 * 1000;
const MAX_ATOMIC_FORCE_CLEAR_WRITES = 480;
const PREPAID_IN_FLIGHT_RESOLUTIONS = new Set([
  'prompt',
  'release_table_only',
  'complete_orders',
]);
const FORCE_CLEAR_OCCUPANCY_FIELDS = Object.freeze([
  'occupiedSource',
  'occupiedReservationId',
  'occupiedAt',
  'occupiedBy',
  'guestCount',
  'reservationId',
  'reservationCustomer',
  'reservationTime',
  'currentOrderId',
  'dirtyAt',
  'seatingHoldId',
  'seatingHoldBy',
  'seatingHoldByUid',
  'seatingHoldAt',
  'seatingHoldExpiresAt',
  'qrSessionActive',
  'qrSessionId',
  'qrSessionExpiresAt',
]);

function roundMoney(value) {
  const num = Number(value);
  if (!Number.isFinite(num)) return 0;
  return Math.round((num + Number.EPSILON) * 100) / 100;
}

function firstPositiveMoney(values) {
  for (const raw of values) {
    const num = Number(raw);
    if (Number.isFinite(num) && num > 0) {
      return roundMoney(num);
    }
  }
  return 0;
}

function totalAmountFromOrderData(data = {}) {
  return firstPositiveMoney([
    data.totalAmount,
    data.grandTotal,
    data.netTotal,
    data.amount,
    data.total,
  ]);
}

function paidAmountFromOrderData(data = {}) {
  const explicit = firstPositiveMoney([
    data.paidAmount,
    data.amountPaid,
    data.collectedAmount,
    data.receivedAmount,
  ]);
  if (explicit > 0) return explicit;

  const sumEntries = (entries, allowApplied) => {
    if (!Array.isArray(entries)) return 0;
    let sum = 0;
    for (const entry of entries) {
      if (!entry || typeof entry !== 'object') continue;
      const pStatus = String(entry.status || '').trim().toLowerCase();
      if (['failed', 'cancelled', 'canceled', 'voided', 'refunded'].includes(pStatus)) {
        continue;
      }
      const amt = Number(allowApplied ? (entry.appliedAmount ?? entry.amount) : entry.amount);
      if (Number.isFinite(amt) && amt > 0) {
        sum += amt;
      }
    }
    return roundMoney(sum);
  };

  const paymentsSum = sumEntries(data.payments, true);
  if (paymentsSum > 0) return paymentsSum;
  return sumEntries(data.paymentHistory, false);
}

function normalizeOrderStatusForForceClear(raw) {
  const lower = String(raw || '').trim().toLowerCase();
  if (!lower) return '';
  if (lower === 'pickedup') return 'pickedUp';
  if (lower === 'ready') return 'prepared';
  if (lower === 'placed') return 'pending';
  if (lower === 'dismiss_cancelled' || lower === 'acknowledge_cancelled') {
    return 'cancelled';
  }
  return lower;
}

function isOrderTerminalStatus(status) {
  const normalized = normalizeOrderStatusForForceClear(status);
  return ['delivered', 'cancelled', 'paid', 'collected'].includes(normalized);
}

function paymentStatusFromOrderData(data = {}) {
  const total = totalAmountFromOrderData(data);
  const paid = paidAmountFromOrderData(data);
  if (paid > 0 && total > paid + 0.01) {
    return 'partial';
  }

  const explicit = String(data.paymentStatus || '').trim().toLowerCase();
  if (['paid', 'unpaid', 'refunded', 'partial'].includes(explicit)) {
    return explicit;
  }
  if (data.isPaid === true) {
    return 'paid';
  }
  const normalizedStatus = normalizeOrderStatusForForceClear(data.status);
  if (normalizedStatus === 'paid' || normalizedStatus === 'collected') {
    return 'paid';
  }
  if (normalizedStatus === 'refunded') {
    return 'refunded';
  }
  return 'unpaid';
}

function isDineInOrderForForceClear(data = {}) {
  const source = String(data.source || data.orderSource || '').trim().toLowerCase();
  if (source === 'kiosk') return false;

  const rawType = String(data.Order_type || data.orderType || '')
    .trim()
    .toLowerCase()
    .replace(/[\s-]+/g, '_');
  if (!rawType) return true;
  return ['dine_in', 'dinein', 'dine', 'dine_in_order', 'dineinorder'].includes(rawType);
}

function isPrepaidKitchenInFlight(data = {}) {
  if (paymentStatusFromOrderData(data) !== 'paid') return false;
  const stage = normalizeOrderStatusForForceClear(data.orderStatus || data.status);
  return ['pending', 'preparing', 'prepared'].includes(stage);
}

function classifyForceClearOrder(data = {}, prepaidInFlightResolution = 'prompt') {
  if (data.forceCleared === true || data.tableForceCleared === true) {
    return { action: 'skip', reason: 'already_force_cleared' };
  }
  if (!isDineInOrderForForceClear(data)) {
    return { action: 'skip', reason: 'not_dine_in_table_order' };
  }
  const status = data.status ?? data.orderStatus;
  if (isOrderTerminalStatus(status)) {
    return { action: 'skip', reason: 'terminal_status' };
  }

  const paymentStatus = paymentStatusFromOrderData(data);
  const totalAmount = totalAmountFromOrderData(data);
  const paidAmount = paidAmountFromOrderData(data);
  if (paymentStatus === 'partial') {
    return {
      action: 'partial_payment_blocked',
      paidAmount,
      totalAmount,
    };
  }

  if (paymentStatus === 'paid') {
    if (isPrepaidKitchenInFlight(data)) {
      if (prepaidInFlightResolution === 'release_table_only') {
        return {
          action: 'release_table_only',
          paidAmount,
          totalAmount,
        };
      }
      if (prepaidInFlightResolution === 'complete_orders') {
        return {
          action: 'complete_paid',
          paidAmount,
          totalAmount,
        };
      }
      return {
        action: 'prepaid_in_flight_prompt',
        stage: normalizeOrderStatusForForceClear(data.orderStatus || data.status) || 'pending',
        paidAmount,
        totalAmount,
      };
    }
    return {
      action: 'complete_paid',
      paidAmount,
      totalAmount,
    };
  }

  return {
    action: 'cancel_unpaid',
    paidAmount,
    totalAmount,
  };
}

function resolveBranchTableTarget(branchData = {}, tableId = '', tableName = '') {
  const cleanId = String(tableId || '').trim();
  const cleanName = String(tableName || '').trim();
  const roots = ['Tables', 'tables', 'DineInTables'];
  const exactRoots = [];
  for (const root of roots) {
    const rawRoot = branchData[root];
    if (
      rawRoot &&
      typeof rawRoot === 'object' &&
      !Array.isArray(rawRoot) &&
      Object.prototype.hasOwnProperty.call(rawRoot, cleanId)
    ) {
      exactRoots.push(root);
    }
  }
  if (exactRoots.length > 0) {
    return { resolvedTableId: cleanId, roots: exactRoots };
  }

  // Fallback: match by table name / tableNumber case-insensitively if a legacy caller passed tableName
  const targets = [cleanId, cleanName]
    .map((v) => v.toLowerCase())
    .filter(Boolean);
  if (targets.length > 0) {
    for (const root of roots) {
      const rawRoot = branchData[root];
      if (!rawRoot || typeof rawRoot !== 'object' || Array.isArray(rawRoot)) continue;
      for (const [key, tbl] of Object.entries(rawRoot)) {
        if (!tbl || typeof tbl !== 'object' || Array.isArray(tbl)) continue;
        const candidateNames = [tbl.name, tbl.tableName, tbl.tableNumber]
          .map((v) => String(v || '').trim().toLowerCase())
          .filter(Boolean);
        if (candidateNames.some((n) => targets.includes(n))) {
          return {
            resolvedTableId: key,
            roots: roots.filter((r) => {
              const rMap = branchData[r];
              return rMap && typeof rMap === 'object' && !Array.isArray(rMap) && Object.prototype.hasOwnProperty.call(rMap, key);
            }),
          };
        }
      }
    }
  }

  return { resolvedTableId: cleanId, roots: [] };
}

const LEGACY_PUBLIC_PIN_FIELDS = Object.freeze([
  'posForceClearPinHash',
  'posForceClearPinSalt',
  'posForceClearPinClientManaged',
  'managerPin',
]);

function isValidForceClearPinFormat(pin) {
  return typeof pin === 'string' && FORCE_CLEAR_PIN_REGEX.test(pin.trim());
}

function legacyFnv32(str) {
  const bytes = Buffer.from(String(str), 'utf8');
  let hash = 0x811c9dc5;
  for (let i = 0; i < bytes.length; i += 1) {
    hash ^= bytes[i];
    hash = Math.imul(hash, 0x01000193);
  }
  return (hash >>> 0).toString(16).padStart(8, '0');
}

function computeLegacyForceClearPinHash({ branchId, salt, pin }) {
  const cleanBranchId = String(branchId || '').trim();
  const cleanSalt = String(salt || '').trim();
  const cleanPin = String(pin || '').trim();
  const primary = legacyFnv32(`qore_force_clear_v1|${cleanSalt}|${cleanBranchId}|${cleanPin}`);
  const secondary = legacyFnv32(`qore_force_clear_v1|${cleanPin}|${cleanBranchId}|${cleanSalt}`);
  return `${primary}${secondary}`;
}

function isManagerOverrideRole(staffData, authToken) {
  const roleKey = staffRoleKey(staffData, authToken);
  if (isSuperAdminRole(roleKey) || authToken?.dev_admin === true) {
    return true;
  }
  if (
    roleKey === 'owner' ||
    roleKey === 'branch_admin' ||
    roleKey === 'branchadmin' ||
    roleKey === 'branch_manager' ||
    roleKey === 'branchmanager' ||
    roleKey === 'manager' ||
    roleKey === 'supervisor' ||
    roleKey === 'store_supervisor' ||
    roleKey === 'trainee_supervisor' ||
    roleKey === 'admin'
  ) {
    return true;
  }
  const perms = staffData?.permissions;
  return Boolean(
    perms &&
    typeof perms === 'object' &&
    (perms.canApproveOverrides === true ||
      perms.canManageStaff === true ||
      perms.canManageSettings === true ||
      perms.pos_settings === true ||
      perms.all === true)
  );
}

function buildApproverFromStaff({ staffId, staffData, matchedCred = {} }) {
  const email = String(staffData?.email || matchedCred.email || '').trim().toLowerCase() || null;
  const uid = String(staffData?.uid || matchedCred.uid || '').trim() || null;
  const name = String(staffData?.name || (email ? email.split('@')[0] : '') || staffId || '').trim() || null;
  const role = staffRoleKey(staffData, null) || null;
  return {
    uid,
    staffId: staffId ? String(staffId).trim() : null,
    name,
    email,
    role,
  };
}

function evaluatePersonalManagerPinMatch({
  pin,
  branchId,
  branchData = {},
  matchedCred = null,
  staffDoc = null,
}) {
  if (!matchedCred || !staffDoc) {
    return { matched: false, valid: false, reason: 'no_personal_match', approver: null };
  }
  const staffData = staffDoc.data || {};
  if (staffData.isActive === false || String(staffData.status || '').trim().toLowerCase() === 'inactive') {
    return { matched: false, valid: false, reason: 'staff_inactive', approver: null };
  }
  if (!verifySaltedPinSecret(pin, matchedCred.pinSalt, matchedCred.pinHash)) {
    return { matched: false, valid: false, reason: 'no_personal_match', approver: null };
  }

  const approver = buildApproverFromStaff({
    staffId: staffDoc.id,
    staffData,
    matchedCred,
  });

  if (!isManagerOverrideRole(staffData, null)) {
    return {
      matched: true,
      valid: false,
      reason: 'not_branch_manager',
      message: 'This PIN does not belong to an authorized manager for this branch.',
      approver,
    };
  }
  if (!canStaffAccessBranch(staffData, null, branchId, branchData)) {
    return {
      matched: true,
      valid: false,
      reason: 'wrong_branch',
      message: 'This manager does not have access to this branch.',
      approver,
    };
  }
  return {
    matched: true,
    valid: true,
    matchedSource: 'manager_login_pin',
    approver,
  };
}

async function lookupPersonalManagerPinCandidate({ db, pin, branchId, branchData }) {
  const cleanPin = String(pin || '').trim();
  if (!/^\d{4,6}$/.test(cleanPin)) {
    return { matched: false, valid: false, reason: 'pin_length_out_of_range', approver: null };
  }
  const pinLookup = computePinLookup(cleanPin);
  const snap = await db
    .collection('pos_pin_credentials')
    .where('pinLookup', '==', pinLookup)
    .limit(5)
    .get();

  if (!snap || snap.empty) {
    return { matched: false, valid: false, reason: 'no_personal_match', approver: null };
  }

  let firstDenied = null;
  for (const doc of snap.docs) {
    const cred = { id: doc.id, ...(doc.data() || {}) };
    if (!verifySaltedPinSecret(cleanPin, cred.pinSalt, cred.pinHash)) {
      continue;
    }
    const staffDoc = await findStaffDoc(db, cred.staffId || cred.email || cred.id);
    const evalResult = evaluatePersonalManagerPinMatch({
      pin: cleanPin,
      branchId,
      branchData,
      matchedCred: cred,
      staffDoc,
    });
    if (evalResult.valid) {
      return evalResult;
    }
    if (evalResult.matched && !firstDenied) {
      firstDenied = evalResult;
    }
  }
  return firstDenied || { matched: false, valid: false, reason: 'no_personal_match', approver: null };
}

function isManagerOrAdminStaff(staffData, authToken) {
  const roleKey = staffRoleKey(staffData, authToken);
  if (isSuperAdminRole(roleKey) || authToken?.dev_admin === true) {
    return true;
  }
  if (
    roleKey === 'branch_admin' ||
    roleKey === 'branch_manager' ||
    roleKey === 'manager' ||
    roleKey === 'admin'
  ) {
    return true;
  }
  const perms = staffData?.permissions;
  return Boolean(
    perms &&
    typeof perms === 'object' &&
    (perms.canManageSettings === true ||
      perms.pos_settings === true ||
      perms.all === true)
  );
}

function branchAssignments(staffData, authToken) {
  const cleanValues = (raw) => {
    if (Array.isArray(raw)) {
      return raw.map((id) => String(id || '').trim()).filter(Boolean);
    }
    if (typeof raw === 'string' && raw.trim()) return [raw.trim()];
    return [];
  };

  // Match Firestore rules and UserScopeService: prefer the first populated
  // live staff assignment field, and only fall back to claims when the staff
  // profile has no branch assignment. This avoids both stale-claim denials
  // and accidentally widening a staff member's live branch scope.
  return cleanValues(staffData?.branchIds).length
    ? cleanValues(staffData.branchIds)
    : cleanValues(staffData?.assignedBranchIds).length
      ? cleanValues(staffData.assignedBranchIds)
      : cleanValues(staffData?.branchId).length
        ? cleanValues(staffData.branchId)
        : cleanValues(authToken?.branchIds).length
          ? cleanValues(authToken.branchIds)
          : cleanValues(authToken?.branchId);
}

function branchNameAliases(branchData) {
  const name = String(branchData?.name || '').trim();
  if (!name) return [];
  const lower = name.toLowerCase();
  return [...new Set([
    name,
    lower,
    lower.replace(' ', '_').replace('-', '_'),
  ])];
}

function canStaffAccessBranch(staffData, authToken, branchId, branchData = {}) {
  const target = String(branchId || '').trim();
  if (!target) return false;

  const roleKey = staffRoleKey(staffData, authToken);
  if (isSuperAdminRole(roleKey) || authToken?.dev_admin === true) {
    return true;
  }

  const branchSet = new Set(branchAssignments(staffData, authToken));
  if (branchSet.has('*') || branchSet.has('all') || branchSet.has(target)) {
    return true;
  }
  return branchNameAliases(branchData).some((alias) => branchSet.has(alias));
}

function resolveTableLegacySecret(branchData, tableId) {
  const cleanTableId = String(tableId || '').trim();
  if (!cleanTableId || !branchData || typeof branchData !== 'object') {
    return null;
  }
  for (const root of ['Tables', 'tables', 'DineInTables']) {
    const rawTables = branchData[root];
    if (!rawTables || typeof rawTables !== 'object') continue;
    const candidate = rawTables[cleanTableId];
    if (!candidate || typeof candidate !== 'object') continue;
    const hash = candidate.forceClearPinHash ? String(candidate.forceClearPinHash).trim() : '';
    const salt = candidate.forceClearPinSalt ? String(candidate.forceClearPinSalt).trim() : '';
    const plain = candidate.managerPin ? String(candidate.managerPin).trim() : '';
    if ((hash && salt) || plain) {
      return {
        source: 'table_legacy',
        tableRoot: root,
        tableId: cleanTableId,
        hash,
        salt,
        plain,
      };
    }
  }
  return null;
}

function extractLegacyBranchPinSecret(branchData, tableId) {
  const tableLegacy = resolveTableLegacySecret(branchData, tableId);
  if (tableLegacy) {
    return tableLegacy;
  }
  const hash = branchData?.posForceClearPinHash
    ? String(branchData.posForceClearPinHash).trim()
    : '';
  const salt = branchData?.posForceClearPinSalt
    ? String(branchData.posForceClearPinSalt).trim()
    : '';
  const plain = branchData?.managerPin ? String(branchData.managerPin).trim() : '';
  if ((hash && salt) || plain) {
    return {
      source: 'branch_legacy',
      tableRoot: null,
      tableId: null,
      hash,
      salt,
      plain,
    };
  }
  return null;
}

function verifyForceClearCandidate({
  pin,
  branchId,
  tableId,
  privateSecurityData,
  branchData,
}) {
  const cleanPin = String(pin || '').trim();
  const cleanBranchId = String(branchId || '').trim();
  const cleanTableId = String(tableId || '').trim();

  // 1. Check private scrypt table PIN first
  const tableSec =
    cleanTableId && privateSecurityData?.tablePins && typeof privateSecurityData.tablePins === 'object'
      ? privateSecurityData.tablePins[cleanTableId]
      : null;
  if (tableSec && tableSec.pinHash && tableSec.pinSalt) {
    return {
      valid: verifySaltedPinSecret(cleanPin, tableSec.pinSalt, tableSec.pinHash),
      hasConfiguredCustomPin: true,
      matchedSource: 'private_table_scrypt',
      migratedFromLegacy: null,
    };
  }

  // 2. Check private scrypt branch PIN
  if (privateSecurityData?.pinHash && privateSecurityData?.pinSalt) {
    return {
      valid: verifySaltedPinSecret(
        cleanPin,
        privateSecurityData.pinSalt,
        privateSecurityData.pinHash
      ),
      hasConfiguredCustomPin: true,
      matchedSource: 'private_branch_scrypt',
      migratedFromLegacy: null,
    };
  }

  // 3. One-way transition fallback for legacy Branch secrets (never allows 1234/0000 override)
  const legacy = extractLegacyBranchPinSecret(branchData, cleanTableId);
  if (legacy) {
    let valid = false;
    if (legacy.hash && legacy.salt) {
      const calculated = computeLegacyForceClearPinHash({
        branchId: cleanBranchId,
        salt: legacy.salt,
        pin: cleanPin,
      });
      valid = calculated.toLowerCase() === legacy.hash.toLowerCase();
    }
    if (!valid && legacy.plain) {
      valid = legacy.plain === cleanPin;
    }
    return {
      valid,
      hasConfiguredCustomPin: true,
      matchedSource: legacy.source,
      migratedFromLegacy: valid ? legacy : null,
    };
  }

  // 4. Only when ZERO custom PIN exists anywhere for this branch/table, accept initial setup PINs
  const validDefault = cleanPin === '1234' || cleanPin === '0000';
  return {
    valid: validDefault,
    hasConfiguredCustomPin: false,
    matchedSource: 'default_unconfigured',
    migratedFromLegacy: null,
  };
}

function buildLegacySecretStripPatch(branchData, FieldValue, migratedFromLegacy = null) {
  const patch = {};
  if (!branchData || typeof branchData !== 'object') return patch;
  for (const key of LEGACY_PUBLIC_PIN_FIELDS) {
    if (Object.prototype.hasOwnProperty.call(branchData, key)) {
      patch[key] = FieldValue.delete();
    }
  }
  if (
    migratedFromLegacy &&
    migratedFromLegacy.source === 'table_legacy' &&
    migratedFromLegacy.tableRoot &&
    migratedFromLegacy.tableId
  ) {
    const root = migratedFromLegacy.tableRoot;
    const tid = migratedFromLegacy.tableId;
    patch[`${root}.${tid}.forceClearPinHash`] = FieldValue.delete();
    patch[`${root}.${tid}.forceClearPinSalt`] = FieldValue.delete();
    patch[`${root}.${tid}.managerPin`] = FieldValue.delete();
  }
  return patch;
}

function attemptDocId(branchId, tableId, actorUid) {
  const raw = `${String(branchId || '').trim()}|${String(tableId || '').trim() || 'pos_override'}|${String(actorUid || '').trim()}`;
  return crypto.createHash('sha256').update(raw).digest('hex').slice(0, 40);
}

function isValidOperationId(value) {
  return typeof value === 'string' &&
    value.length > 0 &&
    value.length <= 180 &&
    /^[A-Za-z0-9_-]+$/.test(value);
}

function registerForceClearPinFunctions(exportsTarget, deps) {
  const {
    onCall,
    HttpsError,
    logger,
    GCP_LOCATION,
    db,
    FieldValue,
    loadCallableStaffData,
    requireServerFunctionFeature,
  } = deps;

  async function resolveBranchRef(branchId) {
    const clean = String(branchId || '').trim();
    if (!clean) {
      throw new HttpsError('invalid-argument', 'Branch ID is required.', {
        reason: 'missing_branch',
      });
    }
    let ref = db.collection('Branch').doc(clean);
    let snap = await ref.get();
    if (!snap.exists) {
      const legacyRef = db.collection('Branches').doc(clean);
      const legacySnap = await legacyRef.get();
      if (legacySnap.exists) {
        ref = legacyRef;
        snap = legacySnap;
      }
    }
    if (!snap.exists) {
      throw new HttpsError('not-found', 'Branch configuration not found.', {
        reason: 'branch_not_found',
      });
    }
    return { ref, snap, data: snap.data() || {}, branchId: clean };
  }

  async function saveForceClearAuthorization({ operationId, branchId, tableId, request, staff, approver = null, matchedSource = null }) {
    const authRef = db.collection('pos_force_clear_authorizations').doc(operationId);
    const expiresAt = new Date(Date.now() + 30 * 60 * 1000);
    const actorId = staff?.id || request.auth.token?.email || request.auth.uid;
    await db.runTransaction(async (tx) => {
      const snap = await tx.get(authRef);
      const prior = snap.exists ? snap.data() || {} : {};
      const priorBindingMatches =
        prior.actorUid === request.auth.uid &&
        prior.branchId === branchId &&
        prior.tableId === tableId;
      if (snap.exists && !priorBindingMatches) {
        throw new HttpsError(
          'already-exists',
          'This Force Clear operation ID is already bound to another authorization.',
          { reason: 'force_clear_operation_id_conflict' },
        );
      }
      const priorExpiryMs = prior.expiresAt?.toMillis?.() || 0;
      if (priorBindingMatches && priorExpiryMs > Date.now()) return;
      tx.set(authRef, {
        operationId,
        branchId,
        tableId,
        actorUid: request.auth.uid,
        actorId,
        ...(approver?.uid ? { authorizedByUid: approver.uid } : {}),
        ...(approver?.name ? { authorizedByName: approver.name } : {}),
        ...(approver?.email ? { authorizedByEmail: approver.email } : {}),
        ...(approver?.staffId ? { authorizedBy: approver.staffId } : {}),
        ...(approver?.role ? { authorizedByRole: approver.role } : {}),
        ...(matchedSource ? { matchedPinSource: matchedSource } : {}),
        verifiedAt: FieldValue.serverTimestamp(),
        expiresAt,
      });
    });
  }

  exportsTarget.posSetForceClearPin = onCall(
    { region: GCP_LOCATION, invoker: 'public' },
    async (request) => {
      if (!request.auth?.uid) {
        throw new HttpsError('unauthenticated', 'Authentication is required.', {
          reason: 'unauthenticated',
        });
      }
      await requireServerFunctionFeature('posSetForceClearPin');

      const pin = request.data?.pin == null ? '' : String(request.data.pin).trim();
      const branchId = request.data?.branchId == null ? '' : String(request.data.branchId).trim();
      const tableId = request.data?.tableId == null ? '' : String(request.data.tableId).trim();

      if (!isValidForceClearPinFormat(pin)) {
        throw new HttpsError('invalid-argument', 'Force Clear PIN must be 4-8 numeric digits.', {
          reason: 'force_clear_pin_invalid_format',
        });
      }
      if (!branchId) {
        throw new HttpsError('invalid-argument', 'Branch ID is required.', {
          reason: 'missing_branch',
        });
      }

      const staff = await loadCallableStaffData(request.auth);
      const staffData = staff?.data || {};
      const isTokenSuper = request.auth.token?.dev_admin === true ||
        isSuperAdminRole(request.auth.token?.roleNormalized || request.auth.token?.role || '');

      if (!isTokenSuper && (!staff || staffData.isActive === false)) {
        throw new HttpsError('permission-denied', 'Active staff profile required.', {
          reason: 'staff_inactive',
        });
      }
      if (!isManagerOrAdminStaff(staffData, request.auth.token)) {
        throw new HttpsError(
          'permission-denied',
          'Only managers and admins can set the Force Clear PIN.',
          { reason: 'force_clear_manager_required' }
        );
      }
      const { ref: branchRef, data: branchData } = await resolveBranchRef(branchId);
      if (!canStaffAccessBranch(staffData, request.auth.token, branchId, branchData)) {
        throw new HttpsError(
          'permission-denied',
          'You do not have access to configure this branch.',
          { reason: 'branch_denied' }
        );
      }

      const { salt, hash } = createSaltedPinSecret(pin);
      const actorId = staff?.id || request.auth.token?.email || request.auth.uid;
      const actorUid = request.auth.uid;

      const privateRef = branchRef.collection('private').doc('pos_security');
      const privatePatch = tableId
        ? {
          tablePins: {
            [tableId]: {
              pinHash: hash,
              pinSalt: salt,
              pinLength: pin.length,
              pinVersion: 'scrypt_v1',
              updatedAt: FieldValue.serverTimestamp(),
              updatedBy: actorId,
              updatedByUid: actorUid,
            },
          },
          updatedAt: FieldValue.serverTimestamp(),
          updatedBy: actorId,
          updatedByUid: actorUid,
        }
        : {
          pinHash: hash,
          pinSalt: salt,
          pinLength: pin.length,
          pinVersion: 'scrypt_v1',
          updatedAt: FieldValue.serverTimestamp(),
          updatedBy: actorId,
          updatedByUid: actorUid,
        };

      await privateRef.set(privatePatch, { merge: true });

      const legacyStrip = buildLegacySecretStripPatch(branchData, FieldValue, {
        source: tableId ? 'table_legacy' : 'branch_legacy',
        tableRoot: 'Tables',
        tableId,
      });
      await branchRef.set(
        {
          ...legacyStrip,
          posForceClearPinConfigured: true,
          posForceClearPinVersion: 'scrypt_v1',
          posForceClearPinLength: pin.length,
          posForceClearPinUpdatedAt: FieldValue.serverTimestamp(),
          posForceClearPinUpdatedBy: actorId,
          posForceClearPinUpdatedByUid: actorUid,
        },
        { merge: true }
      );

      logger.info('[ForceClearPIN] Updated private scrypt PIN', {
        branchId,
        tableId: tableId || null,
        actorUid,
      });

      return {
        updated: true,
        branchId,
        pinVersion: 'scrypt_v1',
      };
    }
  );

  async function verifyPinInternal({ request, branchId, tableId, pin }) {
    const staff = await loadCallableStaffData(request.auth);
    const staffData = staff?.data || {};
    const isTokenSuper = request.auth.token?.dev_admin === true ||
      isSuperAdminRole(request.auth.token?.roleNormalized || request.auth.token?.role || '');

    if (!isTokenSuper && (!staff || staffData.isActive === false)) {
      throw new HttpsError('permission-denied', 'Active staff profile required.', {
        reason: 'staff_inactive',
      });
    }
    const { ref: branchRef, data: branchData } = await resolveBranchRef(branchId);
    if (!canStaffAccessBranch(staffData, request.auth.token, branchId, branchData)) {
      throw new HttpsError('permission-denied', 'Branch access denied.', {
        reason: 'branch_denied',
      });
    }

    const privateRef = branchRef.collection('private').doc('pos_security');
    const [privateSnap, personalPinCheck] = await Promise.all([
      privateRef.get(),
      lookupPersonalManagerPinCandidate({ db, pin, branchId, branchData }).catch((err) => {
        logger.warn('[ForceClearPIN] Personal manager PIN lookup failed, falling back to branch PIN:', err?.message || err);
        return { matched: false, valid: false, reason: 'lookup_error', approver: null };
      }),
    ]);
    const privateData = privateSnap.exists ? privateSnap.data() || {} : {};

    const attemptRef = db
      .collection('pos_force_clear_pin_attempts')
      .doc(attemptDocId(branchId, tableId, request.auth.uid));

    const txResult = await db.runTransaction(async (tx) => {
      const attemptSnap = await tx.get(attemptRef);
      const attemptData = attemptSnap.exists ? attemptSnap.data() || {} : {};
      const nowMs = Date.now();
      const lockedUntilMs =
        typeof attemptData.lockedUntilMs === 'number'
          ? attemptData.lockedUntilMs
          : attemptData.lockedUntil?.toMillis?.() ?? 0;

      if (lockedUntilMs > nowMs) {
        const minutes = Math.max(1, Math.ceil((lockedUntilMs - nowMs) / 60000));
        return { status: 'locked', minutes };
      }

      let check;
      if (personalPinCheck.valid) {
        check = {
          valid: true,
          hasConfiguredCustomPin: true,
          matchedSource: personalPinCheck.matchedSource,
          migratedFromLegacy: null,
          approver: personalPinCheck.approver,
        };
      } else {
        const sharedCheck = verifyForceClearCandidate({
          pin,
          branchId,
          tableId,
          privateSecurityData: privateData,
          branchData,
        });
        // Do NOT allow an unconfigured default 1234/0000 bypass when a personal
        // non-manager / wrong-branch PIN matched.
        if (sharedCheck.valid && (sharedCheck.hasConfiguredCustomPin || !personalPinCheck.matched)) {
          check = { ...sharedCheck, approver: null };
        } else if (personalPinCheck.matched) {
          check = {
            valid: false,
            hasConfiguredCustomPin: true,
            matchedSource: personalPinCheck.reason,
            customMessage: personalPinCheck.message,
            customReason: personalPinCheck.reason,
            migratedFromLegacy: null,
            approver: null,
          };
        } else {
          check = { ...sharedCheck, approver: null };
        }
      }

      if (!check.valid) {
        const prevFails = Number(attemptData.failedAttempts || 0);
        const nextFails = prevFails + 1;
        const isLocked = nextFails >= MAX_FAILED_ATTEMPTS;
        const nextLockMs = isLocked ? nowMs + LOCKOUT_DURATION_MS : 0;
        tx.set(
          attemptRef,
          {
            branchId,
            tableId,
            actorId: staff?.id || request.auth.token?.email || request.auth.uid,
            actorUid: request.auth.uid,
            failedAttempts: nextFails,
            lastFailedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
            lockedUntilMs: nextLockMs,
            ...(isLocked ? { lockedUntil: new Date(nextLockMs) } : {}),
          },
          { merge: true }
        );
        return {
          status: isLocked ? 'newly_locked' : 'invalid',
          attemptsRemaining: Math.max(0, MAX_FAILED_ATTEMPTS - nextFails),
          hasConfiguredCustomPin: check.hasConfiguredCustomPin,
          customReason: check.customReason || null,
          customMessage: check.customMessage || null,
        };
      }

      tx.set(
        attemptRef,
        {
          branchId,
          tableId,
          actorId: staff?.id || request.auth.token?.email || request.auth.uid,
          actorUid: request.auth.uid,
          failedAttempts: 0,
          lockedUntilMs: 0,
          lockedUntil: FieldValue.delete(),
          lastVerifiedAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
          ...(check.approver?.uid ? { lastApproverUid: check.approver.uid } : {}),
          ...(check.approver?.name ? { lastApproverName: check.approver.name } : {}),
        },
        { merge: true }
      );

      return {
        status: 'verified',
        hasConfiguredCustomPin: check.hasConfiguredCustomPin,
        migratedFromLegacy: check.migratedFromLegacy,
        matchedSource: check.matchedSource,
        approver: check.approver || null,
        verifiedAtMs: nowMs,
      };
    });

    if (txResult.status === 'locked') {
      return {
        outcome: {
          success: false,
          locked: true,
          lockoutMinutes: txResult.minutes,
          reason: 'force_clear_pin_locked',
          message: `Too many wrong PIN attempts. Table locked for ${txResult.minutes} minute(s).`,
        },
        staff,
        branchRef,
        branchData,
      };
    }

    if (txResult.status === 'newly_locked') {
      return {
        outcome: {
          success: false,
          locked: true,
          lockoutMinutes: 5,
          attemptsRemaining: 0,
          reason: 'force_clear_pin_locked',
          message: 'Too many incorrect PIN attempts. Table locked for 5 minutes.',
        },
        staff,
        branchRef,
        branchData,
      };
    }

    if (txResult.status === 'invalid') {
      const msg = txResult.customMessage
        ? `${txResult.customMessage} (${txResult.attemptsRemaining} attempts left).`
        : txResult.hasConfiguredCustomPin
          ? `Invalid Manager PIN (${txResult.attemptsRemaining} attempts left).`
          : `Invalid Manager PIN (${txResult.attemptsRemaining} attempts left).`;
      return {
        outcome: {
          success: false,
          locked: false,
          attemptsRemaining: txResult.attemptsRemaining,
          hasConfiguredCustomPin: txResult.hasConfiguredCustomPin,
          reason: txResult.customReason || 'force_clear_pin_incorrect',
          message: msg,
        },
        staff,
        branchRef,
        branchData,
      };
    }

    // Seamless automatic upgrade off public Branch doc on first successful legacy PIN use
    if (txResult.migratedFromLegacy) {
      try {
        const { salt, hash } = createSaltedPinSecret(pin);
        const actorId = staff?.id || request.auth.token?.email || request.auth.uid;
        const privateUpgrade =
          txResult.migratedFromLegacy.source === 'table_legacy' &&
            txResult.migratedFromLegacy.tableId
            ? {
              tablePins: {
                [txResult.migratedFromLegacy.tableId]: {
                  pinHash: hash,
                  pinSalt: salt,
                  pinLength: pin.length,
                  pinVersion: 'scrypt_v1',
                  migratedFrom: 'table_legacy',
                  updatedAt: FieldValue.serverTimestamp(),
                  updatedBy: actorId,
                  updatedByUid: request.auth.uid,
                },
              },
            }
            : {
              pinHash: hash,
              pinSalt: salt,
              pinLength: pin.length,
              pinVersion: 'scrypt_v1',
              migratedFrom: 'branch_legacy',
              updatedAt: FieldValue.serverTimestamp(),
              updatedBy: actorId,
              updatedByUid: request.auth.uid,
            };
        await privateRef.set(privateUpgrade, { merge: true });
        const stripPatch = buildLegacySecretStripPatch(
          branchData,
          FieldValue,
          txResult.migratedFromLegacy
        );
        await branchRef.set(
          {
            ...stripPatch,
            posForceClearPinConfigured: true,
            posForceClearPinVersion: 'scrypt_v1',
            posForceClearPinLength: pin.length,
          },
          { merge: true }
        );
      } catch (migErr) {
        logger.warn('[ForceClearPIN] Legacy secret migration skipped:', migErr?.message || migErr);
      }
    }

    const approver = txResult.approver || null;
    return {
      outcome: {
        success: true,
        verifiedAtMs: txResult.verifiedAtMs,
        hasConfiguredCustomPin: txResult.hasConfiguredCustomPin,
        matchedSource: txResult.matchedSource,
        ...(approver?.uid ? { approverUid: approver.uid } : {}),
        ...(approver?.staffId ? { approverStaffId: approver.staffId } : {}),
        ...(approver?.name ? { approverName: approver.name } : {}),
        ...(approver?.email ? { approverEmail: approver.email } : {}),
        ...(approver?.role ? { approverRole: approver.role } : {}),
      },
      staff,
      approver,
      branchRef,
      branchData,
    };
  }

  exportsTarget.verifyForceClearPin = onCall(
    { region: GCP_LOCATION, invoker: 'public' },
    async (request) => {
      if (!request.auth?.uid) {
        throw new HttpsError('unauthenticated', 'Must be logged in to verify PIN.', {
          reason: 'unauthenticated',
        });
      }

      const pin = request.data?.pin == null ? '' : String(request.data.pin).trim();
      const branchId = request.data?.branchId == null ? '' : String(request.data.branchId).trim();
      const tableId = request.data?.tableId == null ? 'pos_override' : String(request.data.tableId).trim() || 'pos_override';
      const operationId = request.data?.operationId == null ? '' : String(request.data.operationId).trim();

      if (!branchId) {
        throw new HttpsError('invalid-argument', 'Missing branch ID.', {
          reason: 'missing_branch',
        });
      }
      if (!isValidForceClearPinFormat(pin)) {
        throw new HttpsError('invalid-argument', 'Enter the 4-8 digit Force Clear PIN.', {
          reason: 'force_clear_pin_invalid_format',
        });
      }
      if (operationId && !isValidOperationId(operationId)) {
        throw new HttpsError('invalid-argument', 'Invalid Force Clear operation ID.', {
          reason: 'force_clear_operation_id_invalid',
        });
      }

      const { outcome, staff, approver } = await verifyPinInternal({ request, branchId, tableId, pin });
      if (outcome.success === true && operationId) {
        await saveForceClearAuthorization({
          operationId,
          branchId,
          tableId,
          request,
          staff,
          approver,
          matchedSource: outcome.matchedSource,
        });
      }
      return { ...outcome, ...(operationId ? { operationId } : {}) };
    }
  );

  /**
   * Server-side atomic Force Clear Table operation.
   * Verifies Manager PIN with scrypt + rate limiting, blocks partial payments,
   * prompts/handles prepaid kitchen-in-flight orders safely, and executes all
   * order/table/QR/reservation/inventory-outbox updates in one transaction.
   */
  exportsTarget.posForceClearTable = onCall(
    { region: GCP_LOCATION, invoker: 'public' },
    async (request) => {
      if (!request.auth?.uid) {
        throw new HttpsError('unauthenticated', 'Authentication is required.', {
          reason: 'unauthenticated',
        });
      }
      await requireServerFunctionFeature('posForceClearTable');

      const branchId = request.data?.branchId == null ? '' : String(request.data.branchId).trim();
      const tableId = request.data?.tableId == null ? '' : String(request.data.tableId).trim();
      const tableName = request.data?.tableName == null ? '' : String(request.data.tableName).trim();
      const pin = request.data?.pin == null ? '' : String(request.data.pin).trim();
      const operationId = request.data?.operationId == null ? '' : String(request.data.operationId).trim();
      const reason = String(request.data?.reason || 'Table forcefully cleared').trim().slice(0, 500) || 'Table forcefully cleared';
      const rawResolution = request.data?.prepaidInFlightResolution == null
        ? 'prompt'
        : String(request.data.prepaidInFlightResolution).trim().toLowerCase();
      const prepaidInFlightResolution = PREPAID_IN_FLIGHT_RESOLUTIONS.has(rawResolution)
        ? rawResolution
        : 'prompt';

      if (!branchId || !tableId) {
        throw new HttpsError('invalid-argument', 'Branch and table are required.', {
          reason: 'missing_branch_or_table',
        });
      }
      if (!isValidForceClearPinFormat(pin)) {
        throw new HttpsError('invalid-argument', 'Enter the 4-8 digit Force Clear PIN.', {
          reason: 'force_clear_pin_invalid_format',
        });
      }
      if (!isValidOperationId(operationId)) {
        throw new HttpsError('invalid-argument', 'Invalid Force Clear operation ID.', {
          reason: 'force_clear_operation_id_invalid',
        });
      }

      const { outcome, staff, branchRef } = await verifyPinInternal({
        request,
        branchId,
        tableId,
        pin,
      });
      if (outcome.success !== true) {
        throw new HttpsError(
          outcome.locked ? 'resource-exhausted' : 'permission-denied',
          outcome.message || 'Manager PIN verification failed.',
          {
            reason: outcome.reason || 'force_clear_pin_incorrect',
            locked: outcome.locked === true,
            attemptsRemaining: outcome.attemptsRemaining,
          }
        );
      }

      const actorId = staff?.id || request.auth.token?.email || request.auth.uid;
      const actorName = String(
        staff?.data?.name ||
        request.auth.token?.name ||
        actorId
      ).trim() || actorId;
      const actorUid = request.auth.uid;
      const opRef = db.collection('pos_client_operations').doc(operationId);

      try {
        // Fast idempotency check before collecting candidates.
        const existingOpSnap = await opRef.get();
        if (existingOpSnap.exists) {
          const existingOp = existingOpSnap.data() || {};
          if (existingOp.result && typeof existingOp.result === 'object') {
            return { success: true, ...existingOp.result, idempotentReplay: true };
          }
        }

        const preBranchSnap = await branchRef.get();
        if (!preBranchSnap.exists) {
          throw new HttpsError('not-found', 'Branch configuration was not found. Refresh POS and try again.', {
            reason: 'branch_not_found',
          });
        }
        const preBranchData = preBranchSnap.data() || {};
        const preResolved = resolveBranchTableTarget(preBranchData, tableId, tableName);
        const resolvedTableId = preResolved.resolvedTableId || tableId;
        let resolvedTableName = tableName;
        const hintedOrderIds = new Set();
        const hintedQrSessionIds = new Set();
        for (const root of ['Tables', 'tables', 'DineInTables']) {
          const rawRoot = preBranchData[root];
          if (!rawRoot || typeof rawRoot !== 'object' || Array.isArray(rawRoot)) continue;
          const tbl = rawRoot[resolvedTableId];
          if (!tbl || typeof tbl !== 'object' || Array.isArray(tbl)) continue;
          if (!resolvedTableName && (tbl.name || tbl.tableNumber)) {
            resolvedTableName = String(tbl.name || tbl.tableNumber).trim();
          }
          if (tbl.qrSessionId) {
            hintedQrSessionIds.add(String(tbl.qrSessionId).trim());
          }
          if (tbl.currentOrderId) {
            hintedOrderIds.add(String(tbl.currentOrderId).trim());
          }
          if (Array.isArray(tbl.activeOrderIds)) {
            for (const oid of tbl.activeOrderIds) {
              const cleanOid = String(oid || '').trim();
              if (cleanOid) hintedOrderIds.add(cleanOid);
            }
          }
        }

        // Pre-discover candidate linked documents for transactional reads.
        const orderMap = new Map();
        const collectOrdersByField = async (field, value) => {
          const clean = String(value || '').trim();
          if (!clean) return;
          const snap = await db
            .collection('Orders')
            .where('branchIds', 'array-contains', branchId)
            .where(field, '==', clean)
            .limit(200)
            .get();
          for (const doc of snap.docs) {
            const data = doc.data() || {};
            if (data.forceCleared === true || data.tableForceCleared === true) continue;
            if (isOrderTerminalStatus(data.status ?? data.orderStatus)) continue;
            orderMap.set(doc.id, doc.ref);
          }
        };

        await collectOrdersByField('tableId', resolvedTableId);
        if (tableId !== resolvedTableId) {
          await collectOrdersByField('tableId', tableId);
        }
        await collectOrdersByField('tableName', resolvedTableName);
        await collectOrdersByField('tableNumber', resolvedTableName);
        for (const hintedId of hintedOrderIds) {
          if (hintedId && !orderMap.has(hintedId)) {
            orderMap.set(hintedId, db.collection('Orders').doc(hintedId));
          }
        }

        const sessionMap = new Map();
        const sessionsSnap = await db
          .collection('qr_sessions')
          .where('branchIds', 'array-contains', branchId)
          .where('tableId', '==', resolvedTableId)
          .limit(100)
          .get();
        for (const d of sessionsSnap.docs) {
          if (['open', 'ordering', 'waiting_payment'].includes(String(d.data()?.status || '').toLowerCase())) {
            sessionMap.set(d.id, d.ref);
          }
        }
        for (const sid of hintedQrSessionIds) {
          if (sid && !sessionMap.has(sid)) {
            sessionMap.set(sid, db.collection('qr_sessions').doc(sid));
          }
        }
        const sessionRefs = Array.from(sessionMap.values());

        const activeQrReqStatuses = ['pending', 'acknowledged', 'open', 'in_progress'];
        const requestMap = new Map();
        const requestsSnap = await db
          .collection('qr_service_requests')
          .where('branchIds', 'array-contains', branchId)
          .where('tableId', '==', resolvedTableId)
          .limit(100)
          .get();
        for (const d of requestsSnap.docs) {
          if (activeQrReqStatuses.includes(String(d.data()?.status || '').toLowerCase())) {
            requestMap.set(d.id, d.ref);
          }
        }
        const hintedSessionIdList = Array.from(hintedQrSessionIds).filter(Boolean);
        for (let i = 0; i < hintedSessionIdList.length; i += 7) {
          const chunk = hintedSessionIdList.slice(i, i + 7);
          const sessionReqsSnap = await db
            .collection('qr_service_requests')
            .where('sessionId', 'in', chunk)
            .where('status', 'in', activeQrReqStatuses)
            .limit(100)
            .get();
          for (const d of sessionReqsSnap.docs) {
            if (!requestMap.has(d.id)) {
              requestMap.set(d.id, d.ref);
            }
          }
        }
        const requestRefs = Array.from(requestMap.values());

        const resMap = new Map();
        const [resByTableId, resByTableIds] = await Promise.all([
          branchRef
            .collection('reservations')
            .where('tableId', '==', resolvedTableId)
            .where('status', '==', 'seated')
            .limit(10)
            .get(),
          branchRef
            .collection('reservations')
            .where('tableIds', 'array-contains', resolvedTableId)
            .where('status', '==', 'seated')
            .limit(10)
            .get(),
        ]);
        for (const doc of [...resByTableId.docs, ...resByTableIds.docs]) {
          resMap.set(doc.id, doc.ref);
        }

        const orderRefs = Array.from(orderMap.values());
        if (orderRefs.length * 2 + sessionRefs.length + requestRefs.length + resMap.size + 4 > MAX_ATOMIC_FORCE_CLEAR_WRITES) {
          throw new HttpsError(
            'failed-precondition',
            'This table has too many linked records to clear safely in one atomic operation. Ask an admin to reconcile it.',
            { reason: 'too_many_linked_records' }
          );
        }

        const txResult = await db.runTransaction(async (tx) => {
          // 1. All reads before any writes.
          const opSnap = await tx.get(opRef);
          if (opSnap.exists) {
            const prior = opSnap.data() || {};
            if (prior.result && typeof prior.result === 'object') {
              return prior.result;
            }
          }

          const branchSnap = await tx.get(branchRef);
          if (!branchSnap.exists) {
            throw new HttpsError('not-found', 'Branch configuration was not found. Refresh POS and try again.', {
              reason: 'branch_not_found',
            });
          }
          const liveBranchData = branchSnap.data() || {};

          const orderSnaps = await Promise.all(orderRefs.map((ref) => tx.get(ref)));
          const sessionSnaps = await Promise.all(sessionRefs.map((ref) => tx.get(ref)));
          const requestSnaps = await Promise.all(requestRefs.map((ref) => tx.get(ref)));

          const liveResolved = resolveBranchTableTarget(liveBranchData, resolvedTableId, resolvedTableName);
          const effectiveTableId = liveResolved.resolvedTableId || resolvedTableId;
          const tableRoots = liveResolved.roots;
          if (!tableRoots.length) {
            throw new HttpsError(
              'failed-precondition',
              'This table is no longer configured for the selected branch. Refresh the floor plan and select the table again.',
              { reason: 'table_not_found' }
            );
          }

          const tableDataByRoot = {};
          let discoveredSeatedReservationId = '';
          for (const root of tableRoots) {
            const rawTable = liveBranchData[root][effectiveTableId];
            if (!rawTable || typeof rawTable !== 'object' || Array.isArray(rawTable)) {
              throw new HttpsError(
                'failed-precondition',
                'The table configuration is invalid. Ask an admin to repair it before clearing.',
                { reason: 'table_config_invalid' }
              );
            }
            tableDataByRoot[root] = { ...rawTable };
            if (!discoveredSeatedReservationId) {
              const candidateResId = String(rawTable.occupiedReservationId || rawTable.reservationId || '').trim();
              if (candidateResId) discoveredSeatedReservationId = candidateResId;
            }
          }

          if (discoveredSeatedReservationId && !resMap.has(discoveredSeatedReservationId)) {
            resMap.set(
              discoveredSeatedReservationId,
              branchRef.collection('reservations').doc(discoveredSeatedReservationId)
            );
          }
          const reservationSnaps = await Promise.all(Array.from(resMap.values()).map((ref) => tx.get(ref)));

          // Filter & classify matching dine-in orders.
          const matchingOrderEntries = [];
          const partialBlockedOrders = [];
          const prepaidInFlightOrders = [];

          for (const snap of orderSnaps) {
            if (!snap.exists) continue;
            const d = snap.data() || {};
            const oTableId = String(d.tableId || '').trim();
            const oTableName = String(d.tableName || d.tableNumber || '').trim();
            const matchesTable =
              oTableId === effectiveTableId ||
              oTableId === tableId ||
              (resolvedTableName && oTableName === resolvedTableName) ||
              hintedOrderIds.has(snap.id);
            if (!matchesTable) continue;

            const classification = classifyForceClearOrder(d, prepaidInFlightResolution);
            if (classification.action === 'skip') continue;

            const orderNumber = String(d.dailyOrderNumber || d.orderNumber || d.shortOrderId || snap.id).trim();
            if (classification.action === 'partial_payment_blocked') {
              partialBlockedOrders.push({
                id: snap.id,
                orderNumber,
                paidAmount: classification.paidAmount,
                totalAmount: classification.totalAmount,
              });
            } else if (classification.action === 'prepaid_in_flight_prompt') {
              prepaidInFlightOrders.push({
                id: snap.id,
                orderNumber,
                status: classification.stage,
                paidAmount: classification.paidAmount,
                totalAmount: classification.totalAmount,
              });
            }
            matchingOrderEntries.push({ snap, data: d, classification });
          }

          if (partialBlockedOrders.length > 0) {
            const first = partialBlockedOrders[0];
            throw new HttpsError(
              'failed-precondition',
              `Order #${first.orderNumber} has a partial payment (${first.paidAmount.toFixed(2)} of ${first.totalAmount.toFixed(2)} paid). Settle the remaining balance or refund the partial payment before force clearing this table.`,
              {
                reason: 'partial_payment_requires_settlement',
                blockingOrders: partialBlockedOrders,
              }
            );
          }

          if (prepaidInFlightOrders.length > 0) {
            const first = prepaidInFlightOrders[0];
            throw new HttpsError(
              'failed-precondition',
              `Order #${first.orderNumber} is prepaid (${first.paidAmount.toFixed(2)}) and still in kitchen (${first.status}). Choose whether to release the table while keeping kitchen active, or complete the paid order(s).`,
              {
                reason: 'prepaid_in_flight_confirmation_required',
                prepaidInFlightOrders,
              }
            );
          }

          // 2. Execute atomic writes.
          let paidCompleted = 0;
          let paidReleasedToKitchen = 0;
          let unpaidCancelled = 0;
          const touchedOrderIds = [];

          for (const { snap, data, classification } of matchingOrderEntries) {
            touchedOrderIds.push(snap.id);
            const docBranches = Array.isArray(data.branchIds) && data.branchIds.length
              ? data.branchIds.map((b) => String(b || '').trim()).filter(Boolean)
              : [branchId];

            if (classification.action === 'complete_paid') {
              tx.update(snap.ref, {
                forceCleared: true,
                tableForceCleared: true,
                forceClearedAt: FieldValue.serverTimestamp(),
                forceClearedBy: actorId,
                forceClearedByUid: actorUid,
                forceClearedReason: reason,
                lastUpdated: FieldValue.serverTimestamp(),
                lastForceClearOperationId: operationId,
                status: 'paid',
                orderStatus: 'completed',
                completedAt: FieldValue.serverTimestamp(),
              });
              paidCompleted++;
              if (data.inventoryDeducted !== true) {
                tx.set(
                  db.collection('pos_inventory_outbox').doc(snap.id),
                  {
                    orderId: snap.id,
                    branchIds: docBranches,
                    action: 'deduct',
                    status: 'pending',
                    attempts: 0,
                    operationId,
                    recordedBy: actorName,
                    actorUid,
                    createdAt: FieldValue.serverTimestamp(),
                    updatedAt: FieldValue.serverTimestamp(),
                  },
                  { merge: true }
                );
              }
            } else if (classification.action === 'release_table_only') {
              tx.update(snap.ref, {
                tableForceCleared: true,
                tableReleasedWhileInFlight: true,
                tableForceClearedAt: FieldValue.serverTimestamp(),
                tableForceClearedBy: actorId,
                tableForceClearedByUid: actorUid,
                tableForceClearedReason: reason,
                lastUpdated: FieldValue.serverTimestamp(),
                lastForceClearOperationId: operationId,
              });
              paidReleasedToKitchen++;
              if (data.inventoryDeducted !== true) {
                tx.set(
                  db.collection('pos_inventory_outbox').doc(snap.id),
                  {
                    orderId: snap.id,
                    branchIds: docBranches,
                    action: 'deduct',
                    status: 'pending',
                    attempts: 0,
                    operationId,
                    recordedBy: actorName,
                    actorUid,
                    createdAt: FieldValue.serverTimestamp(),
                    updatedAt: FieldValue.serverTimestamp(),
                  },
                  { merge: true }
                );
              }
            } else if (classification.action === 'cancel_unpaid') {
              tx.update(snap.ref, {
                forceCleared: true,
                tableForceCleared: true,
                forceClearedAt: FieldValue.serverTimestamp(),
                forceClearedBy: actorId,
                forceClearedByUid: actorUid,
                forceClearedReason: reason,
                lastUpdated: FieldValue.serverTimestamp(),
                lastForceClearOperationId: operationId,
                status: 'cancelled',
                orderStatus: 'cancelled',
                cancellationReason: reason,
                cancelledAt: FieldValue.serverTimestamp(),
                cancelledBy: actorId,
                cancelledByUid: actorUid,
              });
              unpaidCancelled++;
              if (data.inventoryDeducted === true && data.inventoryRestored !== true) {
                tx.set(
                  db.collection('pos_inventory_outbox').doc(snap.id),
                  {
                    orderId: snap.id,
                    branchIds: docBranches,
                    action: 'restore',
                    status: 'pending',
                    attempts: 0,
                    operationId,
                    recordedBy: actorName,
                    actorUid,
                    createdAt: FieldValue.serverTimestamp(),
                    updatedAt: FieldValue.serverTimestamp(),
                  },
                  { merge: true }
                );
              }
            }
          }

          let qrSessionsClosed = 0;
          for (const snap of sessionSnaps) {
            if (!snap.exists) continue;
            const d = snap.data() || {};
            const st = String(d.status || '').toLowerCase();
            const matchesSession =
              hintedQrSessionIds.has(snap.id) ||
              d.tableId === effectiveTableId ||
              d.tableId === tableId;
            if (!matchesSession || !['open', 'ordering', 'waiting_payment'].includes(st)) continue;
            tx.update(snap.ref, {
              status: 'closed',
              closedAt: FieldValue.serverTimestamp(),
              closeReason: reason,
              closedReason: reason,
              lastActivityAt: FieldValue.serverTimestamp(),
              lastOrderUpdateAt: FieldValue.serverTimestamp(),
              qrSessionRevision: FieldValue.increment(1),
            });
            qrSessionsClosed++;
          }

          let qrRequestsResolved = 0;
          for (const snap of requestSnaps) {
            if (!snap.exists) continue;
            const d = snap.data() || {};
            const st = String(d.status || '').toLowerCase();
            const matchesReq =
              d.tableId === effectiveTableId ||
              d.tableId === tableId ||
              hintedQrSessionIds.has(d.sessionId);
            if (!matchesReq || !['pending', 'acknowledged', 'open', 'in_progress'].includes(st)) continue;
            tx.update(snap.ref, {
              status: 'resolved',
              resolvedAt: FieldValue.serverTimestamp(),
              resolvedBy: actorId,
              resolvedByName: actorName,
              resolution: reason,
              lastUpdatedAt: FieldValue.serverTimestamp(),
            });
            qrRequestsResolved++;
          }

          const completedReservationIds = [];
          for (const snap of reservationSnaps) {
            if (!snap.exists) continue;
            const d = snap.data() || {};
            if (String(d.status || '').toLowerCase() !== 'seated') continue;
            completedReservationIds.push(snap.id);
            tx.update(snap.ref, {
              status: 'completed',
              completedAt: FieldValue.serverTimestamp(),
              updatedAt: FieldValue.serverTimestamp(),
              statusChangedAt: FieldValue.serverTimestamp(),
              statusChangedBy: actorName,
              completedBy: actorName,
              completedOverride: true,
              completionReason: `Table force cleared: ${reason}`,
              guestWaiting: false,
              auditTrail: FieldValue.arrayUnion({
                action: 'completed_override',
                by: actorName,
                at: new Date(),
                reason: `Table force cleared: ${reason}`,
              }),
            });
          }

          // Update ONLY the target table key(s) via FieldPath so concurrent writes to
          // sibling tables in the same Branch document never collide.
          const branchUpdatePairs = ['lastPosTableOperationId', operationId];
          for (const root of tableRoots) {
            const updatedTable = { ...tableDataByRoot[root] };
            for (const field of FORCE_CLEAR_OCCUPANCY_FIELDS) {
              delete updatedTable[field];
            }
            updatedTable.status = 'available';
            updatedTable.activeOrderIds = [];
            updatedTable.forceClearedAt = FieldValue.serverTimestamp();
            updatedTable.forceClearedBy = actorId;
            updatedTable.forceClearReason = reason;
            branchUpdatePairs.push(new FieldPath(root, effectiveTableId), updatedTable);
          }
          tx.update(branchRef, ...branchUpdatePairs);

          const finalResult = {
            ordersClosed: paidCompleted + unpaidCancelled,
            paidOrdersCompleted: paidCompleted,
            paidOrdersReleasedToKitchen: paidReleasedToKitchen,
            unpaidOrdersCancelled: unpaidCancelled,
            qrSessionsClosed,
            serviceRequestsResolved: qrRequestsResolved,
          };

          tx.set(
            opRef,
            {
              operationId,
              type: 'table_force_clear',
              status: 'synced',
              syncStatus: 'synced',
              branchIds: [branchId],
              orderIds: touchedOrderIds.slice(0, 100),
              actorId,
              actorUid,
              actorName,
              offlineQueued: false,
              payload: {
                branchId,
                tableId: effectiveTableId,
                ...(resolvedTableName ? { tableName: resolvedTableName } : {}),
                reason,
                prepaidInFlightResolution,
                ordersClosed: finalResult.ordersClosed,
                paidOrdersCompleted: finalResult.paidOrdersCompleted,
                paidOrdersReleasedToKitchen: finalResult.paidOrdersReleasedToKitchen,
                unpaidOrdersCancelled: finalResult.unpaidOrdersCancelled,
                qrSessionsClosed: finalResult.qrSessionsClosed,
                serviceRequestsResolved: finalResult.serviceRequestsResolved,
                managerPinProvided: true,
                pinVerifiedBy: outcome.matchedSource === 'manager_login_pin' ? 'manager_login_pin_scrypt_v1' : 'server_scrypt_v1',
                matchedPinSource: outcome.matchedSource || 'server',
                ...(outcome.approverUid ? { authorizedByUid: outcome.approverUid } : {}),
                ...(outcome.approverName ? { authorizedByName: outcome.approverName } : {}),
                ...(outcome.approverEmail ? { authorizedByEmail: outcome.approverEmail } : {}),
                ...(outcome.approverStaffId ? { authorizedBy: outcome.approverStaffId } : {}),
                ...(outcome.approverRole ? { authorizedByRole: outcome.approverRole } : {}),
              },
              result: finalResult,
              createdAt: FieldValue.serverTimestamp(),
              updatedAt: FieldValue.serverTimestamp(),
            },
            { merge: true }
          );

          tx.set(
            db.collection('pos_audit_events').doc(`server_${operationId}`),
            {
              operationId,
              action: 'table_force_clear',
              source: 'cloud_function',
              status: 'synced',
              branchIds: [branchId],
              orderIds: touchedOrderIds.slice(0, 100),
              actorId,
              actorUid,
              authorizedBy: outcome.approverStaffId || outcome.approverEmail || actorId,
              ...(outcome.approverUid ? { authorizedByUid: outcome.approverUid } : {}),
              ...(outcome.approverName ? { authorizedByName: outcome.approverName } : {}),
              ...(outcome.approverRole ? { authorizedByRole: outcome.approverRole } : {}),
              createdAt: FieldValue.serverTimestamp(),
              metadata: {
                branchId,
                tableId: effectiveTableId,
                ...(resolvedTableName ? { tableName: resolvedTableName } : {}),
                reason,
                prepaidInFlightResolution,
                pinVerifiedBy: outcome.matchedSource === 'manager_login_pin' ? 'manager_login_pin_scrypt_v1' : 'server_scrypt_v1',
                matchedPinSource: outcome.matchedSource || 'server',
                ...(outcome.approverName ? { authorizedByName: outcome.approverName } : {}),
                ...(outcome.approverRole ? { authorizedByRole: outcome.approverRole } : {}),
              },
            },
            { merge: true }
          );

          return { ...finalResult, _completedReservationIds: completedReservationIds };
        });

        const completedResIds = Array.isArray(txResult._completedReservationIds)
          ? txResult._completedReservationIds
          : [];
        delete txResult._completedReservationIds;
        if (completedResIds.length > 0) {
          try {
            const locksSnap = await branchRef
              .collection('reservationLocks')
              .where('tableId', '==', resolvedTableId)
              .where('status', '==', 'active')
              .limit(50)
              .get();
            const matchingLocks = locksSnap.docs.filter((doc) =>
              completedResIds.includes(String(doc.data()?.reservationId || '').trim())
            );
            if (matchingLocks.length > 0) {
              const lockBatch = db.batch();
              for (const doc of matchingLocks) {
                lockBatch.set(
                  doc.ref,
                  {
                    status: 'released',
                    releasedAt: FieldValue.serverTimestamp(),
                    releasedBy: actorName,
                    updatedAt: FieldValue.serverTimestamp(),
                  },
                  { merge: true }
                );
              }
              await lockBatch.commit();
            }
          } catch (lockErr) {
            logger.warn('[ForceClear] Reservation lock cleanup skipped:', lockErr?.message || lockErr);
          }
        }

        return { success: true, ...txResult };
      } catch (err) {
        if (err instanceof HttpsError) throw err;
        logger.error('[posForceClearTable] Unexpected error', {
          branchId,
          tableId,
          operationId,
          error: err?.stack || err?.message || String(err),
        });
        const isMissingIndex = err?.code === 9 || String(err?.message || '').toLowerCase().includes('requires an index');
        throw new HttpsError(
          isMissingIndex ? 'failed-precondition' : 'internal',
          isMissingIndex
            ? 'A required Firestore index is missing for force-clear queries. Deploy indexes and retry.'
            : 'Force Clear failed unexpectedly on the server. Please retry or check server logs.',
          {
            reason: isMissingIndex ? 'missing_firestore_index' : 'force_clear_server_error',
            operationId,
          }
        );
      }
    }
  );

  /**
   * Server-side PIN-authorized order cancellation (supports paid/advanced POS orders
   * initiated by a cashier after verifying the branch Manager/Force-Clear PIN).
   */
  exportsTarget.posCancelOrderWithManagerPin = onCall(
    { region: GCP_LOCATION, invoker: 'public' },
    async (request) => {
      if (!request.auth?.uid) {
        throw new HttpsError('unauthenticated', 'Authentication is required.', {
          reason: 'unauthenticated',
        });
      }

      const orderId = request.data?.orderId == null ? '' : String(request.data.orderId).trim();
      const pin = request.data?.pin == null ? '' : String(request.data.pin).trim();
      let branchId = request.data?.branchId == null ? '' : String(request.data.branchId).trim();
      const requestedTableId = request.data?.tableId == null ? '' : String(request.data.tableId).trim();
      const reason = String(request.data?.reason || 'Cancelled with Manager PIN').trim().slice(0, 500) || 'Cancelled with Manager PIN';
      const source = String(request.data?.source || 'pos').trim().slice(0, 80) || 'pos';
      const cancelledFromKitchen = request.data?.cancelledFromKitchen === true;

      if (!orderId) {
        throw new HttpsError('invalid-argument', 'Order ID is required.', { reason: 'missing_order_id' });
      }
      if (!isValidForceClearPinFormat(pin)) {
        throw new HttpsError('invalid-argument', 'Enter the 4-8 digit Manager PIN.', {
          reason: 'force_clear_pin_invalid_format',
        });
      }

      const orderRef = db.collection('Orders').doc(orderId);
      const initialOrderSnap = await orderRef.get();
      if (!initialOrderSnap.exists) {
        throw new HttpsError('not-found', 'Order not found.', { reason: 'order_not_found' });
      }
      const initialOrderData = initialOrderSnap.data() || {};
      if (!branchId) {
        const rawBIds = Array.isArray(initialOrderData.branchIds) ? initialOrderData.branchIds : [];
        branchId = String(rawBIds[0] || initialOrderData.branchId || '').trim();
      }
      if (!branchId) {
        throw new HttpsError('invalid-argument', 'Order branch is missing.', { reason: 'missing_branch' });
      }

      const resolvedTableId = requestedTableId || String(initialOrderData.tableId || '').trim();
      const { outcome, staff } = await verifyPinInternal({
        request,
        branchId,
        tableId: resolvedTableId || 'pos_override',
        pin,
      });
      if (!outcome.success) {
        throw new HttpsError(
          outcome.locked ? 'resource-exhausted' : 'permission-denied',
          outcome.message || 'Manager PIN verification failed.',
          { reason: outcome.reason || 'force_clear_pin_incorrect' }
        );
      }

      const actorId = staff?.id || request.auth.token?.email || request.auth.uid;
      const cancelResult = await db.runTransaction(async (tx) => {
        const orderSnap = await tx.get(orderRef);
        if (!orderSnap.exists) {
          throw new HttpsError('not-found', 'Order no longer exists.', { reason: 'order_not_found' });
        }
        const orderData = orderSnap.data() || {};
        const orderBranchIds = Array.isArray(orderData.branchIds)
          ? orderData.branchIds.map((b) => String(b || '').trim()).filter(Boolean)
          : (orderData.branchId ? [String(orderData.branchId).trim()] : []);
        if (orderBranchIds.length && !orderBranchIds.includes(branchId)) {
          throw new HttpsError('permission-denied', 'Order does not belong to the selected branch.', {
            reason: 'branch_denied',
          });
        }

        const currentStatus = String(orderData.status || '').trim().toLowerCase();
        if (currentStatus === 'cancelled') {
          return { alreadyCancelled: true, orderId, tableId: String(orderData.tableId || '').trim() };
        }

        const effectiveTableId = String(orderData.tableId || resolvedTableId || '').trim();
        const isDineIn = String(orderData.Order_type || orderData.orderType || '').toLowerCase().includes('dine');
        const branchRef = db.collection('Branch').doc(branchId);
        let branchSnap = null;
        let remainingActiveDocs = [];
        if (isDineIn && effectiveTableId) {
          branchSnap = await tx.get(branchRef);
          const tableOrdersSnap = await tx.get(
            db.collection('Orders')
              .where('branchIds', 'array-contains', branchId)
              .where('tableId', '==', effectiveTableId)
              .limit(100)
          );
          remainingActiveDocs = tableOrdersSnap.docs.filter((d) => {
            if (d.id === orderId) return false;
            const dStatus = String(d.data()?.status || '').trim().toLowerCase();
            return dStatus && !['cancelled', 'completed', 'delivered', 'collected', 'refunded'].includes(dStatus);
          });
        }

        const paidAmount = Number(orderData.paidAmount || 0);
        const paymentStatus = String(orderData.paymentStatus || '').trim().toLowerCase();
        const wasPaid = orderData.isPaid === true || paymentStatus === 'paid' || paidAmount > 0;
        const alreadyRefunded = paymentStatus === 'refunded' || orderData.refundStatus === 'refunded';

        const orderUpdate = {
          status: 'cancelled',
          orderStatus: 'cancelled',
          cancellationReason: reason,
          cancelledAt: FieldValue.serverTimestamp(),
          cancelledBy: actorId,
          cancelledByUid: request.auth.uid,
          cancelledViaManagerPin: true,
          managerPinAuthorizedAtMs: outcome.verifiedAtMs,
          managerPinMatchedSource: outcome.matchedSource || 'server',
          ...(outcome.approverUid ? { authorizedByUid: outcome.approverUid } : {}),
          ...(outcome.approverName ? { authorizedByName: outcome.approverName } : {}),
          ...(outcome.approverEmail ? { authorizedByEmail: outcome.approverEmail } : {}),
          ...(outcome.approverStaffId ? { authorizedBy: outcome.approverStaffId } : {}),
          ...(outcome.approverRole ? { authorizedByRole: outcome.approverRole } : {}),
          cancelledSource: source,
          cancelledFromKitchen,
          kitchenDecisionStatus: 'cancelled',
          'timestamps.cancelled': FieldValue.serverTimestamp(),
          lastUpdated: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
          ...(wasPaid && !alreadyRefunded ? {
            refundRequired: true,
            refundStatus: orderData.refundStatus || 'pending_refund',
          } : {}),
        };
        tx.update(orderRef, orderUpdate);

        if (branchSnap && branchSnap.exists && effectiveTableId && remainingActiveDocs.length === 0) {
          const bData = branchSnap.data() || {};
          const tableUpdate = {};
          for (const root of ['Tables', 'DineInTables', 'tables']) {
            if (bData[root] && typeof bData[root] === 'object' && !Array.isArray(bData[root])) {
              tableUpdate[`${root}.${effectiveTableId}.status`] = 'dirty';
              tableUpdate[`${root}.${effectiveTableId}.dirtyAt`] = FieldValue.serverTimestamp();
              tableUpdate[`${root}.${effectiveTableId}.currentOrderId`] = FieldValue.delete();
              tableUpdate[`${root}.${effectiveTableId}.activeOrderIds`] = [];
              tableUpdate[`${root}.${effectiveTableId}.occupiedAt`] = FieldValue.delete();
              tableUpdate[`${root}.${effectiveTableId}.occupiedSource`] = FieldValue.delete();
              tableUpdate[`${root}.${effectiveTableId}.occupiedReservationId`] = FieldValue.delete();
            }
          }
          if (Object.keys(tableUpdate).length) {
            tx.update(branchRef, tableUpdate);
          }
        }

        const auditRef = db.collection('pos_audit_events').doc(`pin_cancel_${orderId}_${Date.now()}`);
        tx.set(auditRef, {
          action: wasPaid ? 'paid_order_pin_cancelled' : 'order_pin_cancelled',
          orderIds: [orderId],
          branchIds: [branchId],
          branchId,
          actorId,
          actorUid: request.auth.uid,
          authorizedBy: outcome.approverStaffId || outcome.approverEmail || actorId,
          authorizedByUid: outcome.approverUid || request.auth.uid,
          ...(outcome.approverName ? { authorizedByName: outcome.approverName } : {}),
          ...(outcome.approverEmail ? { authorizedByEmail: outcome.approverEmail } : {}),
          ...(outcome.approverRole ? { authorizedByRole: outcome.approverRole } : {}),
          matchedPinSource: outcome.matchedSource || 'server',
          reason,
          source,
          wasPaid,
          createdAt: FieldValue.serverTimestamp(),
        });

        return { alreadyCancelled: false, orderId, tableId: effectiveTableId, wasPaid };
      });

      return { success: true, ...cancelResult };
    }
  );
}

module.exports = {
  LEGACY_PUBLIC_PIN_FIELDS,
  MAX_FAILED_ATTEMPTS,
  LOCKOUT_DURATION_MS,
  isValidForceClearPinFormat,
  staffRoleKey,
  computeLegacyForceClearPinHash,
  isManagerOrAdminStaff,
  isManagerOverrideRole,
  evaluatePersonalManagerPinMatch,
  lookupPersonalManagerPinCandidate,
  branchAssignments,
  branchNameAliases,
  canStaffAccessBranch,
  resolveTableLegacySecret,
  extractLegacyBranchPinSecret,
  verifyForceClearCandidate,
  buildLegacySecretStripPatch,
  attemptDocId,
  isValidOperationId,
  totalAmountFromOrderData,
  paidAmountFromOrderData,
  paymentStatusFromOrderData,
  isPrepaidKitchenInFlight,
  classifyForceClearOrder,
  resolveBranchTableTarget,
  registerForceClearPinFunctions,
};
