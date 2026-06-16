// js/app.js — Main controller: screen navigation, URL parsing, init
// Robust: better screen routing, session expiry handling, visibility listener

// ─── Init Error Guard ────────────────────────────────────────────────────────
// Errors fired during SDK cold-start are almost always benign (Firebase auth
// race, font load 404s, etc.). We suppress them for the first 10 s so
// customers never see a spurious "recovered a screen issue" toast on every QR
// scan. Once _init() resolves we enable the handler for real runtime errors.
let _appInitComplete = false;
const _appInitStartMs = Date.now();
const _INIT_GRACE_MS = 10000;

/**
 * Returns true if the JS error originated from an external/CDN script
 * (Firebase SDK, Google Fonts, gstatic, etc.) that we cannot control.
 */
function _isExternalErrorSource(event) {
    const src = (event.filename || '').toLowerCase();
    return [
        'gstatic.com', 'firebasejs', 'googleapis.com',
        'googletagmanager', 'fonts.google', 'jsdelivr.net', 'cloudflare'
    ].some(token => src.includes(token));
}

let _lastRuntimeRecoveryNoticeAt = 0;

function showRuntimeRecoveryNotice(message) {
    const now = Date.now();
    if (now - _lastRuntimeRecoveryNoticeAt < 30000) return;
    _lastRuntimeRecoveryNoticeAt = now;

    let banner = document.getElementById('qr-runtime-recovery-banner');
    if (!banner) {
        banner = document.createElement('div');
        banner.id = 'qr-runtime-recovery-banner';
        banner.style.cssText = [
            'position:fixed',
            'left:14px',
            'right:14px',
            'top:calc(env(safe-area-inset-top,0px) + 12px)',
            'z-index:9999',
            'display:flex',
            'align-items:center',
            'gap:10px',
            'padding:12px 14px',
            'border-radius:16px',
            'background:rgba(17,24,39,0.92)',
            'color:#fff',
            'box-shadow:0 16px 40px rgba(0,0,0,0.22)',
            'font:600 13px/1.35 system-ui,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif'
        ].join(';');
        document.body.appendChild(banner);
    }
    banner.innerHTML = `<span style="font-size:18px;">&#8635;</span><span style="flex:1;">${message}</span>`;
    banner.style.display = 'flex';
    setTimeout(() => {
        if (banner) banner.style.display = 'none';
    }, 6500);
}

window.addEventListener('error', (event) => {
    // Suppress all errors during the init grace period (SDK loading, cold-start, etc.)
    if (!_appInitComplete && (Date.now() - _appInitStartMs) < _INIT_GRACE_MS) return;
    // Suppress errors from third-party scripts we cannot control
    if (_isExternalErrorSource(event)) return;
    // Suppress opaque cross-origin "Script error." with no actionable info
    if (event.message === 'Script error.' && !event.filename) return;
    console.error('[QR] Runtime error:', event.error || event.message);
    showRuntimeRecoveryNotice('We recovered a small screen issue. You can continue ordering.');
});

window.addEventListener('unhandledrejection', (event) => {
    // Suppress during init grace period
    if (!_appInitComplete && (Date.now() - _appInitStartMs) < _INIT_GRACE_MS) return;
    // Suppress known benign Firebase/auth promise rejections
    const code = String(event.reason?.code || '');
    if (code.startsWith('auth/') || code === 'failed-precondition' ||
        code === 'unavailable' || code.includes('network-request-failed')) return;
    console.error('[QR] Unhandled async error:', event.reason);
    showRuntimeRecoveryNotice('That action did not finish. Please try once more.');
});

// ─── Loading Step Indicator ───────────────────────────────────────────────────
// Drives the premium step-based loading UI.
// Steps: 'auth' | 'menu' | 'session'
// State: 'active' | 'done'
function setLoadingStep(stepId, state) {
    const el = document.getElementById(`lstep-${stepId}`);
    if (!el) return;
    el.classList.remove('loading-step-active', 'loading-step-done');
    if (state === 'active') el.classList.add('loading-step-active');
    if (state === 'done')   el.classList.add('loading-step-done');
}
function setLoadingStatusText(text) {
    const el = document.getElementById('loading-status-text');
    if (el) {
        el.style.opacity = '0';
        setTimeout(() => { el.textContent = text; el.style.opacity = '1'; }, 180);
    }
}
function showLoadingRetry() {
    const retryBtn = document.getElementById('loading-retry-btn');
    const note     = document.getElementById('loading-timeout-note');
    if (retryBtn) retryBtn.style.display = 'flex';
    if (note)     note.style.display     = 'block';
    setLoadingStatusText('Connection is taking too long…');
}

// ─── Screen Management ────────────────────────────────────────────────────────
const SCREEN_IDS = ['loading','error','landing','menu','cart','checkout','tracker','closed'];
const screens = {};
SCREEN_IDS.forEach(id => { screens[id] = document.getElementById(`${id}-screen`); });

function showScreen(screenId) {
    const cart = Array.isArray(window.AppState?.cart) ? window.AppState.cart : [];
    if (screenId === 'checkout' && cart.length === 0) {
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
    let token = params.get('token');
    let tableId = params.get('t');
    let branchId = params.get('b');
    let rotationKey = params.get('r');

    // Parse path parameters for clean RESTful URLs: /scan/<branchId>/<tableId>
    const path = window.location.pathname;
    const pathSegments = path.split('/').filter(s => s.trim().length > 0);
    // Expecting path structure to start with 'scan', followed by branchId and tableId
    if (pathSegments.length >= 3 && pathSegments[0] === 'scan') {
        branchId = decodeURIComponent(pathSegments[1]);
        tableId = decodeURIComponent(pathSegments[2]);
    }

    return {
        token: token,
        tableId: tableId,
        branchIds: branchId ? [branchId] : [],
        rotationKey: rotationKey,
    };
}

// ─── Device ID (persistent per-browser) ──────────────────────────────────────
function getDeviceId() {
    let id = localStorage.getItem('qr_device_id');
    if (!id) {
        const randomId = (globalThis.crypto?.randomUUID?.()) ||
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
    recipeStockControlEnabled: false,
};

async function updateQrSession(action, payload = {}) {
    if (!window.AppState.session?.id) {
        throw new Error('QR session is not ready yet.');
    }
    const fn = functions.httpsCallable('qrUpdateSession');
    const result = await fn({
        sessionId: window.AppState.session.id,
        action,
        deviceId: getDeviceId(),
        ...payload,
    });
    if (result?.data?.cartVersion !== undefined && window.AppState.session) {
        window.AppState.session.cart = {
            ...(window.AppState.session.cart || {}),
            version: result.data.cartVersion,
        };
    }
    return result?.data || {};
}

function featureEnabled(features, module, subFeature) {
    const moduleData = features && features[module];
    if (!moduleData || typeof moduleData !== 'object') return false;
    if (moduleData.enabled !== true) return false;
    return subFeature ? moduleData[subFeature] === true : true;
}

function recipeStockControlEnabled(features) {
    return featureEnabled(features, 'settings', 'menu_management') &&
        featureEnabled(features, 'inventory', 'stock_management') &&
        featureEnabled(features, 'supply_chain', 'ingredients') &&
        featureEnabled(features, 'supply_chain', 'recipes');
}

function customerVisibleMenuItem(item) {
    return item && item.isActive !== false && item.isAvailable !== false;
}

// ─── Entry Point ──────────────────────────────────────────────────────────────
document.addEventListener('DOMContentLoaded', async () => {
    // C3 fix: wrap everything so errors always show the error screen, never infinite spinner
    try {
        await _init();
        _appInitComplete = true; // ← activate runtime error reporting after clean boot
    } catch (err) {
        console.error('[QR] Fatal init error:', err);
        _appInitComplete = true; // ← activate even on init failure so real errors surface
        showError(err.message || 'Failed to load. Please refresh and try again.');
    }
});

// ─── Retry reveal timer ───────────────────────────────────────────────────────
// Show the retry button after 30s if we're still on the loading screen
const _RETRY_REVEAL_MS = 30000;
let   _retryRevealTimer = null;

function _startRetryTimer() {
    if (_retryRevealTimer) return;
    _retryRevealTimer = setTimeout(() => {
        // Only reveal if we're still on the loading screen
        const ls = document.getElementById('loading-screen');
        if (ls && ls.style.display !== 'none') showLoadingRetry();
    }, _RETRY_REVEAL_MS);
}
function _cancelRetryTimer() {
    if (_retryRevealTimer) { clearTimeout(_retryRevealTimer); _retryRevealTimer = null; }
}

async function _init() {
    // Start the retry-reveal safety timer immediately
    _startRetryTimer();

    // 1. Init Firebase (includes waiting for auth — C4 fix)
    setLoadingStep('auth', 'active');
    setLoadingStatusText('Authenticating…');
    await initFirebase();
    setLoadingStep('auth', 'done');

    // ── Subscription check: only hard-lock on expired licenses.
    // The customer-facing QR portal never shows renewal warnings —
    // that is an admin concern handled in the admin dashboard.
    let appFeaturesDoc = null;
    try {
        appFeaturesDoc = await db.collection('config').doc('app_features').get();
        if (appFeaturesDoc.exists) {
            const data = appFeaturesDoc.data();
            const subscriptionEndDate = data.subscriptionEndDate;
            if (subscriptionEndDate) {
                const endDate = subscriptionEndDate.toDate();
                if (endDate < new Date()) {
                    // EXPIRED — lock out ordering portal completely
                    const titleEl = document.querySelector('#error-screen .error-title');
                    const msgEl   = document.getElementById('error-message');
                    const tryBtn  = document.querySelector('#error-screen .primary-btn');
                    if (titleEl) titleEl.textContent = 'Access Suspended';
                    if (msgEl)   msgEl.textContent   = 'This restaurant\'s ordering system is temporarily unavailable. Please ask your server for assistance.';
                    if (tryBtn)  tryBtn.style.display = 'none';
                    showScreen('error');
                    return; // stop initialisation completely
                }
                // Subscription still active — no customer-visible action needed
            }
        }
    } catch (err) {
        console.warn('[QR] Could not verify subscription:', err);
    }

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

    setLoadingStep('menu', 'active');
    setLoadingStatusText('Loading your menu…');

    if (!isLocal && branchId) {
        try {
            window.AppState.recipeStockControlEnabled = appFeaturesDoc && appFeaturesDoc.exists &&
                recipeStockControlEnabled(appFeaturesDoc.data() || {});
            
            let menuQuery = db.collection('menu_items').where('branchIds', 'array-contains', branchId);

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
                    items: itemsSnap.docs
                        .map(d => {
                            const data = d.data();
                            const cleanBranchId = branchId.trim();
                            // Manual out-of-stock check
                            let isManual = false;
                            if (data.manualOutOfStockBranches && Array.isArray(data.manualOutOfStockBranches)) {
                                isManual = data.manualOutOfStockBranches.map(id => String(id).trim()).includes(cleanBranchId);
                            } else if ((data.outOfStockOverrideSource || '').toString().trim() === 'manual') {
                                const legacy = data.outOfStockBranches && Array.isArray(data.outOfStockBranches)
                                    ? data.outOfStockBranches.map(id => String(id).trim())
                                    : [];
                                isManual = legacy.includes(cleanBranchId);
                            }
                            // Ingredient-based out-of-stock check (only if tier allows it)
                            let isIngredient = false;
                            if (window.AppState.recipeStockControlEnabled) {
                                const computed = data.computedIngredientOutOfStockBranches && Array.isArray(data.computedIngredientOutOfStockBranches)
                                    ? data.computedIngredientOutOfStockBranches.map(id => String(id).trim())
                                    : [];
                                const dynamic = data.dynamicOutOfStockBranches && Array.isArray(data.dynamicOutOfStockBranches)
                                    ? data.dynamicOutOfStockBranches.map(id => String(id).trim())
                                    : [];
                                isIngredient = computed.includes(cleanBranchId) || dynamic.includes(cleanBranchId);
                            }
                            const isOOS = isManual || isIngredient;
                            return {
                                id: d.id,
                                ...data,
                                isOutOfStock: isOOS,
                                availability: {
                                    isAvailable: !isOOS,
                                    isIngredientOutOfStock: isIngredient,
                                    severity: isOOS ? 'out' : 'ok',
                                    reason: isOOS ? (isManual ? 'Manually marked out of stock' : 'Required ingredients are out of stock') : 'Available'
                                }
                            };
                        })
                        .filter(customerVisibleMenuItem)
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
                setLoadingStep('menu', 'done');
            }
        } catch (err) {
            console.warn("[QR] Optimistic UI load failed. Falling back to server.", err);
        }
    }
    if (!isOptimisticLoadComplete) {
        setLoadingStep('menu', 'done'); // still mark done even on skip
    }

    // 3. Validate QR + create/join session
    setLoadingStep('session', 'active');
    setLoadingStatusText('Opening your table session…');

    // ─── Timeout wrapper for the Cloud Function ─────────────────────────────
    // 35 s covers cold-start + typical execution time. Without this the loading
    // screen can hang indefinitely if the function never responds.
    const QR_VALIDATE_TIMEOUT_MS = 35000;
    function _callWithTimeout(promise, ms) {
        return Promise.race([
            promise,
            new Promise((_, reject) =>
                setTimeout(() => reject(Object.assign(new Error('Request timed out'), { code: 'functions/deadline-exceeded', _isTimeout: true })), ms)
            )
        ]);
    }

    let data;
    try {
        if (isLocal && token === 'dev-token') {
            // Use mock data for dev mode
            data = getMockDevData(tableId, branchId);
        } else {
            const validateFn = functions.httpsCallable('validateQrScan', { timeout: QR_VALIDATE_TIMEOUT_MS });
            const result = await _callWithTimeout(
                validateFn({
                    token,
                    tableId,
                    branchIds: [branchId],
                    rotationKey: window.AppState.params.rotationKey,
                    deviceId: getDeviceId(),
                }),
                QR_VALIDATE_TIMEOUT_MS
            );
            data = result.data;
        }
    } catch (err) {
        _cancelRetryTimer();
        const code = err.code || '';
        if (code === 'functions/permission-denied') {
            showError(window.t('expiredQr'));
        } else if (code === 'functions/not-found') {
            showError(window.t('deactivatedQr'));
        } else if (code === 'functions/failed-precondition') {
            showError(err.message || window.t('restaurantClosed'));
        } else if (code === 'functions/deadline-exceeded' || err._isTimeout ||
                   code === 'functions/unavailable' || code.includes('network')) {
            showError('Connection timed out. Please check your network and tap Try Again.');
        } else {
            showError(window.t('couldNotConnect'));
        }
        return; // stop — error screen is already shown
    } finally {
        // Cancel the retry timer — we got a response (good or bad)
        _cancelRetryTimer();
    }
    setLoadingStep('session', 'done');
    setLoadingStatusText('Almost ready…');

    // 4. Populate state
    window.AppState.session    = { ...data.session, id: data.sessionId };
    window.AppState.menu       = data.menu;
    window.AppState.branchInfo = data.branchInfo;
    window.AppState.recipeStockControlEnabled =
        data.recipeStockControlEnabled === true ||
        data.branchInfo?.recipeStockControlEnabled === true;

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

    // isExpiringSoon notice intentionally omitted from the customer portal.
    // Renewal warnings are admin-only and shown in the admin dashboard.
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
document.getElementById('start-ordering-btn')?.addEventListener('click', async () => {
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
        await updateQrSession('start_ordering', { guestCount: count });
        window.AppState.session.coverCount = count;
        window.AppState.session.status = 'ordering';
    } catch (e) {
        console.warn('Could not update cover count:', e);
        showToast(e?.message || 'Could not start this QR session. Please ask staff for help.', 'warning', 4500);
        btn.disabled = false;
        return;
    } finally {
        btn.disabled = false;
    }
    sessionStorage.setItem('hasStartedOrdering', 'true');
    showScreen('menu');
});

document.getElementById('guest-plus')?.addEventListener('click', () => {
    const el = document.getElementById('guest-count');
    const currentVal = parseInt(el.getAttribute('data-guests') || el.textContent) || 1;
    const newVal = Math.min(20, currentVal + 1);
    el.setAttribute('data-guests', newVal);
    el.textContent = window.tNum(newVal);
});
document.getElementById('guest-minus')?.addEventListener('click', () => {
    const el = document.getElementById('guest-count');
    const currentVal = parseInt(el.getAttribute('data-guests') || el.textContent) || 1;
    const newVal = Math.max(1, currentVal - 1);
    el.setAttribute('data-guests', newVal);
    el.textContent = window.tNum(newVal);
});

// ─── Navigation ───────────────────────────────────────────────────────────────
document.getElementById('view-cart-btn')?.addEventListener('click',  () => showScreen('cart'));
document.getElementById('fcb-view-cart')?.addEventListener('click',  () => showScreen('cart'));
document.getElementById('cart-back-btn')?.addEventListener('click',  () => showScreen('menu'));
document.getElementById('cart-browse-btn')?.addEventListener('click',() => showScreen('menu'));
document.getElementById('checkout-continue-btn')?.addEventListener('click', () => {
    const cart = Array.isArray(window.AppState?.cart) ? window.AppState.cart : [];
    if (cart.length === 0) {
        showToast(window.t('emptyCartWarning'), 'warning');
        return;
    }
    showScreen('checkout');
});
document.getElementById('checkout-back-btn')?.addEventListener('click', () => showScreen('cart'));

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
