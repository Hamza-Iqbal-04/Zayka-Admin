#!/usr/bin/env node
/**
 * setup_platform_config.js
 * ========================
 * One-time setup script to create (or update) the platform identity config
 * document in the mddprod registry Firestore database.
 *
 * This document drives:
 *   - Which Firebase Auth account is seeded as `dev_admin` in every new client DB
 *   - Which project is treated as the "registry" / root project
 *
 * Run this script ONCE after initial setup, and again whenever you want to:
 *   - Rotate the dev admin account (new Gmail / new Firebase UID)
 *   - Update the display name for the dev admin
 *
 * Usage:
 *   node functions/scripts/setup_platform_config.js
 *
 * Prerequisites:
 *   - GOOGLE_APPLICATION_CREDENTIALS must point to the mddprod service account JSON
 *   - OR run `gcloud auth application-default login` first
 *
 * To find the Firebase Auth UID for a Google account:
 *   1. Open Firebase Console → mddprod project → Authentication
 *   2. Find the email and copy the UID column value
 */

'use strict';

const admin = require('firebase-admin');

// ─── CONFIGURE THIS SECTION ────────────────────────────────────────────────────
// Update these values when rotating the dev admin account.
// Nothing else needs to change.

const PLATFORM_CONFIG = {
  // The Firebase Auth UID of the developer account in mddprod.
  // Find this in: Firebase Console > Authentication > Users > [email] > UID column
  devAdminUid:   'Tp3cxXYKamM6RK3N3xuWtOLdN5L2',

  // The email address of the developer account.
  // This is also used as the Firestore document ID for the staff doc
  // that gets written into each new client's database during onboarding.
  devAdminEmail: 'info.ingridtech@gmail.com',

  // Display name written into the client's staff collection.
  devAdminName:  'IngridTech Developer',

  // The Firebase Project ID of this registry / mother project.
  // Used for documentation purposes only — the actual project ID is
  // determined by which Firebase project the Cloud Function runs in.
  registryProjectId: 'mddprod-2954f',

  // Human-readable label for this platform instance.
  platformName: 'Zayka / Qore Admin Platform',
};
// ──────────────────────────────────────────────────────────────────────────────

async function main() {
  // Initialise Admin SDK using Application Default Credentials (mddprod)
  if (!admin.apps.length) {
    admin.initializeApp();
  }

  const db = admin.firestore();
  const docRef = db.collection('registry_config').doc('platform');

  console.log('\n📋 Platform Config Setup');
  console.log('========================');
  console.log('Registry project : ', PLATFORM_CONFIG.registryProjectId);
  console.log('Dev admin email  : ', PLATFORM_CONFIG.devAdminEmail);
  console.log('Dev admin UID    : ', PLATFORM_CONFIG.devAdminUid);
  console.log('Dev admin name   : ', PLATFORM_CONFIG.devAdminName);
  console.log('');

  // Check if it already exists
  const existing = await docRef.get();
  if (existing.exists) {
    console.log('⚠️  registry_config/platform already exists. Current values:');
    console.dir(existing.data(), { depth: null });
    console.log('\nUpdating with new values...');
  } else {
    console.log('📝 Creating registry_config/platform for the first time...');
  }

  await docRef.set({
    ...PLATFORM_CONFIG,
    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    updatedBy: 'setup_platform_config.js',
    // Immutable: set only on first creation
    ...(existing.exists ? {} : {
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
      createdBy: 'setup_platform_config.js',
    }),
  }, { merge: true });

  console.log('\n✅ Done! registry_config/platform written to Firestore.');
  console.log('');
  console.log('Next steps:');
  console.log('  - The onboardClient Cloud Function will now read dev admin identity from here.');
  console.log('  - To rotate the dev admin: edit PLATFORM_CONFIG above and re-run this script.');
  console.log('  - No code change or function redeployment is needed for identity rotation.');
  console.log('');

  process.exit(0);
}

main().catch((err) => {
  console.error('\n❌ Failed to write platform config:', err.message || err);
  process.exit(1);
});
