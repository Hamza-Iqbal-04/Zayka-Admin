const admin = require("firebase-admin");
let serviceAccount;
try {
  serviceAccount = process.env.SENDIT_SERVICE_ACCOUNT_KEY
    ? JSON.parse(process.env.SENDIT_SERVICE_ACCOUNT_KEY)
    : require("./sendit-service-account.json");
} catch (e) {
  console.error("❌ Sendit service account not configured. Set SENDIT_SERVICE_ACCOUNT_KEY environment variable or provide sendit-service-account.json.");
  process.exit(1);
}

if (!serviceAccount || !serviceAccount.client_email) {
  console.error("❌ Invalid Sendit service account key. Please configure valid service account credentials via SENDIT_SERVICE_ACCOUNT_KEY.");
  process.exit(1);
}

// Initialize Firebase Admin for Project B (senditdrivers)
admin.initializeApp({
  credential: admin.credential.cert(serviceAccount)
});

const db = admin.firestore();
const auth = admin.auth();

async function syncAuth() {
  console.log("🔄 Fetching all staff from Firestore...");
  const snapshot = await db.collection("staff").get();
  
  if (snapshot.empty) {
    console.log("❌ No staff documents found in Firestore.");
    process.exit(0);
  }

  console.log(`🔍 Found ${snapshot.size} staff member(s). Syncing and resetting passwords...`);

  for (const doc of snapshot.docs) {
    const data = doc.data();
    const email = doc.id.includes("@") ? doc.id : data.email;
    const name = data.name || data.displayName || "Sendit Driver";

    if (!email || !email.includes("@")) {
      console.log(`⚠️ Skipping staff document '${doc.id}' because it has no valid email.`);
      continue;
    }

    try {
      // Check if user exists in Firebase Auth
      let authUser;
      try {
        authUser = await auth.getUserByEmail(email);
        console.log(`👤 User already exists in Auth: ${email}. Force-resetting password to 'password123'...`);
        await auth.updateUser(authUser.uid, { password: "password123" });
        console.log(`✅ Password reset successfully for ${email}`);
      } catch (err) {
        if (err.code === "auth/user-not-found") {
          // Create user in Firebase Auth with default password
          authUser = await auth.createUser({
            email: email,
            password: "password123", // Default password
            displayName: name,
            emailVerified: true
          });
          console.log(`✅ Created Auth account for ${email} with password 'password123'`);
        } else {
          throw err;
        }
      }
    } catch (e) {
      console.error(`❌ Error syncing/resetting ${email}:`, e.message);
    }
  }

  console.log("\n✨ Sync completed! All driver passwords in Authentication have been set/reset to: password123");
  process.exit(0);
}

syncAuth().catch(err => {
  console.error("Fatal error:", err);
  process.exit(1);
});
