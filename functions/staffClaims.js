'use strict';

function normalizeStaffRole(value) {
  return String(value || '')
    .trim()
    .toLowerCase()
    .replace(/[\s-]+/g, '_');
}

function staffBranchIds(data = {}) {
  const branchIds = new Set();
  for (const field of ['branchIds', 'assignedBranchIds', 'branchId']) {
    const raw = data[field];
    const values = Array.isArray(raw) ? raw : [raw];
    for (const value of values) {
      const id = String(value ?? '').trim();
      if (id) branchIds.add(id);
    }
  }
  return [...branchIds];
}

function buildStaffAuthClaims(existingClaims, staff, staffDocId, staffCollection = 'staff') {
  const role = normalizeStaffRole(
    staff.role || staff.roleNormalized || staff.staffType,
  );
  if (!role) throw new Error('Staff profile has no role configured.');
  if (!staffDocId || !String(staffDocId).trim()) {
    throw new Error('Staff profile document ID is required.');
  }

  return {
    ...(existingClaims || {}),
    staffDocId: String(staffDocId).trim(),
    staffCollection: staffCollection === 'Staff' ? 'Staff' : 'staff',
    role,
    roleNormalized: role,
    branchIds: staffBranchIds(staff),
  };
}

function registerStaffClaimsFunctions(exportsTarget, {
  onCall,
  HttpsError,
  GCP_LOCATION,
  admin,
  loadCallableStaffData,
}) {
  exportsTarget.syncMyStaffClaims = onCall(
    { region: GCP_LOCATION, invoker: 'public', maxInstances: 5, memory: '256MiB', cpu: 'gcf_gen1' },
    async (request) => {
      if (!request.auth?.uid) {
        throw new HttpsError('unauthenticated', 'Authentication required.');
      }

      let staffMatch;
      try {
        // Resolve by account identity (email/phone/UID), never by the
        // staffDocId claim being repaired. This avoids syncing claims from a
        // stale or mislinked staff document.
        const identityAuth = {
          ...request.auth,
          token: { ...(request.auth.token || {}) },
        };
        delete identityAuth.token.staffDocId;
        staffMatch = await loadCallableStaffData(identityAuth);
      } catch (error) {
        throw new HttpsError(
          'unavailable',
          'Could not load your staff profile. Please retry.',
        );
      }
      if (!staffMatch?.id || !staffMatch.data) {
        throw new HttpsError(
          'not-found',
          'No staff profile is linked to this account.',
        );
      }
      const rawActive = staffMatch.data.isActive;
      const isActiveTruthy =
        rawActive === true ||
        (typeof rawActive === 'number' && rawActive !== 0) ||
        (typeof rawActive === 'string' && /^(true|yes|1)$/i.test(rawActive.trim()));
      if (!isActiveTruthy) {
        throw new HttpsError(
          'permission-denied',
          'This staff profile is inactive.',
        );
      }

      let userRecord;
      try {
        userRecord = await admin.auth().getUser(request.auth.uid);
      } catch (error) {
        throw new HttpsError(
          'unauthenticated',
          'Could not verify the signed-in account.',
        );
      }

      let claims;
      try {
        claims = buildStaffAuthClaims(
          userRecord.customClaims,
          staffMatch.data,
          staffMatch.id,
          staffMatch.ref?.parent?.id,
        );
        await admin.auth().setCustomUserClaims(request.auth.uid, claims);
      } catch (error) {
        throw new HttpsError(
          'failed-precondition',
          'Could not sync POS staff permissions. Please sign in again or contact an administrator.',
        );
      }

      return {
        success: true,
        staffDocId: staffMatch.id,
        staffCollection: claims.staffCollection,
        role: claims.role,
        branchIds: claims.branchIds,
      };
    },
  );
}

module.exports = {
  buildStaffAuthClaims,
  normalizeStaffRole,
  registerStaffClaimsFunctions,
  staffBranchIds,
};
