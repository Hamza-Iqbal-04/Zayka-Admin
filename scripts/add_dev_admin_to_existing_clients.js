// scripts/add_dev_admin_to_existing_clients.js
/**
 * Zayka Platform — Seed Developer Admin to Existing Databases
 * ============================================================
 * Seeds info.ingridtech@gmail.com as a dev_admin staff user on your
 * existing child database targets (MDD and Chowming).
 */

'use strict';

const { initializeApp, cert } = require('firebase-admin/app');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');
const fs = require('fs');

const projects = [
  {
    projectId: 'mddprod-2954f',
    keyPath: "/Users/jatinsingh/Downloads/mddprod-2954f-firebase-adminsdk-fbsvc-039ce94c81.json"
  },
  {
    projectId: 'chowming-6f158',
    keyPath: "/Users/jatinsingh/Downloads/chowming-6f158-firebase-adminsdk-fbsvc-4edb9b7807.json"
  }
];

async function addDevAdmin() {
  for (const p of projects) {
    console.log(`Processing project: ${p.projectId}`);
    
    if (!fs.existsSync(p.keyPath)) {
      console.error(`  Key file not found at ${p.keyPath}. Skipping.`);
      continue;
    }

    const app = initializeApp({
      credential: cert(require(p.keyPath)),
      projectId: p.projectId
    }, `dev-admin-${p.projectId}`);

    const db = getFirestore(app);

    let branchId = 'main_branch';
    try {
      const branchSnap = await db.collection('branches').limit(1).get();
      if (!branchSnap.empty) {
        branchId = branchSnap.docs[0].id;
      }
    } catch (e) {
      console.warn(`  Failed to query branch ID: ${e.message}`);
    }

    const devEmail = 'info.ingridtech@gmail.com';
    const staffRef = db.collection('staff').doc(devEmail);

    const devStaffDoc = {
      name:              'IngridTech Developer',
      email:             devEmail,
      phone:             '',
      role:              'dev_admin',
      staffType:         'admin',
      status:            'active',
      branchIds:         [branchId],
      isGlobal:          true,
      salary:            0,
      salaryType:        'monthly',
      joiningDate:       FieldValue.serverTimestamp(),
      employmentType:    'full_time',
      createdAt:         FieldValue.serverTimestamp(),
      updatedAt:         FieldValue.serverTimestamp(),
      createdBy:         'system-migration',
      onboardedBy:       'system-migration',
    };

    await staffRef.set(devStaffDoc, { merge: true });
    console.log(`  Successfully added dev_admin (info.ingridtech@gmail.com) in ${p.projectId}!`);

    await app.delete();
  }
}

addDevAdmin()
  .then(() => {
    console.log('Finished adding dev admin successfully!');
    process.exit(0);
  })
  .catch(err => {
    console.error('Failed:', err);
    process.exit(1);
  });
