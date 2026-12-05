// scripts/register_existing_clients.js
/**
 * Zayka Platform — Registry Migration Utility
 * ============================================
 * Scans existing clients.json, extracts branch & admin settings from
 * the child databases, and registers them into the Registry.
 */

'use strict';

const { initializeApp, cert, applicationDefault } = require('firebase-admin/app');
const { getFirestore, FieldValue, Timestamp } = require('firebase-admin/firestore');
const fs = require('fs');
const path = require('path');

// Initialize admin targeting the default Registry database project
const registryKeyPath = "/Users/jatinsingh/Downloads/mddprod-2954f-firebase-adminsdk-fbsvc-039ce94c81.json";
let registryAppOptions = { projectId: 'mddprod-2954f' };
if (require('fs').existsSync(registryKeyPath)) {
  registryAppOptions.credential = cert(require(registryKeyPath));
}
initializeApp(registryAppOptions);
const registryDb = getFirestore();

const clientsFilePath = path.join(__dirname, 'clients.json');
if (!fs.existsSync(clientsFilePath)) {
  console.error(`Clients config file not found at ${clientsFilePath}`);
  process.exit(1);
}

const clients = JSON.parse(fs.readFileSync(clientsFilePath, 'utf8'));

async function registerAll() {
  for (const client of clients) {
    const { projectId, name } = client;
    console.log(`Processing client: ${name} (${projectId})`);

    // Check if already registered in project index
    const indexSnap = await registryDb.collection('project_index').doc(projectId).get();
    if (indexSnap.exists) {
      console.log(`  Project "${projectId}" is already registered. Skipping.`);
      continue;
    }

    // Connect to child Firestore to extract admin/branch info
    let childApp = null;
    try {
      let credential = applicationDefault();
      const chowmingKeyPath = "/Users/jatinsingh/Downloads/chowming-6f158-firebase-adminsdk-fbsvc-4edb9b7807.json";
      const mddKeyPath = "/Users/jatinsingh/Downloads/mddprod-2954f-firebase-adminsdk-fbsvc-039ce94c81.json";
      if (projectId === "chowming-6f158" && require('fs').existsSync(chowmingKeyPath)) {
        credential = cert(require(chowmingKeyPath));
      } else if (projectId === "mddprod-2954f" && require('fs').existsSync(mddKeyPath)) {
        credential = cert(require(mddKeyPath));
      }
      childApp = initializeApp({
        credential,
        projectId: projectId
      }, `child-migrator-${projectId}`);
    } catch (e) {
      console.error(`  Could not connect to ${projectId}: ${e.message}`);
      continue;
    }

    const childDb = getFirestore(childApp);

    let adminEmail = 'admin@zayka.com';
    let adminName = 'Admin User';
    let adminUid = 'imported-admin-uid';

    // 1. Resolve first admin staff member
    try {
      const staffSnap = await childDb.collection('staff').get();
      const adminStaff = staffSnap.docs.find(doc => {
        const role = (doc.data().role || '').toLowerCase();
        return role.includes('admin') || role.includes('owner') || role.includes('dev');
      });
      if (adminStaff) {
        adminEmail = adminStaff.data().email || adminEmail;
        adminName = adminStaff.data().name || adminName;
        adminUid = adminStaff.id;
        console.log(`  Resolved administrator: ${adminName} (${adminEmail})`);
      } else if (!staffSnap.empty) {
        const first = staffSnap.docs[0].data();
        adminEmail = first.email || adminEmail;
        adminName = first.name || adminName;
        adminUid = staffSnap.docs[0].id;
        console.log(`  No admin found. Using first staff member: ${adminName}`);
      }
    } catch (e) {
      console.warn(`  Could not query staff collection on ${projectId}: ${e.message}`);
    }

    // 2. Resolve branch configuration
    let branchId = 'main_branch';
    let branchName = 'Main Branch';
    try {
      const branchSnap = await childDb.collection('branches').limit(1).get();
      if (!branchSnap.empty) {
        branchId = branchSnap.docs[0].id;
        branchName = branchSnap.docs[0].data().name || branchName;
        console.log(`  Resolved branch: ${branchName} (${branchId})`);
      }
    } catch (e) {
      console.warn(`  Could not query branches collection on ${projectId}: ${e.message}`);
    }

    // 3. Setup client registration document
    const crypto = require('crypto');
    const clientId = `cli_${projectId.replace(/^zayka-?/, '').replace(/-prod$/, '').replace(/-/g, '_')}_${crypto.randomBytes(3).toString('hex')}`.substring(0, 40);
    const emailHash = crypto.createHash('sha256').update(adminEmail.toLowerCase().trim()).digest('hex');

    const subEnd = new Date();
    subEnd.setFullYear(subEnd.getFullYear() + 1); // 1-year subscription by default
    const subEndTs = Timestamp.fromDate(subEnd);

    const clientData = {
      clientId,
      projectId,
      businessName: name,
      adminEmail,
      adminName,
      adminUid,
      tier: 'elite',
      subscriptionDays: 365,
      subscriptionExpires: subEndTs,
      status: 'active',
      branchId,
      branchName,
      branchCity: 'Doha',
      branchCountry: 'QA',
      branchCount: 1,
      onboardedAt: FieldValue.serverTimestamp(),
      onboardedBy: 'system-migration',
      provisionedAt: FieldValue.serverTimestamp(),
      provisionedBy: 'system-migration',
      lastUpdatedAt: FieldValue.serverTimestamp(),
      lastUpdatedBy: 'system-migration',
      notes: 'Imported existing production target client.',
      tags: ['imported'],
      internalNotes: ''
    };

    // 4. Write registry transaction
    try {
      await registryDb.runTransaction(async txn => {
        const clientRef = registryDb.collection('clients').doc(clientId);
        const pidRef = registryDb.collection('project_index').doc(projectId);
        const emailRef = registryDb.collection('email_index').doc(emailHash);

        txn.set(clientRef, clientData);
        txn.set(pidRef, {
          clientId, businessName: name, adminEmail,
          projectId, tier: 'elite', status: 'active',
          onboardedAt: FieldValue.serverTimestamp(),
        });
        txn.set(emailRef, {
          clientId, businessName: name, projectId,
          tier: 'elite', status: 'active',
          onboardedAt: FieldValue.serverTimestamp(),
        });
      });
      console.log(`  Successfully registered ${name} into Registry database!`);
    } catch (e) {
      console.error(`  Failed to write Registry records for ${projectId}: ${e.message}`);
    }

    if (childApp) {
      try {
        await childApp.delete();
      } catch (_) {}
    }
  }
}

registerAll()
  .then(() => {
    console.log('Migration finished successfully!');
    process.exit(0);
  })
  .catch(err => {
    console.error('Migration failed:', err);
    process.exit(1);
  });
