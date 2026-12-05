'use strict';

/**
 * Registry Client
 * ===============
 * Manages the central client registry — a separate Firestore database
 * in YOUR operations project that tracks all provisioned clients.
 *
 * Registry structure:
 *   clients/{clientId}
 *     ├── projectId, businessName, adminEmail, adminUid
 *     ├── tier, subscriptionDays, subscriptionExpires
 *     ├── status: 'active' | 'trial' | 'suspended' | 'cancelled'
 *     ├── branchId, branchName, branchCity, branchCountry
 *     ├── onboardedAt, onboardedBy, provisionedAt
 *     └── notes
 *
 *   project_index/{projectId}  ← fast lookup by project ID
 *   email_index/{emailHash}    ← fast lookup by admin email (hashed)
 */

const crypto = require('crypto');
const admin  = require('firebase-admin');

class RegistryClient {
  constructor({ log, dryRun = false }) {
    this._log     = log;
    this._dryRun  = dryRun;
    this._db      = null;
    this._app     = null;
  }

  async init() {
    const saKeyPath   = process.env.ZAYKA_REGISTRY_SA_KEY_PATH;
    const registryPid = process.env.ZAYKA_REGISTRY_PROJECT_ID;

    if (!saKeyPath || !registryPid) {
      throw new Error(
        'Registry not configured. Set:\n' +
        '  ZAYKA_REGISTRY_SA_KEY_PATH — path to registry project service account JSON\n' +
        '  ZAYKA_REGISTRY_PROJECT_ID  — registry Firebase project ID'
      );
    }

    this._log.step(`Initialising registry client for project: ${registryPid}`);

    if (this._dryRun) {
      this._log.dryRun('Would connect to registry project: ' + registryPid);
      return;
    }

    const serviceAccount = JSON.parse(require('fs').readFileSync(saKeyPath, 'utf8'));

    // Use a uniquely-named app so it doesn't conflict with the seeder app
    const appName = `registry-${Date.now()}`;
    this._app = admin.initializeApp(
      {
        credential: admin.credential.cert(serviceAccount),
        projectId:  registryPid,
      },
      appName
    );
    this._db = admin.firestore(this._app);
    this._db.settings({ preferRest: true, ignoreUndefinedProperties: true });

    this._log.success('Registry client ready');
  }

  /**
   * Assert that neither the projectId nor the adminEmail already exists
   * in the registry. Throws if a duplicate is found.
   */
  async assertNotExists(projectId, adminEmail) {
    this._log.step(`Checking registry for duplicate: ${projectId} / ${adminEmail}`);

    if (this._dryRun) {
      this._log.dryRun('Would check registry for duplicates');
      return;
    }

    // Check by project ID (direct index lookup — O(1))
    const pidDoc = await this._db.collection('project_index').doc(projectId).get();
    if (pidDoc.exists) {
      const data = pidDoc.data();
      throw new Error(
        `A client with project ID "${projectId}" is already registered in the registry.\n` +
        `  Client ID:  ${data.clientId || 'unknown'}\n` +
        `  Business:   ${data.businessName || 'unknown'}\n` +
        `  Onboarded:  ${data.onboardedAt?.toDate?.().toISOString() || 'unknown'}\n\n` +
        'Use a different project ID, or check if this is a re-provisioning attempt.'
      );
    }

    // Check by email hash
    const emailHash = this._hashEmail(adminEmail);
    const emailDoc  = await this._db.collection('email_index').doc(emailHash).get();
    if (emailDoc.exists) {
      const data = emailDoc.data();
      throw new Error(
        `Admin email "${adminEmail}" is already registered in the registry.\n` +
        `  Project ID: ${data.projectId || 'unknown'}\n` +
        `  Business:   ${data.businessName || 'unknown'}\n\n` +
        'Each client must have a unique admin email. ' +
        'Use a different email or check if this client was already onboarded.'
      );
    }

    this._log.success('No duplicates found — safe to proceed');
  }

  /**
   * Register a newly provisioned client. Returns the clientId.
   */
  async register({
    projectId,
    businessName,
    adminEmail,
    adminName,
    adminUid,
    tier,
    subscriptionDays,
    branchId,
    branchName,
    branchCity,
    branchCountry,
    provisionedBy,
  }) {
    const clientId = this._generateClientId(projectId);

    const now    = new Date();
    const subEnd = new Date(now);
    subEnd.setDate(subEnd.getDate() + subscriptionDays);

    const TS     = admin.firestore.FieldValue.serverTimestamp;
    const subEndTs = admin.firestore.Timestamp.fromDate(subEnd);

    const clientData = {
      clientId,
      projectId,
      businessName,

      // Admin
      adminEmail,
      adminName,
      adminUid,

      // Tier & subscription
      tier,
      subscriptionDays,
      subscriptionExpires: subEndTs,
      status:             'active',

      // Branch
      branchId,
      branchName,
      branchCity:    branchCity    || '',
      branchCountry: branchCountry || 'QA',
      branchCount:   1,

      // Audit
      onboardedAt:   TS(),
      onboardedBy:   provisionedBy,
      provisionedAt: TS(),
      provisionedBy,
      lastUpdatedAt: TS(),
      lastUpdatedBy: provisionedBy,

      // Mutable fields for ops team
      notes:         '',
      tags:          [],
      internalNotes: '',
    };

    if (this._dryRun) {
      this._log.dryRun(`Would register client:\n${JSON.stringify({
        clientId, projectId, businessName, tier, subscriptionDays,
      }, null, 2)}`);
      return clientId;
    }

    this._log.step(`Writing registry entry: clients/${clientId}`);

    // Use a transaction to write client + indexes atomically
    await this._db.runTransaction(async txn => {
      const clientRef  = this._db.collection('clients').doc(clientId);
      const pidRef     = this._db.collection('project_index').doc(projectId);
      const emailRef   = this._db.collection('email_index').doc(this._hashEmail(adminEmail));

      // Double-check inside transaction (prevent TOCTOU race)
      const [pidSnap, emailSnap] = await Promise.all([
        txn.get(pidRef),
        txn.get(emailRef),
      ]);

      if (pidSnap.exists) {
        throw new Error(`Race condition detected: project "${projectId}" was registered concurrently`);
      }
      if (emailSnap.exists) {
        throw new Error(`Race condition detected: email "${adminEmail}" was registered concurrently`);
      }

      txn.set(clientRef, clientData);
      txn.set(pidRef, {
        clientId, businessName, adminEmail,
        projectId, tier, status: 'active',
        onboardedAt: TS(),
      });
      txn.set(emailRef, {
        clientId, businessName, projectId,
        tier, status: 'active',
        onboardedAt: TS(),
      });
    });

    this._log.success(`Client registered: ${clientId}`);
    return clientId;
  }

  // ─── Helpers ───────────────────────────────────────────────────────────────

  _generateClientId(projectId) {
    // e.g. "cli_alrayyan_a3f9b2"
    const slug   = projectId.replace(/^zayka-?/, '').replace(/-prod$/, '').replace(/-/g, '_');
    const suffix = crypto.randomBytes(3).toString('hex');
    return `cli_${slug}_${suffix}`.substring(0, 40);
  }

  _hashEmail(email) {
    return crypto.createHash('sha256').update(email.toLowerCase().trim()).digest('hex');
  }

  async destroy() {
    if (this._app) {
      try { await this._app.delete(); } catch (_) {}
      this._app = null;
    }
  }
}

module.exports = { RegistryClient };
