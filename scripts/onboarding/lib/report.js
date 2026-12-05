'use strict';

/**
 * Report Builder
 * Builds the structured JSON summary report written after each provisioning run.
 */

function buildSummaryReport({
  clientId,
  projectId,
  businessName,
  adminEmail,
  adminName,
  adminUid,
  branchId,
  branchName,
  tier,
  subscriptionDays,
  dryRun,
  projectInfo,
  seedResult,
}) {
  const now    = new Date();
  const subEnd = new Date(now);
  subEnd.setDate(subEnd.getDate() + subscriptionDays);

  return {
    // Meta
    reportVersion:      1,
    generatedAt:        now.toISOString(),
    dryRun:             dryRun || false,
    provisionerVersion: require('../package.json').version || '1.0.0',

    // Client identity
    clientId:           clientId || null,
    projectId,
    businessName,

    // Admin
    adminEmail,
    adminName,
    adminUid:           adminUid || null,

    // Branch
    branchId,
    branchName,

    // Tier & subscription
    tier,
    subscriptionDays,
    subscriptionExpires: subEnd.toISOString().split('T')[0],

    // Firebase project info
    firebaseProjectUrl:  `https://console.firebase.google.com/project/${projectId}`,
    firestoreUrl:        `https://console.firebase.google.com/project/${projectId}/firestore`,
    authUrl:             `https://console.firebase.google.com/project/${projectId}/authentication`,

    // Seed stats
    documentsWritten:   seedResult?.documentsWritten  || 0,
    collectionsSeeded:  seedResult?.collectionsSeeded || 0,
    defaultCategoryId:  seedResult?.defaultCategoryId || null,
    timingTemplateId:   seedResult?.timingTemplateId  || null,

    // Next steps
    nextSteps: buildNextSteps({ tier, adminEmail, projectId }),
  };
}

function buildNextSteps({ tier, adminEmail, projectId }) {
  return [
    {
      order: 1,
      action: 'Send credentials to client',
      detail: `Email ${adminEmail} their temporary password. Instruct them to reset it immediately.`,
    },
    {
      order: 2,
      action: 'Client opens app and logs in',
      detail: 'They will see the feature set for the ' + tier.toUpperCase() + ' tier.',
    },
    {
      order: 3,
      action: 'Configure Branch details',
      detail: 'Settings → Branch Management: add address, phone, logo, and delivery zone.',
    },
    {
      order: 4,
      action: 'Set operating hours',
      detail: 'Settings → Timing Management: configure open/close times for each day.',
    },
    {
      order: 5,
      action: 'Add menu categories and items',
      detail: 'Settings → Menu Management: import or manually add their menu.',
    },
    ...(tier !== 'basic' ? [{
      order: 6,
      action: 'Configure aggregators (if applicable)',
      detail: 'Settings → Aggregator Settings: add Talabat, Careem, etc. credentials.',
    }] : []),
    {
      order: tier !== 'basic' ? 7 : 6,
      action: 'Verify Firestore indexes are built',
      detail: `Firebase console → ${projectId} → Firestore → Indexes. All should show "Enabled" within 10 min.`,
    },
    {
      order: tier !== 'basic' ? 8 : 7,
      action: 'Set subscription renewal reminder',
      detail: `Subscription expires in the registry. Set a calendar reminder 30 days before.`,
    },
  ];
}

module.exports = { buildSummaryReport };
