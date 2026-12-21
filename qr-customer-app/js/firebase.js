// js/firebase.js
// Initializes Firebase. Auth completes BEFORE db/functions are used.

let app, db, auth, functions;

async function initFirebase() {
    // ── 1. Load Firebase config from hosting reserved endpoint ──────────────
    // Retry transient network issues. On non-localhost origins, refuse to fall
    // back to production mddprod-2954f so QA scans never hit live prod data.
    const isLocalHost =
        window.location.hostname === 'localhost' ||
        window.location.hostname === '127.0.0.1';
    let firebaseConfig = null;
    let lastCfgErr = null;
    for (let attempt = 1; attempt <= 2; attempt++) {
        try {
            const ac = new AbortController();
            const timeout = setTimeout(() => ac.abort(), 6000);
            const response = await fetch('/__/firebase/init.json', { signal: ac.signal });
            clearTimeout(timeout);
            if (!response.ok) throw new Error('Hosting config not OK: ' + response.status);
            firebaseConfig = await response.json();
            break;
        } catch (e) {
            lastCfgErr = e;
            console.warn('[QR] firebase/init.json attempt', attempt, 'failed:', e.message);
            if (attempt < 2) await new Promise((r) => setTimeout(r, 500));
        }
    }

    if (!firebaseConfig && !isLocalHost) {
        throw new Error(
            'Unable to load restaurant configuration (/__/firebase/init.json): ' +
            (lastCfgErr?.message || 'network error')
        );
    }

    // Guard: don't re-initialize if Firebase SDK already has an app
    if (!firebase.apps.length) {
        app = firebase.initializeApp(firebaseConfig || {
            apiKey: 'AIzaSyBfallback-not-used-on-hosting',
            projectId: 'mddprod-2954f',
            appId: '1:1049348530764:web:fallback',
            authDomain: 'mddprod-2954f.firebaseapp.com',
            storageBucket: 'mddprod-2954f.appspot.com',
        });
    } else {
        app = firebase.app();
    }

    // ── 2. Initialise services ───────────────────────────────────────────────
    db        = firebase.firestore();
    auth      = firebase.auth();
    functions = firebase.app().functions('us-central1');

    // ── 3. Firestore offline persistence (best-effort) ───────────────────────
    try {
        await db.enablePersistence({ synchronizeTabs: true });
    } catch (err) {
        // failed-precondition: multiple tabs open; unimplemented: Safari private mode
        if (err.code !== 'failed-precondition' && err.code !== 'unimplemented') {
            console.warn('[QR] Firestore persistence error:', err.code);
        }
    }

    // ── 4. Anonymous auth — MUST complete before any Firestore/Functions call ─
    // We wait up to 15s. On timeout we still continue but log it; the Cloud
    // Function accepts unauthenticated calls for the customer-facing QR flow.
    await _waitForAnonymousAuth(15000);
}

/**
 * Waits for the Firebase anonymous user to be ready.
 * Resolves with the user or null on timeout.
 */
async function _waitForAnonymousAuth(timeoutMs = 15000) {
    return new Promise((resolve) => {
        let settled = false;
        let unsub = null;

        const finish = (user) => {
            if (settled) return;
            settled = true;
            if (unsub) { try { unsub(); } catch (_) {} }
            resolve(user);
        };

        const timer = setTimeout(() => {
            console.warn('[QR] Anonymous auth timed out after', timeoutMs, 'ms — continuing without auth');
            finish(null);
        }, timeoutMs);

        try {
            unsub = auth.onAuthStateChanged(async (user) => {
                if (settled) return;
                if (user) {
                    clearTimeout(timer);
                    finish(user);
                    return;
                }
                // No current user — sign in anonymously
                try {
                    const cred = await auth.signInAnonymously();
                    clearTimeout(timer);
                    finish(cred.user);
                } catch (err) {
                    console.warn('[QR] Anonymous sign-in failed:', err.code || err.message);
                    clearTimeout(timer);
                    finish(null);
                }
            });
        } catch (err) {
            console.warn('[QR] onAuthStateChanged setup failed:', err);
            clearTimeout(timer);
            resolve(null);
        }
    });
}
