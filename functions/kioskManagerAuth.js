'use strict';

const crypto = require('crypto');
const { isActiveStaff } = require('./posRoleAccess');
const { lookupPersonalManagerPinCandidate } = require('./posForceClearPin');

const KIOSK_PIN_REGEX = /^\d{4,6}$/;
const MAX_FAILED_ATTEMPTS = 5;
const LOCKOUT_MS = 2 * 60 * 1000;

function isValidKioskPin(pin) {
  return typeof pin === 'string' && KIOSK_PIN_REGEX.test(pin.trim());
}

function createSaltedPinSecret(pin) {
  const salt = crypto.randomBytes(16).toString('hex');
  const hash = crypto.scryptSync(String(pin).trim(), salt, 32).toString('hex');
  return { salt, hash };
}

function verifySaltedPinSecret(pin, salt, expectedHashHex) {
  if (!salt || !expectedHashHex) return false;
  try {
    const derived = crypto.scryptSync(String(pin).trim(), String(salt), 32);
    const expected = Buffer.from(String(expectedHashHex), 'hex');
    if (derived.length !== expected.length) return false;
    return crypto.timingSafeEqual(derived, expected);
  } catch (_) {
    return false;
  }
}

function normalizeScopeDocId(branchId) {
  const raw = String(branchId || '').trim();
  if (!raw) return 'global';
  return raw.replace(/[^a-zA-Z0-9_-]/g, '_').slice(0, 120) || 'global';
}

function normalizeRoleKey(raw) {
  return String(raw || '')
    .trim()
    .toLowerCase()
    .replace(/[\s-]+/g, '_');
}

function hasBranchManagerAccess(staffData, branchId) {
  if (!staffData || !isActiveStaff(staffData)) return false;
  const role = normalizeRoleKey(staffData.roleNormalized || staffData.role || staffData.staffType);
  const isSuper = ['super_admin', 'superadmin', 'owner', 'dev_admin', 'devadmin', 'developer', 'master'].includes(role);
  if (isSuper) return true;
  const isBranchAdmin = ['branch_admin', 'branchadmin', 'admin', 'branch_manager', 'branchmanager', 'manager'].includes(role);
  const perms = staffData.permissions && typeof staffData.permissions === 'object' ? staffData.permissions : {};
  const canManage = isBranchAdmin || perms.canManageSettings === true;
  if (!canManage) return false;
  const rawBranches = [
    ...(Array.isArray(staffData.branchIds) ? staffData.branchIds : []),
    ...(Array.isArray(staffData.assignedBranchIds) ? staffData.assignedBranchIds : []),
    ...(staffData.branchId ? [staffData.branchId] : []),
  ].map((b) => String(b || '').trim()).filter(Boolean);
  if (!branchId || branchId === 'global') return isSuper;
  return rawBranches.includes('*') || rawBranches.includes('all') || rawBranches.includes(String(branchId).trim());
}

function registerKioskManagerAuthFunctions(exportsTarget, {
  onCall,
  HttpsError,
  GCP_LOCATION,
  db,
  FieldValue,
  loadCallableStaffData,
}) {
  const runtimeOpts = {
    region: GCP_LOCATION,
    invoker: 'public',
    maxInstances: 5,
    memory: '256MiB',
    cpu: 'gcf_gen1',
  };

  exportsTarget.setKioskManagerPin = onCall(runtimeOpts, async (request) => {
    if (!request.auth?.uid) {
      throw new HttpsError('unauthenticated', 'Authentication required.');
    }
    const staffMatch = await loadCallableStaffData(request.auth);
    if (!staffMatch?.data || !isActiveStaff(staffMatch.data)) {
      throw new HttpsError('permission-denied', 'Active staff profile required.');
    }
    const branchId = String(request.data?.branchId || '').trim();
    if (!hasBranchManagerAccess(staffMatch.data, branchId)) {
      throw new HttpsError('permission-denied', 'You do not have permission to update the kiosk manager PIN.');
    }
    const pin = String(request.data?.pin || '').trim();
    if (!isValidKioskPin(pin)) {
      throw new HttpsError('invalid-argument', 'Kiosk manager PIN must be 4 to 6 digits.');
    }

    const docId = normalizeScopeDocId(branchId);
    const { salt, hash } = createSaltedPinSecret(pin);
    await db.collection('kiosk_pin_credentials').doc(docId).set({
      branchId: branchId || null,
      salt,
      hash,
      updatedByUid: request.auth.uid,
      updatedAt: FieldValue.serverTimestamp(),
      failedAttempts: 0,
      lockedUntilMs: 0,
    }, { merge: true });

    // Remove any legacy plaintext PIN from config/kiosk_settings*
    const settingsDoc = branchId ? `kiosk_settings_${branchId}` : 'kiosk_settings';
    await db.collection('config').doc(settingsDoc).set({
      managerPinConfigured: true,
      managerPin: FieldValue.delete(),
      updatedAt: FieldValue.serverTimestamp(),
    }, { merge: true }).catch(() => {});

    return { success: true, scope: docId };
  });

  exportsTarget.verifyKioskManagerPin = onCall(runtimeOpts, async (request) => {
    if (!request.auth?.uid) {
      throw new HttpsError('unauthenticated', 'Authentication required.');
    }
    const staffMatch = await loadCallableStaffData(request.auth);
    if (!staffMatch?.data || !isActiveStaff(staffMatch.data)) {
      throw new HttpsError('permission-denied', 'Active staff profile required.');
    }
    const branchId = String(request.data?.branchId || '').trim();
    const pin = String(request.data?.pin || '').trim();
    if (!isValidKioskPin(pin)) {
      return { valid: false, reason: 'invalid_format' };
    }

    const branchDocId = normalizeScopeDocId(branchId);
    const branchCredRef = db.collection('kiosk_pin_credentials').doc(branchDocId);
    const globalCredRef = db.collection('kiosk_pin_credentials').doc('global');

    // Load branch doc (best-effort) so branch name aliases work in manager checks.
    let branchData = {};
    if (branchId && branchId !== 'global') {
      try {
        const bSnap = await db.collection('Branch').doc(branchId).get();
        if (bSnap.exists) branchData = bSnap.data() || {};
      } catch (_) {}
    }

    const personalCheck = await lookupPersonalManagerPinCandidate({
      db,
      pin,
      branchId,
      branchData,
    }).catch(() => ({ matched: false, valid: false, reason: 'lookup_error', approver: null }));

    const runVerification = async (tx) => {
      let targetRef = branchCredRef;
      let snap = await tx.get(branchCredRef);
      if (!snap.exists && branchDocId !== 'global') {
        targetRef = globalCredRef;
        snap = await tx.get(globalCredRef);
      }

      const hasSharedPin = Boolean(snap.exists && snap.data()?.salt && snap.data()?.hash);
      const data = snap.exists ? snap.data() || {} : {};
      const nowMs = Date.now();
      const lockedUntilMs = Number(data.lockedUntilMs || 0);
      if (lockedUntilMs > nowMs) {
        const waitSeconds = Math.ceil((lockedUntilMs - nowMs) / 1000);
        return { valid: false, reason: 'locked', waitSeconds };
      }

      if (personalCheck.valid) {
        if (snap.exists) {
          tx.set(targetRef, {
            failedAttempts: 0,
            lockedUntilMs: 0,
            lastVerifiedAt: FieldValue.serverTimestamp(),
          }, { merge: true });
        }
        return {
          valid: true,
          matchedSource: 'manager_login_pin',
          ...(personalCheck.approver?.uid ? { approverUid: personalCheck.approver.uid } : {}),
          ...(personalCheck.approver?.name ? { approverName: personalCheck.approver.name } : {}),
          ...(personalCheck.approver?.email ? { approverEmail: personalCheck.approver.email } : {}),
          ...(personalCheck.approver?.role ? { approverRole: personalCheck.approver.role } : {}),
        };
      }

      if (hasSharedPin) {
        const ok = verifySaltedPinSecret(pin, data.salt, data.hash);
        if (ok) {
          tx.set(targetRef, {
            failedAttempts: 0,
            lockedUntilMs: 0,
            lastVerifiedAt: FieldValue.serverTimestamp(),
          }, { merge: true });
          return { valid: true, matchedSource: 'kiosk_shared_pin' };
        }
      }

      if (!snap.exists && !personalCheck.matched) {
        return { valid: false, reason: 'not_configured' };
      }

      const nextAttempts = Number(data.failedAttempts || 0) + 1;
      const lockUntil = nextAttempts >= MAX_FAILED_ATTEMPTS ? nowMs + LOCKOUT_MS : 0;
      if (snap.exists || hasSharedPin) {
        tx.set(targetRef, {
          failedAttempts: nextAttempts,
          lockedUntilMs: lockUntil,
        }, { merge: true });
      }

      if (lockUntil > 0) {
        return { valid: false, reason: 'locked', waitSeconds: Math.ceil(LOCKOUT_MS / 1000) };
      }
      if (personalCheck.matched) {
        return {
          valid: false,
          reason: personalCheck.reason || 'not_branch_manager',
          attemptsRemaining: Math.max(0, MAX_FAILED_ATTEMPTS - nextAttempts),
        };
      }
      return {
        valid: false,
        reason: 'incorrect',
        attemptsRemaining: Math.max(0, MAX_FAILED_ATTEMPTS - nextAttempts),
      };
    };

    if (typeof db.runTransaction === 'function') {
      return db.runTransaction(runVerification);
    }
    return runVerification({
      get: (ref) => ref.get(),
      set: (ref, payload, opts) => ref.set(payload, opts),
    });
  });
}

module.exports = {
  isValidKioskPin,
  createSaltedPinSecret,
  verifySaltedPinSecret,
  normalizeScopeDocId,
  hasBranchManagerAccess,
  registerKioskManagerAuthFunctions,
};
