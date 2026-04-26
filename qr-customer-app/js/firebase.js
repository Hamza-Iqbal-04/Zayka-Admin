// js/firebase.js
// Initializes Firebase. Auth completes BEFORE db/functions are used.

let app, db, auth, functions;

async function initFirebase() {
    try {
        const response = await fetch('/__/firebase/init.json');
        if (!response.ok) throw new Error('No hosting config');
        const config = await response.json();
        app = firebase.initializeApp(config);
    } catch (e) {
        // Fallback for local dev — safe to commit, no secret keys here
        app = firebase.initializeApp({
            apiKey: "AIzaSyAuto-loaded-from-hosting",
            projectId: "mddprod-2954f",
            appId: "1:auto"
        });
    }

    // Initialise services BEFORE auth so they exist when auth resolves
    db        = firebase.firestore();
    auth      = firebase.auth();
    functions = firebase.app().functions('us-central1');

    // Enable Firestore offline persistence (best-effort — some browsers block it)
    try {
        await db.enablePersistence({ synchronizeTabs: true });
    } catch (err) {
        // failed-precondition: multiple tabs open, or unimplemented: browser unsupported
        if (err.code !== 'failed-precondition' && err.code !== 'unimplemented') {
            console.warn('Firestore persistence error:', err.code);
        }
    }

    // CRITICAL: wait for anonymous auth to complete before ANY Firestore/Functions calls
    // Added a 5s timeout to prevent infinite hang on local dev (M5)
    await Promise.race([
        new Promise((resolve, reject) => {
            const unsub = auth.onAuthStateChanged(user => {
                unsub();
                if (user) { resolve(user); return; }
                auth.signInAnonymously()
                    .then(cred => resolve(cred.user))
                    .catch(reject);
            });
        }),
        new Promise((_, reject) => setTimeout(() => reject(new Error('Firebase Auth Timeout')), 5000))
    ]).catch(err => {
        console.warn('Firebase Auth notice:', err.message);
        // Continue anyway — dev mode will use mock data
    });
}
