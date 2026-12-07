const { HttpsError, logger: functionsLogger } = require('firebase-functions/v2/https');
const { logger } = require('firebase-functions');
const admin = require('firebase-admin');

/**
 * Uploads a service account JSON to Google Cloud Secret Manager.
 * 
 * Flow:
 * 1. Validates the JSON format.
 * 2. Creates or updates a secret in GCP Secret Manager (named `tenant-key-<projectId>`).
 * 3. Saves the secret name in the client's `credentials/service_account` Firestore doc.
 * 
 * Never saves the actual JSON in Firestore.
 */
exports.uploadServiceAccountKey = async (request) => {
  const data = request.data || {};
  const projectId = (data.projectId || '').toString().trim().toLowerCase();
  const clientId = (data.clientId || '').toString().trim();
  const keyJsonStr = (data.keyJson || '').toString().trim();

  // Authorization: devadmin only
  if (!request.auth || !request.auth.uid) {
    throw new HttpsError('unauthenticated', 'Must be authenticated to upload credentials.');
  }
  // 2. Verify devadmin role from the registry staff collection
  const registryDb = admin.firestore();
  const authEmail = (request.auth.token?.email || '').toString().trim().toLowerCase();
  const staffCandidates = [authEmail, request.auth.uid].filter(Boolean);
  let staffRole = '';
  for (const candidate of staffCandidates) {
    const snap = await registryDb.collection('staff').doc(candidate).get();
    if (snap.exists) {
      staffRole = (snap.data().role || '').toString().toLowerCase().trim();
      break;
    }
  }
  if (!staffRole && authEmail) {
    const snap = await registryDb.collection('staff').where('email', '==', authEmail).limit(1).get();
    if (!snap.empty) staffRole = (snap.docs[0].data().role || '').toString().toLowerCase().trim();
  }
  if (staffRole !== 'devadmin') {
    throw new HttpsError('permission-denied', 'Only platform administrators can upload service account credentials.');
  }

  if (!projectId || !clientId || !keyJsonStr) {
    throw new HttpsError('invalid-argument', 'Missing projectId, clientId, or keyJson.');
  }

  // 1. Validate JSON — must be a proper service_account key
  let parsedJson;
  try {
    parsedJson = JSON.parse(keyJsonStr);
    if (parsedJson.type !== 'service_account') {
      throw new Error('JSON type field must be "service_account".');
    }
    if (!parsedJson.project_id || !parsedJson.client_email || !parsedJson.private_key) {
      throw new Error('Missing standard service account fields (project_id, client_email, private_key).');
    }
  } catch (err) {
    throw new HttpsError('invalid-argument', `Invalid service account JSON: ${err.message}`);
  }

  // Ensure the uploaded JSON's project_id matches the target projectId
  if (parsedJson.project_id !== projectId) {
    throw new HttpsError('invalid-argument', `JSON project_id ("${parsedJson.project_id}") does not match target projectId ("${projectId}").`);
  }

  // Verify the client record exists and matches
  const clientRef = registryDb.collection('clients').doc(clientId);
  const clientSnap = await clientRef.get();
  if (!clientSnap.exists) {
    throw new HttpsError('not-found', `No client record found for clientId: ${clientId}`);
  }
  if (clientSnap.data().projectId !== projectId) {
    throw new HttpsError('invalid-argument', 'projectId does not match the registered client record.');
  }

  const { SecretManagerServiceClient } = require('@google-cloud/secret-manager');
  const client = new SecretManagerServiceClient();
  const gcpProject = process.env.GCLOUD_PROJECT || process.env.GOOGLE_CLOUD_PROJECT || admin.app().options.projectId;
  const parent = `projects/${gcpProject}`;
  const secretId = `tenant-key-${projectId}`;
  let secretName = `${parent}/secrets/${secretId}`;

  try {
    // 2. Create or get the Secret
    try {
      await client.getSecret({ name: secretName });
    } catch (err) {
      if (err.code === 5) { // NOT_FOUND
        const [secret] = await client.createSecret({
          parent: parent,
          secretId: secretId,
          secret: {
            replication: {
              automatic: {},
            },
          },
        });
        secretName = secret.name;
      } else {
        throw err;
      }
    }

    // 3. Add a new version with the JSON payload
    const [version] = await client.addSecretVersion({
      parent: secretName,
      payload: {
        data: Buffer.from(keyJsonStr, 'utf8'),
      },
    });

    // 4. Save the reference in Firestore (NOT the JSON itself)
    // Also delete any legacy plaintext key that may have been stored previously
    const credRef = registryDb
      .collection('clients')
      .doc(clientId)
      .collection('credentials')
      .doc('service_account');

    await credRef.set({
      secretVersionName: version.name, // e.g., projects/123/secrets/tenant-key-abc/versions/2
      projectId,
      uploadedAt: admin.firestore.FieldValue.serverTimestamp(),
      uploadedBy: request.auth.token?.email || request.auth.uid,
      // Remove any legacy plaintext key on re-upload
      keyJson: admin.firestore.FieldValue.delete(),
    }, { merge: true });

    logger.info(`[uploadServiceAccountKey] Credentials stored for client ${clientId} (${projectId}): ${version.name}`);

    return {
      success: true,
      message: 'Service account uploaded securely to Secret Manager.',
    };

  } catch (error) {
    logger.error(`[uploadServiceAccountKey] Failed for ${projectId}:`, error);
    if (error.code === 7) { // PERMISSION_DENIED
      throw new HttpsError('permission-denied', 'Cloud Functions service account lacks Secret Manager Admin permissions.');
    }
    if (error.code) throw error;
    throw new HttpsError('internal', `Failed to store secret: ${error.message}`);
  }
};
