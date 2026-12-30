'use strict';

const crypto = require('crypto');

const POS_PIN_REGEX = /^\d{4,6}$/;
const BASIC_EMAIL_REGEX = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const POS_PIN_PEPPER = process.env.POS_PIN_PEPPER || 'zayka_qore_pos_pin_lookup_v1';
const MAX_FAILED_PIN_ATTEMPTS = 5;
const PIN_LOCKOUT_MS = 2 * 60 * 1000;

function isValidPosPin(pin) {
  return typeof pin === 'string' && POS_PIN_REGEX.test(pin.trim());
}

function isValidEmail(email) {
  return typeof email === 'string' && BASIC_EMAIL_REGEX.test(email.trim());
}

function makeTraceId(prefix = 'pin') {
  return `${prefix}_${crypto.randomBytes(4).toString('hex')}`;
}

function classifyPinAuthError(err) {
  const code = String(err?.code || err?.errorInfo?.code || '').toLowerCase();
  const msg = String(err?.message || err?.errorInfo?.message || err || '').toLowerCase();

  // IAM Credentials API / signBlob missing on Cloud Functions Gen 2 runtime SA
  if (
    msg.includes('signblob') ||
    msg.includes('iamcredentials') ||
    msg.includes('serviceaccounttokencreator') ||
    msg.includes('permission \'iam.serviceaccounts') ||
    msg.includes('failed to sign') ||
    code.includes('insufficient-permission')
  ) {
    return {
      code: 'failed-precondition',
      reason: 'custom_token_signing_failed',
      message:
        'POS PIN sign-in requires server token signing permission. Please sign in with email and password or ask an administrator to enable Token Creator.',
    };
  }

  // Missing Firestore index
  if (code === 'failed-precondition' || msg.includes('requires an index')) {
    return {
      code: 'failed-precondition',
      reason: 'missing_index',
      message: 'POS PIN login is still initializing on the server. Please try again in a moment or sign in with email and password.',
    };
  }

  // Transient upstream / network / deadline failures
  if (
    code === 'unavailable' ||
    code === 'deadline-exceeded' ||
    code === 'aborted' ||
    msg.includes('timeout') ||
    msg.includes('econnreset') ||
    msg.includes('etimedout') ||
    msg.includes('temporarily unavailable')
  ) {
    return {
      code: 'unavailable',
      reason: 'transient_backend_error',
      message: 'Authentication server is temporarily busy. Please try again in a moment.',
    };
  }

  if (code === 'resource-exhausted' || msg.includes('quota')) {
    return {
      code: 'resource-exhausted',
      reason: 'rate_or_quota_limit',
      message: 'Too many PIN login requests right now. Please wait a moment and try again.',
    };
  }

  return {
    code: 'internal',
    reason: 'unexpected_pin_error',
    message: 'PIN sign-in encountered an unexpected server issue. Please sign in with email and password or try again.',
  };
}

function isTransientPinError(err) {
  const c = classifyPinAuthError(err);
  return c.code === 'unavailable';
}

async function resolveOrCreateAuthUser({ admin, email, displayName, fallbackUid, logger, traceId }) {
  // 1. Primary lookup by canonical email
  try {
    return await admin.auth().getUserByEmail(email);
  } catch (err) {
    if (err?.code !== 'auth/user-not-found') {
      throw err;
    }
  }

  // 2. Fallback lookup by stored UID (handles email updates without duplicating Auth accounts)
  if (fallbackUid && String(fallbackUid).trim()) {
    try {
      const byUid = await admin.auth().getUser(String(fallbackUid).trim());
      if (byUid) return byUid;
    } catch (uidErr) {
      if (uidErr?.code !== 'auth/user-not-found') {
        logger?.warn?.(`[POS PIN][${traceId}] Fallback getUser(${fallbackUid}) failed:`, uidErr?.message || uidErr);
      }
    }
  }

  // 3. Provision Auth user cleanly, handling concurrent email-already-exists race
  try {
    return await admin.auth().createUser({
      email,
      emailVerified: true,
      displayName: displayName || email.split('@')[0] || 'Staff',
    });
  } catch (createErr) {
    if (createErr?.code === 'auth/email-already-exists') {
      return await admin.auth().getUserByEmail(email);
    }
    throw createErr;
  }
}

async function createCustomTokenWithRetry({ admin, uid, claims, logger, traceId }) {
  let lastErr;
  for (let attempt = 1; attempt <= 2; attempt++) {
    try {
      return await admin.auth().createCustomToken(uid, claims);
    } catch (err) {
      lastErr = err;
      if (attempt < 2 && isTransientPinError(err)) {
        logger?.warn?.(`[POS PIN][${traceId}] Retrying createCustomToken after transient error:`, err?.message || err);
        await new Promise((r) => setTimeout(r, 250));
        continue;
      }
      break;
    }
  }
  throw lastErr;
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
    {
      region: GCP_LOCATION,
      invoker: 'public',
      maxInstances: 5,
      timeoutSeconds: 30,
      memory: '256MiB',
      cpu: 'gcf_gen1',
    },
    async (request) => {
      const traceId = makeTraceId('setpin');
      let stage = 'validate_caller';
      try {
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

        stage = 'staff_lookup';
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
          stage = 'clear_pin';
          await credRef.delete();
          await targetStaff.ref.set(
            {
              hasPosPin: false,
              posPinUpdatedAt: FieldValue.serverTimestamp(),
            },
            { merge: true }
          );
          logger.log(`[POS PIN][${traceId}] Cleared PIN for ${canonicalTargetId} by ${callerEmail}`);
          return { success: true, hasPosPin: false, staffId: canonicalTargetId };
        }

        stage = 'pin_collision_check';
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
        if (!isValidEmail(targetEmail)) {
          throw new HttpsError(
            'failed-precondition',
            'This staff profile does not have a valid email address linked.',
            { reason: 'invalid_staff_email', traceId }
          );
        }

        stage = 'auth_user_resolve';
        const displayName = (targetStaff.data.name || targetEmail.split('@')[0] || 'Staff').toString().trim();
        const userRecord = await resolveOrCreateAuthUser({
          admin,
          email: targetEmail,
          displayName,
          fallbackUid: targetStaff.data.uid,
          logger,
          traceId,
        });

        stage = 'save_pin_credential';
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

        logger.log(`[POS PIN][${traceId}] Updated PIN for ${canonicalTargetId} by ${callerEmail}`);
        return { success: true, hasPosPin: true, staffId: canonicalTargetId };
      } catch (err) {
        if (err instanceof HttpsError) throw err;
        const classified = classifyPinAuthError(err);
        logger.error(`[POS PIN][${traceId}] setStaffPosPin failed at stage=${stage}:`, {
          code: err?.code,
          message: err?.message || String(err),
          stack: err?.stack,
          classified,
        });
        throw new HttpsError(classified.code, classified.message, {
          reason: classified.reason,
          stage,
          traceId,
        });
      }
    }
  );

  exportsTarget.loginWithPosPin = onCall(
    {
      region: GCP_LOCATION,
      invoker: 'public',
      maxInstances: 5,
      timeoutSeconds: 30,
      memory: '256MiB',
      cpu: 'gcf_gen1',
    },
    async (request) => {
      const traceId = makeTraceId('loginpin');
      let stage = 'validate_input';
      try {
        const rawPin = request.data?.pin == null ? '' : String(request.data.pin).trim();
        if (!isValidPosPin(rawPin)) {
          throw new HttpsError('invalid-argument', 'Please enter a 4 to 6 digit numeric PIN.');
        }

        stage = 'rate_limit_check';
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
          logger.warn(`[POS PIN][${traceId}] Rate limit read fallback:`, err?.message || err);
        }

        stage = 'pin_lookup';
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
          stage = 'rate_limit_increment';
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
            logger.warn(`[POS PIN][${traceId}] Rate limit write failed:`, rlErr?.message || rlErr);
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

        stage = 'staff_lookup';
        const staffDoc = await findStaffDoc(db, matchedCred.staffId || matchedCred.email || matchedCred.id);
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
        if (!isValidEmail(email)) {
          logger.error(`[POS PIN][${traceId}] Staff profile missing valid email for doc=${staffDoc.id}`);
          throw new HttpsError(
            'failed-precondition',
            'Your staff profile is missing a valid email address. Contact an administrator.',
            { reason: 'invalid_staff_email', traceId }
          );
        }
        const staffName = (staffDoc.data.name || email.split('@')[0] || 'Staff').toString().trim();

        stage = 'auth_user_resolve';
        const userRecord = await resolveOrCreateAuthUser({
          admin,
          email,
          displayName: staffName,
          fallbackUid: matchedCred.uid || staffDoc.data.uid,
          logger,
          traceId,
        });

        // Non-fatal UID metadata sync — never fail a valid PIN login over bookkeeping.
        if (staffDoc.data.uid !== userRecord.uid) {
          try {
            await staffDoc.ref.set({ uid: userRecord.uid }, { merge: true });
          } catch (syncErr) {
            logger.warn(`[POS PIN][${traceId}] Non-fatal staff UID sync failed:`, syncErr?.message || syncErr);
          }
        }

        if (userRecord.disabled) {
          throw new HttpsError(
            'permission-denied',
            'This login has been disabled. Contact an administrator.'
          );
        }

        // Clear rate-limit bucket (non-fatal)
        try {
          await rlRef.delete();
        } catch (_) {}

        stage = 'custom_token_sign';
        const claims = {
          staffEmail: email,
          staffDocId: String(staffDoc.id),
        };
        const customToken = await createCustomTokenWithRetry({
          admin,
          uid: userRecord.uid,
          claims,
          logger,
          traceId,
        });
        logger.log(`[POS PIN][${traceId}] Issued custom token for ${email} (uid=${userRecord.uid})`);

        return {
          customToken,
          email,
          name: staffName,
          role: (staffDoc.data.roleNormalized || staffDoc.data.role || 'staff').toString(),
        };
      } catch (err) {
        if (err instanceof HttpsError) throw err;
        const classified = classifyPinAuthError(err);
        logger.error(`[POS PIN][${traceId}] loginWithPosPin failed at stage=${stage}:`, {
          code: err?.code,
          message: err?.message || String(err),
          stack: err?.stack,
          classified,
        });
        throw new HttpsError(classified.code, classified.message, {
          reason: classified.reason,
          stage,
          traceId,
        });
      }
    }
  );
}

module.exports = {
  isValidPosPin,
  isValidEmail,
  classifyPinAuthError,
  computePinLookup,
  createSaltedPinSecret,
  verifySaltedPinSecret,
  canManageTargetStaff,
  findStaffDoc,
  registerPosPinAuthFunctions,
};
