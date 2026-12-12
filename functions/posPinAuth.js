'use strict';

const crypto = require('crypto');

const POS_PIN_REGEX = /^\d{4,6}$/;
const POS_PIN_PEPPER = process.env.POS_PIN_PEPPER || 'zayka_qore_pos_pin_lookup_v1';
const MAX_FAILED_PIN_ATTEMPTS = 5;
const PIN_LOCKOUT_MS = 2 * 60 * 1000;

function isValidPosPin(pin) {
  return typeof pin === 'string' && POS_PIN_REGEX.test(pin.trim());
}

function normalizeEmailId(value) {
  return (value || '').toString().trim().toLowerCase();
}

function computePinLookup(pin) {
  return crypto
    .createHmac('sha256', POS_PIN_PEPPER)
    .update(String(pin).trim())
    .digest('hex');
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
    key === 'developer' ||
    key === 'master'
  );
}

function canManageTargetStaff({ callerEmail, callerData, targetId, targetData }) {
  const normCaller = normalizeEmailId(callerEmail);
  const normTarget = normalizeEmailId(targetId);
  const normTargetEmail = normalizeEmailId(targetData?.email);
  if (!normCaller || !callerData || callerData.isActive === false) {
    return false;
  }
  if (normCaller === normTarget || (normTargetEmail && normCaller === normTargetEmail)) {
    return true;
  }

  const callerRole = normalizeRoleKey(callerData.roleNormalized || callerData.role || callerData.staffType);
  const targetRole = normalizeRoleKey(targetData?.roleNormalized || targetData?.role || targetData?.staffType);

  if (isSuperAdminRole(callerRole)) {
    // Only dev_admin can modify dev_admin, otherwise super_admin manages everyone
    if (targetRole === 'dev_admin' && callerRole !== 'dev_admin') {
      return false;
    }
    return true;
  }

  const callerCanManage =
    callerRole === 'branch_admin' ||
    callerRole === 'admin' ||
    callerRole === 'branch_manager' ||
    callerData?.permissions?.canManageStaff === true;

  if (!callerCanManage) return false;
  if (isSuperAdminRole(targetRole)) return false;

  const callerBranches = Array.isArray(callerData.branchIds)
    ? callerData.branchIds.map(String)
    : callerData.branchId
        ? [String(callerData.branchId)]
        : [];
  const targetBranches = Array.isArray(targetData?.branchIds)
    ? targetData.branchIds.map(String)
    : targetData?.branchId
        ? [String(targetData.branchId)]
        : [];

  if (callerBranches.includes('*') || callerBranches.includes('all')) {
    return true;
  }
  return targetBranches.some((b) => callerBranches.includes(b));
}

function resolveRateLimitBucketKey(request) {
  const forwarded = request?.rawRequest?.headers?.['x-forwarded-for'];
  const firstForwarded = Array.isArray(forwarded)
    ? forwarded[0]
    : typeof forwarded === 'string'
        ? forwarded.split(',')[0]
        : '';
  const rawIp =
    (firstForwarded || request?.rawRequest?.ip || request?.data?.deviceKey || 'default')
      .toString()
      .trim();
  return crypto.createHash('sha256').update(`pos_pin_rl|${rawIp}`).digest('hex').slice(0, 32);
}

async function findStaffDoc(db, staffIdOrEmail) {
  const raw = (staffIdOrEmail || '').toString().trim();
  const normalized = normalizeEmailId(raw);
  if (!raw) return null;

  const candidateIds = raw !== normalized && !raw.includes('@')
    ? [raw, normalized]
    : [normalized];

  for (const col of ['staff', 'Staff']) {
    for (const docId of candidateIds) {
      const snap = await db.collection(col).doc(docId).get();
      if (snap.exists) {
        return { collection: col, ref: snap.ref, id: snap.id, data: snap.data() || {} };
      }
    }
    const emailQuery = await db
      .collection(col)
      .where('email', '==', normalized)
      .limit(1)
      .get();
    if (!emailQuery.empty) {
      const snap = emailQuery.docs[0];
      return { collection: col, ref: snap.ref, id: snap.id, data: snap.data() || {} };
    }
  }
  return null;
}

function registerPosPinAuthFunctions(exportsTarget, deps) {
  const { onCall, HttpsError, logger, GCP_LOCATION, db, admin, FieldValue } = deps;

  exportsTarget.setStaffPosPin = onCall(
    { region: GCP_LOCATION, invoker: 'public', maxInstances: 2, memory: '256MiB', cpu: 'gcf_gen1' },
    async (request) => {
      if (!request.auth) {
        throw new HttpsError('unauthenticated', 'You must be signed in to manage POS PINs.');
      }

      const callerEmail = normalizeEmailId(request.auth.token?.email);
      if (!callerEmail) {
        throw new HttpsError('permission-denied', 'Authenticated account is missing an email identity.');
      }

      const rawTargetInput = (request.data?.staffId || callerEmail).toString().trim();
      const targetId = rawTargetInput.includes('@') ? normalizeEmailId(rawTargetInput) : rawTargetInput;
      const rawPin = request.data?.pin == null ? '' : String(request.data.pin).trim();
      const clearPin = request.data?.clear === true || rawPin === '';

      if (!clearPin && !isValidPosPin(rawPin)) {
        throw new HttpsError('invalid-argument', 'POS PIN must be 4 to 6 numeric digits.');
      }

      const callerStaff = await findStaffDoc(db, callerEmail);
      const targetStaff = await findStaffDoc(db, targetId);
      if (!targetStaff) {
        throw new HttpsError('not-found', `Staff record not found for ${targetId}.`);
      }

      const canonicalTargetId = targetStaff.id;
      const callerData = callerStaff?.data || {
        role: request.auth.token?.roleNormalized || request.auth.token?.role,
        isActive: true,
      };

      const allowed = canManageTargetStaff({
        callerEmail,
        callerData,
        targetId: canonicalTargetId,
        targetData: targetStaff.data,
      });

      if (!allowed) {
        throw new HttpsError(
          'permission-denied',
          'You do not have permission to update this staff member\'s POS PIN.'
        );
      }

      const credRef = db.collection('pos_pin_credentials').doc(canonicalTargetId);

      if (clearPin) {
        await credRef.delete();
        await targetStaff.ref.set(
          {
            hasPosPin: false,
            posPinUpdatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
        logger.log(`[POS PIN] Cleared PIN for ${canonicalTargetId} by ${callerEmail}`);
        return { success: true, hasPosPin: false, staffId: canonicalTargetId };
      }

      const pinLookup = computePinLookup(rawPin);
      const existingMatches = await db
        .collection('pos_pin_credentials')
        .where('pinLookup', '==', pinLookup)
        .get();

      for (const existingDoc of existingMatches.docs) {
        if (existingDoc.id === canonicalTargetId) continue;
        const owner = await findStaffDoc(db, existingDoc.id);
        if (owner && owner.data.isActive !== false) {
          throw new HttpsError(
            'invalid-argument',
            'You cannot use this PIN. Please choose a different 4-6 digit PIN.'
          );
        }
        // Clean up orphaned/inactive credential doc automatically
        await existingDoc.ref.delete();
      }

      const { salt, hash } = createSaltedPinSecret(rawPin);
      const targetEmail = normalizeEmailId(targetStaff.data.email || targetStaff.id);

      let userRecord;
      try {
        userRecord = await admin.auth().getUserByEmail(targetEmail);
      } catch (err) {
        if (err?.code === 'auth/user-not-found') {
          const displayName = (targetStaff.data.name || targetEmail.split('@')[0] || 'Staff').toString().trim();
          userRecord = await admin.auth().createUser({
            email: targetEmail,
            emailVerified: true,
            displayName,
          });
        } else {
          logger.error('[POS PIN] Auth lookup failed while setting PIN:', err);
          throw new HttpsError('internal', 'Unable to verify staff authentication account.');
        }
      }

      await credRef.set({
        staffId: canonicalTargetId,
        email: targetEmail,
        uid: userRecord.uid,
        pinLookup,
        pinHash: hash,
        pinSalt: salt,
        updatedAt: FieldValue.serverTimestamp(),
        updatedBy: callerEmail,
      });

      const staffPinPatch = {
        hasPosPin: true,
        posPinUpdatedAt: FieldValue.serverTimestamp(),
      };
      if (targetStaff.data.uid !== userRecord.uid) {
        staffPinPatch.uid = userRecord.uid;
      }
      await targetStaff.ref.set(staffPinPatch, { merge: true });

      logger.log(`[POS PIN] Updated PIN for ${canonicalTargetId} by ${callerEmail}`);
      return { success: true, hasPosPin: true, staffId: canonicalTargetId };
    }
  );

  exportsTarget.loginWithPosPin = onCall(
    { region: GCP_LOCATION, invoker: 'public', maxInstances: 2, memory: '256MiB', cpu: 'gcf_gen1' },
    async (request) => {
      const rawPin = request.data?.pin == null ? '' : String(request.data.pin).trim();
      if (!isValidPosPin(rawPin)) {
        throw new HttpsError('invalid-argument', 'Please enter a 4 to 6 digit numeric PIN.');
      }

      const bucketKey = resolveRateLimitBucketKey(request);
      const rlRef = db.collection('pos_pin_rate_limits').doc(bucketKey);
      const nowMs = Date.now();

      try {
        const rlSnap = await rlRef.get();
        if (rlSnap.exists) {
          const rlData = rlSnap.data() || {};
          const lockedUntilMs =
            typeof rlData.lockedUntilMs === 'number' ? rlData.lockedUntilMs : 0;
          if (lockedUntilMs > nowMs) {
            const waitSecs = Math.max(1, Math.ceil((lockedUntilMs - nowMs) / 1000));
            throw new HttpsError(
              'resource-exhausted',
              `Too many failed PIN attempts. Try again in ${waitSecs}s.`
            );
          }
        }
      } catch (err) {
        if (err instanceof HttpsError) throw err;
        logger.warn('[POS PIN] Rate limit read fallback:', err?.message || err);
      }

      const pinLookup = computePinLookup(rawPin);
      const candidates = await db
        .collection('pos_pin_credentials')
        .where('pinLookup', '==', pinLookup)
        .limit(5)
        .get();

      let matchedCred = null;
      for (const doc of candidates.docs) {
        const d = doc.data() || {};
        if (verifySaltedPinSecret(rawPin, d.pinSalt, d.pinHash)) {
          matchedCred = { id: doc.id, ...d };
          break;
        }
      }

      if (!matchedCred) {
        let attempts = 1;
        let lockedUntilMs = 0;
        try {
          const rlSnap = await rlRef.get();
          const prev = rlSnap.exists ? rlSnap.data() || {} : {};
          const prevLockedUntil = typeof prev.lockedUntilMs === 'number' ? prev.lockedUntilMs : 0;
          const prevAttempts = prevLockedUntil > 0 && prevLockedUntil <= nowMs
            ? 0
            : Number(prev.failedAttempts || 0);
          attempts = prevAttempts + 1;
          if (attempts >= MAX_FAILED_PIN_ATTEMPTS) {
            lockedUntilMs = nowMs + PIN_LOCKOUT_MS;
          }
          await rlRef.set({
            failedAttempts: attempts,
            lockedUntilMs,
            updatedAt: FieldValue.serverTimestamp(),
          });
        } catch (rlErr) {
          logger.warn('[POS PIN] Rate limit write failed:', rlErr?.message || rlErr);
        }

        if (lockedUntilMs > nowMs) {
          throw new HttpsError(
            'resource-exhausted',
            'Too many failed PIN attempts. Locked for 2 minutes.'
          );
        }
        const remaining = Math.max(0, MAX_FAILED_PIN_ATTEMPTS - attempts);
        throw new HttpsError(
          'unauthenticated',
          remaining > 0
            ? `Invalid POS PIN (${remaining} attempts remaining).`
            : 'Invalid POS PIN.'
        );
      }

      const staffDoc = await findStaffDoc(db, matchedCred.staffId || matchedCred.email);
      if (!staffDoc) {
        throw new HttpsError('permission-denied', 'Staff profile no longer exists.');
      }
      if (staffDoc.data.isActive === false) {
        throw new HttpsError(
          'permission-denied',
          'This staff account is inactive. Contact an administrator.'
        );
      }

      const email = normalizeEmailId(staffDoc.data.email || matchedCred.email || staffDoc.id);
      const staffName = (staffDoc.data.name || email.split('@')[0] || 'Staff').toString().trim();

      let userRecord;
      try {
        userRecord = await admin.auth().getUserByEmail(email);
      } catch (err) {
        if (err?.code === 'auth/user-not-found') {
          userRecord = await admin.auth().createUser({
            email,
            emailVerified: true,
            displayName: staffName,
          });
          await staffDoc.ref.set({ uid: userRecord.uid }, { merge: true });
        } else {
          logger.error('[POS PIN] Auth lookup failed:', err);
          throw new HttpsError('internal', 'Unable to verify staff authentication account.');
        }
      }

      if (staffDoc.data.uid !== userRecord.uid) {
        await staffDoc.ref.set({ uid: userRecord.uid }, { merge: true });
      }

      if (userRecord.disabled) {
        throw new HttpsError(
          'permission-denied',
          'This login has been disabled. Contact an administrator.'
        );
      }

      try {
        await rlRef.delete();
      } catch (_) {}

      const customToken = await admin.auth().createCustomToken(userRecord.uid, {
        staffEmail: email,
        staffDocId: staffDoc.id,
      });
      logger.log(`[POS PIN] Issued custom token for ${email} (uid=${userRecord.uid})`);

      return {
        customToken,
        email,
        name: staffName,
        role: (staffDoc.data.roleNormalized || staffDoc.data.role || 'staff').toString(),
      };
    }
  );
}

module.exports = {
  isValidPosPin,
  computePinLookup,
  createSaltedPinSecret,
  verifySaltedPinSecret,
  canManageTargetStaff,
  registerPosPinAuthFunctions,
};
