'use strict';

/**
 * Firebase CLI Wrapper
 * ====================
 * Wraps firebase-tools CLI calls for project creation, service enabling,
 * rules deployment, and index deployment.
 *
 * Uses the firebase-tools Node.js API where possible; falls back to spawning
 * the CLI binary for operations not exposed via the API.
 */

const path        = require('path');
const fs          = require('fs');
const { execSync, spawnSync } = require('child_process');

// Project root (two levels up from scripts/onboarding/lib/)
const PROJECT_ROOT = path.resolve(__dirname, '..', '..', '..');

class FirebaseCli {
  constructor({ log, dryRun = false }) {
    this._log    = log;
    this._dryRun = dryRun;
  }

  // ─── Pre-flight: verify firebase CLI and authentication ──────────────────
  async preflight() {
    this._log.step('Verifying Firebase CLI is installed');
    const res = spawnSync('npx', ['firebase-tools', '--version'], {
      encoding: 'utf8', timeout: 30_000,
    });

    if (res.status !== 0 || res.error) {
      // Try global firebase
      const res2 = spawnSync('firebase', ['--version'], {
        encoding: 'utf8', timeout: 15_000,
      });
      if (res2.status !== 0 || res2.error) {
        throw new Error(
          'Firebase CLI not found. Install it with: npm install -g firebase-tools\n' +
          'Then authenticate: firebase login'
        );
      }
      this._firebaseCmd = 'firebase';
    } else {
      this._firebaseCmd = 'npx firebase-tools';
    }

    const version = (res.stdout || '').trim();
    this._log.success(`Firebase CLI found: ${version || '(global)'}`);

    // Verify authenticated
    this._log.step('Verifying Firebase authentication');
    const authRes = this._exec('projects:list --json', { capture: true, ignoreError: true });
    if (authRes.status !== 0) {
      throw new Error(
        'Firebase CLI is not authenticated. Run: firebase login\n' +
        'Then try again.'
      );
    }
    this._log.success('Firebase CLI authenticated');
  }

  // ─── Create or verify project ─────────────────────────────────────────────
  async ensureProject({ projectId, displayName }) {
    this._log.step(`Checking if project "${projectId}" exists`);

    // Check if already exists
    const existing = this._getExistingProject(projectId);
    if (existing) {
      this._log.warn(`Project "${projectId}" already exists — skipping creation`);
      return existing;
    }

    this._log.step(`Creating Firebase project: ${projectId}`);
    if (this._dryRun) {
      this._log.dryRun(`Would create project: ${projectId} — "${displayName}"`);
      return { projectId, displayName, state: 'ACTIVE' };
    }

    const safeName = displayName.replace(/"/g, "'").substring(0, 30);
    const result = this._exec(
      `projects:create "${projectId}" --display-name "${safeName}" --json`,
      { capture: true }
    );

    if (result.status !== 0) {
      throw new Error(
        `Failed to create Firebase project "${projectId}".\n` +
        `Error: ${result.stderr || result.stdout || 'unknown'}\n\n` +
        'Common causes:\n' +
        '  • Project ID already taken globally (Firebase IDs are globally unique)\n' +
        '  • You have reached the project quota for your Google account\n' +
        '  • The project ID contains invalid characters\n' +
        'Try a different project ID, e.g.: zayka-clientname-prod'
      );
    }

    let info = { projectId, displayName };
    try { info = JSON.parse(result.stdout); } catch (_) {}
    this._log.success(`Project created: ${projectId}`);
    return info;
  }

  // ─── Enable required Firebase services ────────────────────────────────────
  async enableServices(projectId) {
    this._log.step('Enabling Firestore and Firebase Auth');
    if (this._dryRun) {
      this._log.dryRun('Would enable: Cloud Firestore API, Firebase Authentication');
      return;
    }

    // Use gcloud CLI if available to enable APIs (best effort)
    const apis = [
      'firestore.googleapis.com',
      'identitytoolkit.googleapis.com',
      'cloudresourcemanager.googleapis.com',
    ];

    const gcloudAvailable = this._cmdAvailable('gcloud');
    if (gcloudAvailable) {
      for (const api of apis) {
        this._log.verbose(`Enabling API: ${api}`);
        spawnSync('gcloud', [
          'services', 'enable', api,
          `--project=${projectId}`,
          '--quiet',
        ], { encoding: 'utf8', timeout: 60_000 });
      }
      this._log.success('GCP APIs enabled via gcloud');
    } else {
      this._log.warn(
        'gcloud CLI not found — APIs will be enabled automatically when you first ' +
        'use the Firebase console. Skipping API enable step.'
      );
    }

    // Create Firestore database (native mode, us-central1 or specified region)
    const region = process.env.ZAYKA_FIRESTORE_REGION || 'nam5'; // nam5 = us-central multi-region
    this._log.step(`Creating Firestore database in region: ${region}`);

    const dbRes = this._exec(
      `firestore:databases:create --project="${projectId}" ` +
      `--location="${region}" --type=firestore-native --json`,
      { capture: true, ignoreError: true }
    );

    if (dbRes.status !== 0 && !dbRes.stdout?.includes('already exists')) {
      // May fail if Firestore was auto-created; warn but continue
      this._log.warn(
        `Firestore database creation returned non-zero — it may already exist. ` +
        `Output: ${(dbRes.stderr || dbRes.stdout || '').substring(0, 200)}`
      );
    } else {
      this._log.success('Firestore database ready');
    }
  }

  // ─── Deploy security rules and indexes ────────────────────────────────────
  async deployRulesAndIndexes(projectId) {
    const rulesFile  = path.join(PROJECT_ROOT, 'firestore.rules');
    const indexFile  = path.join(PROJECT_ROOT, 'firestore.indexes.json');
    const storageRules = path.join(PROJECT_ROOT, 'storage.rules');

    this._assertFileExists(rulesFile,  'firestore.rules');
    this._assertFileExists(indexFile,  'firestore.indexes.json');

    if (this._dryRun) {
      this._log.dryRun(`Would deploy: ${rulesFile}`);
      this._log.dryRun(`Would deploy: ${indexFile}`);
      return;
    }

    // ── Firestore rules ──
    this._log.step('Deploying Firestore security rules');
    const rulesRes = this._execInRoot(
      `--project="${projectId}" deploy --only firestore:rules`,
      { capture: true }
    );
    if (rulesRes.status !== 0) {
      throw new Error(
        `Failed to deploy Firestore rules to "${projectId}".\n` +
        `${rulesRes.stderr || rulesRes.stdout || ''}`
      );
    }
    this._log.success('Firestore security rules deployed');

    // ── Firestore indexes ──
    this._log.step('Deploying Firestore indexes (may take several minutes)');
    const indexRes = this._execInRoot(
      `--project="${projectId}" deploy --only firestore:indexes`,
      { capture: true }
    );
    if (indexRes.status !== 0) {
      // Index deployment is often slow; warn rather than fatal
      this._log.warn(
        `Index deployment returned non-zero. Indexes may still be building in the background.\n` +
        `Check the Firebase console → Firestore → Indexes for project "${projectId}".\n` +
        `Output: ${(indexRes.stderr || indexRes.stdout || '').substring(0, 300)}`
      );
    } else {
      this._log.success('Firestore indexes deployed (building in background)');
    }

    // ── Storage rules (optional) ──
    if (fs.existsSync(storageRules)) {
      this._log.step('Deploying Storage security rules');
      const storageRes = this._execInRoot(
        `--project="${projectId}" deploy --only storage`,
        { capture: true, ignoreError: true }
      );
      if (storageRes.status !== 0) {
        this._log.warn('Storage rules deployment failed — Cloud Storage may not be enabled yet. Enable it manually in the Firebase console.');
      } else {
        this._log.success('Storage security rules deployed');
      }
    }
  }

  // ─── Internal helpers ─────────────────────────────────────────────────────

  _getExistingProject(projectId) {
    try {
      const res = this._exec(`projects:list --json`, { capture: true, ignoreError: true });
      if (res.status !== 0) return null;
      const projects = JSON.parse(res.stdout || '[]');
      if (!Array.isArray(projects)) return null;
      return projects.find(p =>
        p.projectId === projectId || p.name === projectId
      ) || null;
    } catch (_) { return null; }
  }

  _exec(args, { capture = false, ignoreError = false } = {}) {
    const cmd = `${this._firebaseCmd || 'firebase'} ${args}`;
    this._log.verbose(`exec: ${cmd}`);
    try {
      const result = spawnSync(
        this._firebaseCmd?.split(' ')[0] || 'firebase',
        [
          ...(this._firebaseCmd?.split(' ').slice(1) || []),
          ...args.split(' '),
        ],
        {
          encoding: 'utf8',
          timeout:  300_000, // 5 min for slow index builds
          stdio: capture ? 'pipe' : 'inherit',
          cwd: PROJECT_ROOT,
        }
      );
      return result;
    } catch (err) {
      if (!ignoreError) throw err;
      return { status: 1, stdout: '', stderr: err.message };
    }
  }

  _execInRoot(args, opts) {
    return this._exec(args, opts);
  }

  _assertFileExists(filePath, label) {
    if (!require('fs').existsSync(filePath)) {
      throw new Error(
        `Required file not found: ${filePath}\n` +
        `Make sure you are running this script from the project root, or that "${label}" exists.`
      );
    }
  }

  _cmdAvailable(cmd) {
    try {
      const r = spawnSync(cmd, ['--version'], { encoding: 'utf8', timeout: 5000 });
      return r.status === 0;
    } catch (_) { return false; }
  }
}

module.exports = { FirebaseCli };
