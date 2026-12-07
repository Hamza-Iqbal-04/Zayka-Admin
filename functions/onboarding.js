// functions/onboarding.js
/**
 * Zayka Platform — Central Onboarding & Tenant Management Backend
 * ================================================================
 * Secure HTTPS Callable Functions for provisioning new clients and
 * managing active client subscriptions/tiers server-to-server.
 */

'use strict';

const fs = require('fs');
const path = require('path');
const admin = require('firebase-admin');
const { cert, applicationDefault } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { getAuth } = require('firebase-admin/auth');
const { HttpsError } = require("firebase-functions/v2/https");
const { logger } = require("firebase-functions");
const axios = require('axios');

// Import firestore seeder and presets
const { FirestoreSeeder } = require('./firestore_seeder');
const { getPreset } = require('./feature_presets');

// Path to rules file relative to functions/ directory
const RULES_PATH = path.resolve(__dirname, '..', 'firestore.rules');

// ─── Fallback platform identity (used if registry_config/platform is missing) ───
// These are only ever used as a last resort. Always prefer the Firestore config.
const FALLBACK_DEV_ADMIN_UID   = process.env.ZAYKA_DEV_ADMIN_UID   || 'Tp3cxXYKamM6RK3N3xuWtOLdN5L2';
const FALLBACK_DEV_ADMIN_EMAIL = process.env.ZAYKA_DEV_ADMIN_EMAIL || 'info.ingridtech@gmail.com';
const FALLBACK_DEV_ADMIN_NAME  = process.env.ZAYKA_DEV_ADMIN_NAME  || 'IngridTech Developer';

/**
 * Reads the platform identity config from the registry database.
 * Document: registry_config/platform
 *
 * Fields expected:
 *   devAdminUid   — Firebase Auth UID of the platform developer account
 *   devAdminEmail — Email of the platform developer account
 *   devAdminName  — Display name for the dev admin staff doc
 *
 * To rotate the dev admin account:
 *   1. Update registry_config/platform in mddprod Firestore
 *   2. No code change or redeployment required.
 *
 * To migrate to a new root Firebase project:
 *   1. Export mddprod Firestore data (including registry_config/platform)
 *   2. Import into the new project
 *   3. Redeploy Cloud Functions to the new project
 *   4. Update Firebase config in the Flutter app (google-services / firebase_options)
 *   5. Rebuild with --dart-define=REGISTRY_PROJECT_ID=new-project-id
 */
async function getPlatformConfig(registryDb) {
  try {
    const snap = await registryDb.collection('registry_config').doc('platform').get();
    if (snap.exists) {
      const d = snap.data();
      return {
        devAdminUid:   (d.devAdminUid   || FALLBACK_DEV_ADMIN_UID).toString().trim(),
        devAdminEmail: (d.devAdminEmail || FALLBACK_DEV_ADMIN_EMAIL).toString().trim().toLowerCase(),
        devAdminName:  (d.devAdminName  || FALLBACK_DEV_ADMIN_NAME).toString().trim(),
      };
    }
  } catch (err) {
    logger.warn('[Onboarding] Could not read registry_config/platform — using env/fallback values.', err?.message);
  }
  // Return environment variable fallbacks (set in .env or Cloud Functions config)
  return {
    devAdminUid:   FALLBACK_DEV_ADMIN_UID,
    devAdminEmail: FALLBACK_DEV_ADMIN_EMAIL,
    devAdminName:  FALLBACK_DEV_ADMIN_NAME,
  };
}

/**
 * Custom logger helper to capture seeder messages and forward to Firebase Logger
 */
class ServerProvisioningLogger {
  constructor() {
    this.logs = [];
  }
  step(msg) {
    this.logs.push(`[STEP] ${msg}`);
    logger.info(`[Provisioning] ${msg}`);
  }
  success(msg) {
    this.logs.push(`[SUCCESS] ${msg}`);
    logger.info(`[Provisioning] ${msg}`);
  }
  warn(msg) {
    this.logs.push(`[WARN] ${msg}`);
    logger.warn(`[Provisioning] ${msg}`);
  }
  error(msg) {
    this.logs.push(`[ERROR] ${msg}`);
    logger.error(`[Provisioning] ${msg}`);
  }
  info(msg) {
    this.logs.push(`[INFO] ${msg}`);
    logger.info(`[Provisioning] ${msg}`);
  }
  verbose(msg) {
    logger.debug(`[Provisioning] ${msg}`);
  }
  dryRun(msg) {
    this.logs.push(`[DRY RUN] ${msg}`);
    logger.info(`[Provisioning] ${msg}`);
  }
}

/**
 * Asserts caller holds an authorized platform role.
 */
async function assertAuthorizedRole(auth, allowedRoles) {
  if (!auth) {
    throw new HttpsError("unauthenticated", "Authentication required");
  }
  const registryDb = admin.firestore();
  const candidates = [auth.token?.email, auth.uid].filter(Boolean);
  let staffDoc = null;

  for (const emailOrUid of candidates) {
    const snap = await registryDb.collection("staff").doc(emailOrUid).get();
    if (snap.exists) {
      staffDoc = snap.data();
      break;
    }
  }

  if (!staffDoc) {
    // Fallback search by email field
    const email = (auth.token?.email || "").toString().trim();
    if (email) {
      const snap = await registryDb.collection("staff")
        .where("email", "==", email)
        .limit(1)
        .get();
      if (!snap.empty) {
        staffDoc = snap.docs[0].data();
      }
    }
  }

  // Fix #8: Normalize the role while preserving underscores for exact matches.
  // We keep lowercase, but don't strip underscores, so 'super_admin' matches 'super_admin'.
  const rawRole = staffDoc?.role || "";
  const role = rawRole.toString().toLowerCase().trim();
  
  if (!allowedRoles.includes(role)) {
    logger.warn(`[Onboarding] Authorization denied for user ${auth.token?.email} (role: ${role})`);
    throw new HttpsError("permission-denied", "Unauthorized. Action is restricted to platform administrators.");
  }

  // Fix #18: Enforce T&C acceptance on the backend API layer
  if (staffDoc.hasAcceptedTerms !== true) {
    throw new HttpsError("permission-denied", "Unauthorized. You must accept the Terms & Conditions before performing this action.");
  }

  return staffDoc;
}

/**
 * Helper to acquire Google Cloud Access Token programmatically inside GCF
 */
async function getGcpAccessToken() {
  try {
    const { GoogleAuth } = require('google-auth-library');
    const auth = new GoogleAuth({
      scopes: ['https://www.googleapis.com/auth/cloud-platform']
    });
    const client = await auth.getClient();
    const tokenResponse = await client.getAccessToken();
    return tokenResponse.token;
  } catch (error) {
    logger.error('[Onboarding] Failed to get GCP Access Token', error);
    return null;
  }
}

/**
 * Programmatically deploys firestore.rules to a target client project using Firebase Rules REST API.
 */
async function deployFirestoreRules(projectId, accessToken) {
  if (!accessToken) {
    logger.warn(`[Onboarding] Skipping programmatically rules deployment for ${projectId}: No access token available.`);
    return false;
  }

  if (!fs.existsSync(RULES_PATH)) {
    logger.warn(`[Onboarding] Rules file not found at: ${RULES_PATH}. Skipping rules deployment.`);
    return false;
  }

  try {
    logger.info(`[Onboarding] Deploying firestore.rules to ${projectId}...`);
    const rulesContent = fs.readFileSync(RULES_PATH, 'utf8');

    // 1. Create a Ruleset
    const rulesetRes = await axios.post(
      `https://firebaserules.googleapis.com/v1/projects/${projectId}/rulesets`,
      {
        source: {
          files: [
            {
              name: 'firestore.rules',
              content: rulesContent
            }
          ]
        }
      },
      {
        headers: { Authorization: `Bearer ${accessToken}` }
      }
    );

    const rulesetName = rulesetRes.data.name;
    logger.info(`[Onboarding] Ruleset created: ${rulesetName}`);

    // 2. Release the Ruleset to cloud.firestore
    await axios.patch(
      `https://firebaserules.googleapis.com/v1/projects/${projectId}/releases/cloud.firestore`,
      {
        release: {
          name: `projects/${projectId}/releases/cloud.firestore`,
          rulesetName: rulesetName
        }
      },
      {
        headers: { Authorization: `Bearer ${accessToken}` }
      }
    );

    logger.info(`[Onboarding] Ruleset successfully released to cloud.firestore on ${projectId}.`);
    return true;
  } catch (error) {
    const details = error?.response?.data || error?.message || error;
    logger.error(`[Onboarding] Failed to deploy rules to ${projectId}`, details);
    return false;
  }
}

/**
 * Resolves the Firebase App connection for a tenant, supporting Option A (default) and Option B (explicit custom key).
 */
async function resolveTenantFirebaseApp(projectId, clientId, registryDb) {
  const appName = `tenant-conn-${projectId}-${Date.now()}`;

  // 1. Look for custom service account JSON Secret Version Name in Firestore (Option B)
  let serviceAccountKey = null;
  if (clientId) {
    try {
      const credSnap = await registryDb
        .collection('clients')
        .doc(clientId)
        .collection('credentials')
        .doc('service_account')
        .get();
      
      if (credSnap.exists) {
        const data = credSnap.data();
        if (data && data.secretVersionName) {
          // Fix #4: Fetch from Secret Manager instead of plaintext Firestore
          const { SecretManagerServiceClient } = require('@google-cloud/secret-manager');
          const client = new SecretManagerServiceClient();
          const [version] = await client.accessSecretVersion({
            name: data.secretVersionName,
          });
          const payloadString = version.payload.data.toString('utf8');
          serviceAccountKey = JSON.parse(payloadString);
        } else if (data && data.keyJson) {
          // Fallback for older plaintext credentials that haven't been migrated yet
          serviceAccountKey = JSON.parse(data.keyJson);
          logger.warn(`[Onboarding] Warning: using legacy plaintext credentials for ${clientId}. Migrate to Secret Manager.`);
        }
      }
    } catch (error) {
      logger.warn(`[Onboarding] Could not resolve custom service account certificate for client ${clientId} (${projectId}).`, error);
    }
  }

  let credential;
  if (serviceAccountKey) {
    logger.info(`[Onboarding] Resolving tenant ${projectId} connection using custom uploaded service account credentials (Option B).`);
    credential = cert(serviceAccountKey);
  } else {
    logger.info(`[Onboarding] Resolving tenant ${projectId} connection using parent credentials / Application Default Credentials (Option A).`);
    credential = applicationDefault();
  }

  const app = admin.initializeApp({
    credential,
    projectId,
  }, appName);

  return app;
}

/**
 * HTTPS Callable: Onboard a new restaurant client
 */
exports.onboardClient = async (request) => {
  const staff = await assertAuthorizedRole(request.auth, ['devadmin', 'sales', 'salesagent']);
  
  const data = request.data || {};
  const projectId     = (data.projectId     || "").toString().trim().toLowerCase();
  const name          = (data.name          || "").toString().trim();
  const adminEmail    = (data.adminEmail    || "").toString().trim();
  const adminName     = (data.adminName     || "").toString().trim();
  const branchName    = (data.branchName    || "Main Branch").toString().trim();
  const branchCity    = (data.branchCity    || "").toString().trim();
  const branchCountry = (data.branchCountry || "QA").toString().trim();
  const currency      = (data.currency      || "QAR").toString().trim();
  const tier          = (data.tier          || "elite").toString().trim();
  const industry      = (data.industry      || "food").toString().trim();
  const enableRiders  = data.enableRiders !== undefined ? !!data.enableRiders : true;
  const subscriptionDays = parseInt(data.subscriptionDays, 10) || 365;
  const adminPhone    = (data.adminPhone    || "").toString().trim();
  const recaptchaKey  = (data.recaptchaKey  || "").toString().trim();
  // Additional business fields stored in registry
  const website       = (data.website       || "").toString().trim();
  const address       = (data.address       || "").toString().trim();

  // ─── Input Validations ───
  if (!projectId || !name || !adminEmail || !adminName) {
    throw new HttpsError("invalid-argument", "Missing required onboarding fields: project ID, business name, admin email, or admin name.");
  }
  if (!/^[a-z0-9-]{6,30}$/.test(projectId)) {
    throw new HttpsError("invalid-argument", "Invalid Project ID format. Must be lowercase, 6-30 characters, alphanumeric and hyphens only.");
  }
  // Fix #3: Proper server-side email format validation
  if (!/^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$/.test(adminEmail)) {
    throw new HttpsError("invalid-argument", "Invalid admin email format.");
  }
  if (!['basic', 'intermediate', 'elite'].includes(tier)) {
    throw new HttpsError("invalid-argument", "Invalid subscription tier preset. Choose basic, intermediate, or elite.");
  }
  if (!['food', 'grocery', 'electronics', 'toy_shop', 'retail'].includes(industry)) {
    throw new HttpsError("invalid-argument", "Invalid industry type.");
  }
  if (subscriptionDays <= 0 || subscriptionDays > 3650) {
    throw new HttpsError("invalid-argument", "Subscription length must be between 1 and 3650 days.");
  }
  // Fix #6: Sales agents are capped at 365 days — longer subscriptions require devadmin
  const callerRole = staff?.role?.toString().toLowerCase().trim() || '';
  if (['sales', 'salesagent'].includes(callerRole) && subscriptionDays > 365) {
    throw new HttpsError(
      'permission-denied',
      'Sales agents can only provision subscriptions up to 365 days. ' +
      'Contact a platform administrator to authorize longer subscription periods.'
    );
  }

  const registryDb = admin.firestore();
  const serverLog  = new ServerProvisioningLogger();

  // ─── Load platform identity config from Firestore (not hardcoded) ───
  serverLog.step('Loading platform identity config...');
  const platformCfg = await getPlatformConfig(registryDb);
  serverLog.info(`Platform dev admin: ${platformCfg.devAdminEmail} (${platformCfg.devAdminUid})`);

  serverLog.step(`Validating registry duplicate status for client ${projectId}`);

  const crypto    = require('crypto');
  const emailHash = crypto.createHash('sha256').update(adminEmail.toLowerCase().trim()).digest('hex');

  // ─── Atomic Provisioning Claim (Fix #1 — prevents race conditions & enables safe retry) ───
  //
  // We write a `provisioning_status/{projectId}` document BEFORE touching the client DB.
  // This acts as a distributed lock:
  //   - status: 'pending'   — provisioning in progress, reject concurrent attempts
  //   - status: 'failed'    — previous run failed, allow retry
  //   - status: 'completed' — fully registered (project_index also exists, so duplicate check catches this)
  //
  // The claim transaction also re-checks project_index inside the transaction,
  // making the duplicate check truly atomic against concurrent callers.
  serverLog.step('Claiming provisioning slot...');
  const claimRef = registryDb.collection('provisioning_status').doc(projectId);

  try {
    await registryDb.runTransaction(async txn => {
      // Re-read project_index inside transaction — prevents concurrent provisioning race
      const pidSnap = await txn.get(registryDb.collection('project_index').doc(projectId));
      if (pidSnap.exists) {
        throw new HttpsError('already-exists', `Project ID "${projectId}" is already registered on Zayka.`);
      }

      const emailSnap = await txn.get(registryDb.collection('email_index').doc(emailHash));
      if (emailSnap.exists) {
        throw new HttpsError('already-exists', `Admin email "${adminEmail}" is already registered to a business.`);
      }

      // Check for an active pending claim (another concurrent call)
      const claimSnap = await txn.get(claimRef);
      if (claimSnap.exists) {
        const d = claimSnap.data();
        if (d.status === 'pending') {
          const startedMs = d.startedAt?.toMillis?.() || 0;
          const ageMs = Date.now() - startedMs;
          // Allow retry if the claim is older than 12 min (function timeout 300s + buffer)
          if (ageMs < 12 * 60 * 1000) {
            throw new HttpsError('already-exists',
              `Provisioning for "${projectId}" is already in progress. ` +
              'Wait a few minutes and check if it completed, or retry after 12 minutes.'
            );
          }
          serverLog.warn(`Stale pending claim found for ${projectId} (age: ${Math.round(ageMs / 60000)}min) — overwriting.`);
        }
        // status === 'failed' — allow retry, will overwrite
      }

      // Atomically claim the project slot
      txn.set(claimRef, {
        projectId,
        adminEmail,
        status:    'pending',
        startedAt: admin.firestore.FieldValue.serverTimestamp(),
        startedBy: staff.name || staff.email || 'platform-ops',
      });
    });
  } catch (e) {
    // Re-throw HttpsErrors directly (already-exists, etc.)
    if (e.code) throw e;
    throw new HttpsError('internal', `Failed to claim provisioning slot: ${e.message}`);
  }

  serverLog.success(`Provisioning slot claimed for ${projectId}`);

  let clientApp = null;
  try {
    // ─── Deploy Rules via GCP REST API (Option A / Best Effort) ───
    const accessToken = await getGcpAccessToken();
    if (accessToken) {
      await deployFirestoreRules(projectId, accessToken);
    }

    // ─── Initialize Tenant App dynamically ───
    clientApp = await resolveTenantFirebaseApp(projectId, null, registryDb);
    const clientDb   = getFirestore(clientApp);
    const clientAuth = getAuth(clientApp);

    const seeder = new FirestoreSeeder({ log: serverLog, dryRun: false });
    seeder.initWithDynamicApp({ app: clientApp, db: clientDb, auth: clientAuth });

    // Seed the default branch ID
    const branchId = seeder.generateId();

    // Create target project auth admin account.
    // Returns { uid, passwordResetLink } — the reset link is safe to share.
    // The actual password is never logged or returned.
    const { uid: adminUid, passwordResetLink } = await seeder.createAdminUser({
      email: adminEmail,
      displayName: adminName,
      phone: adminPhone,
      projectId,
    });

    // Write all seed templates and collection mocks
    const seedResult = await seeder.seedAll({
      projectId,
      clientName:     name,
      branchId,
      branchName,
      branchPhone:    adminPhone,
      branchAddress:  address,
      branchCity,
      branchCountry,
      currency,
      adminEmail,
      adminName,
      adminUid,
      tier,
      industry,
      enableRiders,
      subscriptionDays,
      // ✅ Platform identity from Firestore — not hardcoded
      devAdminUid:   platformCfg.devAdminUid,
      devAdminEmail: platformCfg.devAdminEmail,
      devAdminName:  platformCfg.devAdminName,
      provisionedBy: staff.name || staff.email || 'platform-ops',
      recaptchaKey,
    });

    // ─── Write Central Registry + mark provisioning complete (atomic) ───
    serverLog.step(`Registering client in Registry Database`);
    const clientId = `cli_${projectId.replace(/^zayka-?/, '').replace(/-prod$/, '').replace(/-/g, '_')}_${crypto.randomBytes(3).toString('hex')}`.substring(0, 40);
    
    const now    = new Date();
    const subEnd = new Date(now);
    subEnd.setDate(subEnd.getDate() + subscriptionDays);
    const subEndTs = admin.firestore.Timestamp.fromDate(subEnd);

    const clientData = {
      clientId,
      projectId,
      businessName:       name,
      website,
      address,
      adminEmail,
      adminName,
      adminUid,
      tier,
      subscriptionDays,
      subscriptionExpires: subEndTs,
      status:             'active',
      branchId,
      branchName,
      branchCity,
      branchCountry,
      branchCount:        1,
      onboardedAt:        admin.firestore.FieldValue.serverTimestamp(),
      onboardedBy:        staff.name || staff.email || 'platform-ops',
      provisionedAt:      admin.firestore.FieldValue.serverTimestamp(),
      provisionedBy:      staff.name || staff.email || 'platform-ops',
      lastUpdatedAt:      admin.firestore.FieldValue.serverTimestamp(),
      lastUpdatedBy:      staff.name || staff.email || 'platform-ops',
      notes:              '',
      tags:               [],
      internalNotes:      '',
    };

    // Single atomic transaction: client record + indices + claim completion.
    // Either all 4 writes succeed together, or none of them do.
    await registryDb.runTransaction(async txn => {
      const clientRef = registryDb.collection('clients').doc(clientId);
      const pidRef    = registryDb.collection('project_index').doc(projectId);
      const emailRef  = registryDb.collection('email_index').doc(emailHash);

      txn.set(clientRef, clientData);
      txn.set(pidRef, {
        clientId, businessName: name, adminEmail,
        projectId, tier, status: 'active',
        onboardedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      txn.set(emailRef, {
        clientId, businessName: name, projectId,
        tier, status: 'active',
        onboardedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      // Mark provisioning as completed atomically with the registry writes
      txn.set(claimRef, {
        projectId, clientId, adminEmail, status: 'completed',
        completedAt: admin.firestore.FieldValue.serverTimestamp(),
        completedBy: staff.name || staff.email || 'platform-ops',
      });
    });

    serverLog.success(`Successfully registered client ${clientId} in operations database.`);

    // ✅ Filter logs before returning — never expose passwords in the response
    const safeLogs = serverLog.logs.filter(
      (line) => !line.toLowerCase().includes('password') && !line.toLowerCase().includes('temp')
    );

    return {
      success:             true,
      clientId,
      projectId,
      adminUid,
      branchId,
      subscriptionEndDate: subEnd.toISOString().split('T')[0],
      // ✅ Safe to include — this is a Firebase-generated reset link, not a password
      // Share this with the client admin so they can set their own password.
      // Link expires after 1 hour.
      passwordResetLink:   passwordResetLink || null,
      logs:                safeLogs,
    };
  } catch (error) {
    serverLog.error(`Onboarding failed: ${error?.message || error}`);
    logger.error(`[Onboarding] Onboarding process failed for client ${projectId}`, error);

    // Mark provisioning as failed so the slot can be retried
    try {
      await claimRef.update({
        status:   'failed',
        failedAt: admin.firestore.FieldValue.serverTimestamp(),
        error:    (error?.message || String(error)).substring(0, 500),
      });
    } catch (_) { /* best effort — don't shadow the real error */ }

    const safeLogs = serverLog.logs.filter(
      (line) => !line.toLowerCase().includes('password') && !line.toLowerCase().includes('temp')
    );
    // Re-throw HttpsErrors (already-exists, etc.) without wrapping
    if (error.code) throw error;
    throw new HttpsError('internal', `Onboarding failed: ${error?.message || error}`, {
      logs: safeLogs
    });
  } finally {
    if (clientApp) {
      try { await clientApp.delete(); } catch (_) {}
    }
  }
};

/**
 * HTTPS Callable: Update subscription and features for an active client
 */
exports.updateClientSubscription = async (request) => {
  const staff = await assertAuthorizedRole(request.auth, ['devadmin', 'dev_admin', 'super_admin']);

  const data = request.data || {};
  const projectId = (data.projectId || "").toString().trim().toLowerCase();
  const clientId = (data.clientId || "").toString().trim();
  const tier = (data.tier || "").toString().trim();
  const subscriptionExpiresMs = parseInt(data.subscriptionExpiresMs, 10);
  const status = (data.status || "active").toString().trim();
  const industry = (data.industry || "").toString().trim();
  const customFeatureMap = data.customFeatureMap; // Optional custom module overrides

  if (!projectId || !clientId || !tier || isNaN(subscriptionExpiresMs)) {
    throw new HttpsError("invalid-argument", "Missing required parameters: projectId, clientId, tier, or expiry timestamp.");
  }
  if (!['active', 'trial', 'suspended', 'cancelled'].includes(status)) {
    throw new HttpsError("invalid-argument", "Invalid client status value.");
  }

  const registryDb = admin.firestore();
  
  // 1. Fetch default preset feature flags for tier
  let featureMap = getPreset(tier);
  if (customFeatureMap && typeof customFeatureMap === 'object') {
    // Deep merge custom module overrides
    for (const [moduleKey, overrides] of Object.entries(customFeatureMap)) {
      if (!featureMap[moduleKey]) {
        featureMap[moduleKey] = {};
      }
      if (typeof overrides === 'object' && overrides !== null) {
        Object.assign(featureMap[moduleKey], overrides);
      }
    }
  }

  const subExpiresTs = admin.firestore.Timestamp.fromMillis(subscriptionExpiresMs);
  let clientApp = null;

  try {
    logger.info(`[Onboarding] Syncing subscription/tier changes to target client project: ${projectId}`);

    // Initialize target project connection dynamically
    clientApp = await resolveTenantFirebaseApp(projectId, clientId, registryDb);
    const clientDb = getFirestore(clientApp);

    // ─── Write updated features directly into the client database ───
    await clientDb.collection('config').doc('app_features').set({
      ...featureMap,
      activeTier:          tier,
      lastAppliedPreset:   tier,
      subscriptionEndDate: subExpiresTs,
      revision:            admin.firestore.FieldValue.increment(1),
      updatedAt:           admin.firestore.FieldValue.serverTimestamp(),
      updatedBy:           staff.name || staff.email || 'platform-ops',
    }, { merge: true });

    if (industry) {
      await clientDb.collection('config').doc('app_config').set({
        industryType: industry,
        industry: industry,
        industrySetAt: admin.firestore.FieldValue.serverTimestamp(),
        industrySetBy: staff.name || staff.email || 'platform-ops',
      }, { merge: true });
    }

    // ─── Update Registry atomically (clients + both index docs in one transaction) ───
    // Fix #6: previously these were 3 separate writes — now atomic.
    const crypto = require('crypto');
    const registryUpdate = {
      tier,
      subscriptionExpires: subExpiresTs,
      status,
      lastUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
      lastUpdatedBy: staff.name || staff.email || 'platform-ops',
    };
    if (industry) {
      registryUpdate.industry = industry;
    }
    if (customFeatureMap && typeof customFeatureMap === 'object') {
      registryUpdate.customFeatureOverrides = customFeatureMap;
    }

    await registryDb.runTransaction(async txn => {
      const clientRef = registryDb.collection('clients').doc(clientId);
      // Read inside transaction to get adminEmail and verify doc exists
      const clientSnap = await txn.get(clientRef);
      if (!clientSnap.exists) {
        throw new HttpsError('not-found', `Client record not found for clientId: ${clientId}`);
      }
      const email = clientSnap.data()?.adminEmail || '';
      const emailHash = email
        ? crypto.createHash('sha256').update(email.toLowerCase().trim()).digest('hex')
        : null;

      txn.update(clientRef, registryUpdate);
      txn.update(registryDb.collection('project_index').doc(projectId), { tier, status });
      if (emailHash) {
        txn.update(registryDb.collection('email_index').doc(emailHash), { tier, status });
      }
    });

    logger.info(`[Onboarding] Successfully synced subscription & tier to Registry & ${projectId}`);
    return { success: true };
  } catch (error) {
    logger.error(`[Onboarding] Failed to update client subscription for ${projectId}`, error);
    let errMsg = error?.message || error;
    if (errMsg.toString().includes('PERMISSION_DENIED') || 
        errMsg.toString().includes('permission-denied') || 
        errMsg.toString().includes('credential') || 
        errMsg.toString().includes('auth')) {
      errMsg = "Target project connection failed (Permission Denied). If this is an isolated or self-hosted project, click 'Service Account (Option B)' to upload the JSON service account certificate first.";
    }
    throw new HttpsError('internal', `Subscription sync failed: ${errMsg}`);
  } finally {
    if (clientApp) {
      try { await clientApp.delete(); } catch (_) {}
    }
  }
};

