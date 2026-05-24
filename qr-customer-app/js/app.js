// js/app.js — Main controller: screen navigation, URL parsing, init
// Robust: better screen routing, session expiry handling, visibility listener

// ─── Screen Management ────────────────────────────────────────────────────────
const SCREEN_IDS = ['loading','error','landing','menu','cart','checkout','tracker','closed'];
const screens = {};
SCREEN_IDS.forEach(id => { screens[id] = document.getElementById(`${id}-screen`); });

function showScreen(screenId) {
    if (screenId === 'checkout' && window.AppState.cart.length === 0) {
        showToast(window.t('emptyCartWarning'), 'warning');
        screenId = 'cart';
    }
    SCREEN_IDS.forEach(id => {
        const el = screens[id];
        if (el) el.style.display = 'none';
    });
    const target = screens[screenId];
    if (target) {
        target.style.display = 'flex';
        // Use scrollTop instead of window.scrollTo to avoid iOS PWA jank (M2)
        target.scrollTop = 0;
        if (screenId === 'checkout') {
            renderCheckoutSummary();
        }
    }
}

function showError(message) {
    const el = document.getElementById('error-message');
    if (el) el.textContent = message || 'An unexpected error occurred.';
    showScreen('error');
}

// ─── URL Params ───────────────────────────────────────────────────────────────
function getUrlParams() {
    const params = new URLSearchParams(window.location.search);
    const selectedBranchId = params.get('b');
    return {
        token:       params.get('token'),
        tableId:     params.get('t'),
        branchIds:   selectedBranchId ? [selectedBranchId] : [],
        rotationKey: params.get('r'),
    };
}

// ─── Device ID (persistent per-browser) ──────────────────────────────────────
function getDeviceId() {
    let id = localStorage.getItem('qr_device_id');
    if (!id) {
        const randomId = (crypto.randomUUID && crypto.randomUUID()) ||
            (Math.random().toString(36).substr(2, 9) + Date.now().toString(36));
        id = `dev_${randomId}`;
        localStorage.setItem('qr_device_id', id);
    }
    return id;
}

// ─── Global App State ─────────────────────────────────────────────────────────
window.AppState = {
    session:    null,
    menu:       null,
    branchInfo: { currency: 'QAR', name: '', tableName: '' }, // safe defaults (fixes H2)
    cart:       [],
    params:     getUrlParams(),
    customer:   { name: '', phone: '', email: '', marketingConsent: true },
};

// ─── Entry Point ──────────────────────────────────────────────────────────────
document.addEventListener('DOMContentLoaded', async () => {
    // C3 fix: wrap everything so errors always show the error screen, never infinite spinner
    try {
        await _init();
    } catch (err) {
        console.error('[QR] Fatal init error:', err);
        showError(err.message || 'Failed to load. Please refresh and try again.');
    }
});

async function _init() {
    // 1. Init Firebase (includes waiting for auth — C4 fix)
    await initFirebase();

    // 2. Validate URL params
    let { token, tableId } = window.AppState.params;
    let branchIds = Array.isArray(window.AppState.params.branchIds)
        ? window.AppState.params.branchIds
        : [];
    let branchId = branchIds[0] || '';
    
    // DEV MODE BYPASS: Allow loading without params if on localhost
    const isLocal = window.location.hostname === 'localhost' || window.location.hostname === '127.0.0.1';
    if (isLocal && (!token || !tableId || !branchId)) {
        console.warn('🛠️ Dev Mode: No QR parameters found. Loading with mock data.');
        token = 'dev-token';
        tableId = 'Table 1';
        branchId = 'dev-branch';
        branchIds = [branchId];
        window.AppState.params = { token, tableId, branchIds };
    } else if (!token || !tableId || !branchId) {
        showError(window.t('invalidQr'));
        return;
    }

    // ─── OPTIMISTIC UI LOAD ───
    // Instantly load the menu from Firestore while the backend securely validates the session.
    // This completely hides any Cloud Function "cold start" delay (which can take 15s).
    let isOptimisticLoadComplete = false;
    let realTableName = tableId;

    if (!isLocal && branchId) {
        try {
            const appFeaturesDoc = await db.collection('config').doc('app_features').get();
            const hasInventory = appFeaturesDoc.exists && appFeaturesDoc.data().inventory && appFeaturesDoc.data().inventory.stock_management === true;
            
            let menuQuery = db.collection('menu_items').where('branchIds', 'array-contains', branchId);
            if (hasInventory) {
                menuQuery = menuQuery.where('isAvailable', '==', true);
            }

            const [branchDoc, categoriesSnap, itemsSnap] = await Promise.all([
                db.collection('Branch').doc(branchId).get(),
                db.collection('menu_categories').get(),
                menuQuery.get()
            ]);
            
            if (branchDoc.exists) {
                const bData = branchDoc.data();
                const tablesMap = bData.Tables || bData.tables || {};
                if (tablesMap[tableId] && (tablesMap[tableId].name || tablesMap[tableId].tableName)) {
                    realTableName = tablesMap[tableId].name || tablesMap[tableId].tableName;
                }

                window.AppState.branchInfo = {
                    name: bData.BranchName || bData.name || 'Restaurant',
                    currency: bData.currency || 'QAR',
                    tableName: realTableName
                };
                
                window.AppState.menu = {
                    categories: categoriesSnap.docs.map(d => ({ id: d.id, ...d.data() })),
                    items: itemsSnap.docs.map(d => ({ id: d.id, ...d.data() }))
                };

                const name = window.AppState.branchInfo.name;
                document.getElementById('restaurant-name').textContent = name;
                document.getElementById('menu-restaurant-name').textContent = name;
                document.getElementById('table-badge').textContent = window.formatTableName(realTableName);
                document.getElementById('menu-table-name').textContent = window.formatTableName(realTableName);

                renderCategories();
                renderMenu();
                
                if (sessionStorage.getItem('hasStartedOrdering')) {
                    showScreen('menu');
                } else {
                    showScreen('landing');
                }
                isOptimisticLoadComplete = true;
            }
        } catch (err) {
            console.warn("[QR] Optimistic UI load failed. Falling back to server.", err);
        }
    }

    // 3. Validate QR + create/join session
    let data;
    try {
        if (isLocal && token === 'dev-token') {
            // Use mock data for dev mode
            data = getMockDevData(tableId, branchId);
        } else {
            const validateFn = functions.httpsCallable('validateQrScan');
            const result = await validateFn({
                token,
                tableId,
                branchIds: [branchId],
                rotationKey: window.AppState.params.rotationKey,
                deviceId: getDeviceId(),
            });
            data = result.data;
        }
    } catch (err) {
        const code = err.code || '';
        if (code === 'functions/permission-denied') {
            showError(window.t('expiredQr'));
        } else if (code === 'functions/not-found') {
            showError(window.t('deactivatedQr'));
        } else if (code === 'functions/failed-precondition') {
            showError(err.message || window.t('restaurantClosed'));
        } else {
            showError(window.t('couldNotConnect'));
        }
        return; // stop — error screen is already shown
    }

    // 4. Populate state
    window.AppState.session    = { ...data.session, id: data.sessionId };
    window.AppState.menu       = data.menu;
    window.AppState.branchInfo = data.branchInfo;

    // Restore cart from Firestore session (handles page refresh mid-order)
    if (data.session.cart && Array.isArray(data.session.cart.items) && data.session.cart.items.length > 0) {
        window.AppState.cart = data.session.cart.items;
    }

    // 5. Fill static UI strings
    const name = data.branchInfo.name || 'Restaurant';
    const displayTableName = (realTableName !== tableId) ? realTableName : (data.session.tableName || tableId);

    document.getElementById('restaurant-name').textContent      = name;
    document.getElementById('menu-restaurant-name').textContent = name;
    document.getElementById('table-badge').textContent          = window.formatTableName(displayTableName);
    document.getElementById('menu-table-name').textContent      = window.formatTableName(displayTableName);
    hydrateCustomerContactForm(data.session.customer);

    // 6. Start real-time listeners (skip for dev mode as Firestore won't have the dev session)
    if (token !== 'dev-token') {
        startSessionListener(data.sessionId);
    }

    // 7. Render menu (in case server has updated items or optimistic load failed)
    renderCategories();
    renderMenu();
    updateCartUI();

    // 8. Decide initial screen — handle all session states
    const sessionStatus = data.session.status;
    const hasStarted = sessionStorage.getItem('hasStartedOrdering');

    if (sessionStatus === 'closed') {
        showScreen('closed');
    } else if (sessionStatus === 'waiting_payment') {
        // Session is waiting for bill — show tracker with bill-requested indicator
        renderTrackerOrders();
        showScreen('tracker');
        // Bill UI will be updated by session listener
    } else if (data.session.orderIds && data.session.orderIds.length > 0) {
        renderTrackerOrders();
        showScreen('tracker');
    } else if (sessionStatus === 'open' || !hasStarted) {
        showScreen('landing');
    } else {
        showScreen('menu');
    }
}

function storedCustomerContact() {
    try {
        const raw = localStorage.getItem('qr_customer_contact');
        if (!raw) return null;
        const parsed = JSON.parse(raw);
        return parsed && typeof parsed === 'object' ? parsed : null;
    } catch (_) {
        return null;
    }
}

function hydrateCustomerContactForm(sessionCustomer) {
    const saved = storedCustomerContact() || {};
    const source = sessionCustomer && typeof sessionCustomer === 'object'
        ? { ...saved, ...sessionCustomer }
        : saved;
    const customer = {
        name: (source.name || '').toString(),
        phone: (source.phone || '').toString(),
        email: (source.email || '').toString(),
        marketingConsent: source.marketingConsent !== false,
    };
    window.AppState.customer = customer;

    const nameEl = document.getElementById('customer-name');
    const phoneEl = document.getElementById('customer-phone');
    const emailEl = document.getElementById('customer-email');
    const consentEl = document.getElementById('marketing-consent');
    if (nameEl) nameEl.value = customer.name;
    if (phoneEl) phoneEl.value = customer.phone;
    if (emailEl) emailEl.value = customer.email;
    if (consentEl) consentEl.checked = customer.marketingConsent;
}

function persistCustomerContact(customer) {
    const clean = {
        name: (customer.name || '').toString().trim(),
        phone: (customer.phone || '').toString().trim(),
        email: (customer.email || '').toString().trim().toLowerCase(),
        marketingConsent: customer.marketingConsent !== false,
    };
    window.AppState.customer = clean;
    try {
        localStorage.setItem('qr_customer_contact', JSON.stringify(clean));
    } catch (_) {}
}

/**
 * Provides sample data for local development/UI testing
 */
function getMockDevData(tableId, branchId) {
    return {
        sessionId: 'dev-session-123',
        branchInfo: {
            name: 'Qore Restaurant (Dev)',
            currency: 'QAR',
            tableName: tableId
        },
        session: {
            status: 'open',
            tableName: tableId,
            orderIds: []
        },
        menu: {
            categories: [
                { id: 'cat1', name: 'Main Course', sortOrder: 1 },
                { id: 'cat2', name: 'Beverages', sortOrder: 2 }
            ],
            items: [
                { id: 'item1', name: 'Classic Burger', price: 45.00, categoryId: 'cat1', description: 'Juicy beef patty with cheese and lettuce', isNonVeg: true, tags: 'Spicy' },
                { id: 'item2', name: 'Fresh Lime Soda', price: 15.00, categoryId: 'cat2', description: 'Refreshing lime and soda water', isVeg: true, tags: ['Healthy'] }
            ]
        }
    };
}

// ─── Landing ──────────────────────────────────────────────────────────────────
document.getElementById('start-ordering-btn').addEventListener('click', async () => {
    const btn = document.getElementById('start-ordering-btn');
    btn.disabled = true;

    // If the user clicks very fast, the optimistic UI might be showing while the
    // backend session is still being created (cold start). Wait for it silently.
    if (!window.AppState.session || !window.AppState.session.id) {
        const originalText = btn.innerHTML;
        btn.innerHTML = '<span style="opacity:0.7">Connecting to table...</span>';
        while (!window.AppState.session || !window.AppState.session.id) {
            await new Promise(r => setTimeout(r, 200));
        }
        btn.innerHTML = originalText;
    }

    const count = parseInt(document.getElementById('guest-count').textContent) || 1;
    try {
        await db.collection('qr_sessions').doc(window.AppState.session.id).update({
            coverCount:     count,
            status:         'ordering',
            lastActivityAt: firebase.firestore.FieldValue.serverTimestamp(),
        });
    } catch (e) {
        console.warn('Could not update cover count:', e);
    } finally {
        btn.disabled = false;
    }
    sessionStorage.setItem('hasStartedOrdering', 'true');
    showScreen('menu');
});

document.getElementById('guest-plus').addEventListener('click', () => {
    const el = document.getElementById('guest-count');
    const currentVal = parseInt(el.getAttribute('data-guests') || el.textContent) || 1;
    const newVal = Math.min(20, currentVal + 1);
    el.setAttribute('data-guests', newVal);
    el.textContent = window.tNum(newVal);
});
document.getElementById('guest-minus').addEventListener('click', () => {
    const el = document.getElementById('guest-count');
    const currentVal = parseInt(el.getAttribute('data-guests') || el.textContent) || 1;
    const newVal = Math.max(1, currentVal - 1);
    el.setAttribute('data-guests', newVal);
    el.textContent = window.tNum(newVal);
});

// ─── Navigation ───────────────────────────────────────────────────────────────
document.getElementById('view-cart-btn').addEventListener('click',  () => showScreen('cart'));
document.getElementById('fcb-view-cart').addEventListener('click',  () => showScreen('cart'));
document.getElementById('cart-back-btn').addEventListener('click',  () => showScreen('menu'));
document.getElementById('cart-browse-btn').addEventListener('click',() => showScreen('menu'));
document.getElementById('checkout-continue-btn').addEventListener('click', () => {
    if (window.AppState.cart.length === 0) {
        showToast(window.t('emptyCartWarning'), 'warning');
        return;
    }
    showScreen('checkout');
});
document.getElementById('checkout-back-btn').addEventListener('click', () => showScreen('cart'));

document.getElementById('order-more-btn').addEventListener('click', () => {
    // Don't clear cart — user may have items in it already
    // Just navigate back to menu so they can browse and add more
    const session = window.AppState.session;

    // If session was waiting_payment (bill requested), warn user
    if (session && session.status === 'waiting_payment') {
        showToast('📋 Adding more items will cancel your bill request.', 'info', 3000);
    }

    showScreen('menu');
});

document.getElementById('view-orders-btn').addEventListener('click', () => {
    renderTrackerOrders();
    showScreen('tracker');
});
