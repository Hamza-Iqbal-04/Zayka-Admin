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

// Initialize Firebase Admin for Project B (sendit-riders)
admin.initializeApp({
  credential: admin.credential.cert(serviceAccount)
});

const db = admin.firestore();
const auth = admin.auth();

const testAccounts = [
  {
    email: "admin@sendit.com",
    password: "password123",
    displayName: "Sendit Dispatch Admin",
    firestoreData: {
      email: "admin@sendit.com",
      name: "Sendit Dispatch Admin",
      role: "sendit_admin",
      staffType: "admin",
      phone: "+97455000000",
      createdAt: admin.firestore.FieldValue.serverTimestamp()
    }
  },
  {
    email: "driver1@sendit.com",
    password: "password123",
    displayName: "Jassim Al-Thani",
    firestoreData: {
      email: "driver1@sendit.com",
      name: "Jassim Al-Thani",
      role: "driver",
      staffType: "driver",
      phone: "+97455551234",
      status: "online",
      isAvailable: true,
      rating: 4.8,
      vehicle: {
        type: "car",
        modelName: "Toyota Camry",
        number: "QA-5566"
      },
      currentLocation: new admin.firestore.GeoPoint(25.2925, 51.5200), // Doha Corniche
      createdAt: admin.firestore.FieldValue.serverTimestamp()
    }
  },
  {
    email: "driver2@sendit.com",
    password: "password123",
    displayName: "Mohamed Mansour",
    firestoreData: {
      email: "driver2@sendit.com",
      name: "Mohamed Mansour",
      role: "driver",
      staffType: "driver",
      phone: "+97466665678",
      status: "online",
      isAvailable: true,
      rating: 4.9,
      vehicle: {
        type: "motorcycle",
        modelName: "Yamaha TMAX",
        number: "QA-7788"
      },
      currentLocation: new admin.firestore.GeoPoint(25.3200, 51.5300), // West Bay
      createdAt: admin.firestore.FieldValue.serverTimestamp()
    }
  }
];

async function seed() {
  console.log("🚀 Starting database seeding for Project B (sendit-riders)...");

  for (const account of testAccounts) {
    // 1. Try to create/retrieve Auth User (non-blocking)
    try {
      let authUser;
      try {
        authUser = await auth.getUserByEmail(account.email);
        console.log(`👤 Auth user already exists: ${account.email}`);
      } catch (authError) {
        if (authError.code === "auth/user-not-found") {
          authUser = await auth.createUser({
            email: account.email,
            password: account.password,
            displayName: account.displayName,
            emailVerified: true
          });
          console.log(`✅ Auth user created successfully: ${account.email}`);
        } else {
          throw authError;
        }
      }
    } catch (authError) {
      console.warn(`⚠️ Warning setting up Auth account for ${account.email}: ${authError.message}`);
      console.warn(`👉 Please ensure Firebase Authentication is enabled with the "Email/Password" provider in the Firebase Console.`);
    }

    // 2. Set/Merge Firestore staff record (always run)
    try {
      const docRef = db.collection("staff").doc(account.email);
      await docRef.set(account.firestoreData);
      console.log(`📝 Firestore record written for: ${account.email}`);
    } catch (dbError) {
      console.error(`❌ Error writing to Firestore for ${account.email}:`, dbError.message);
    }
  }

  console.log("\n✨ Seeding completed successfully!");
  process.exit(0);
}

seed();
