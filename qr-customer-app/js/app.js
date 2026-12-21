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
    // Suppress benign resize observer or cross-origin errors
    const msg = String(event.message || '');
    if (msg.includes('ResizeObserver') || (msg === 'Script error.' && !event.filename)) return;
    console.error('[QR] Runtime error:', event.error || event.message);
    if (typeof showToast === 'function') {
        showToast('Refreshed. You can continue ordering.', 'info', 2500);
    }
});

window.addEventListener('unhandledrejection', (event) => {
    // Suppress during init grace period
    if (!_appInitComplete && (Date.now() - _appInitStartMs) < _INIT_GRACE_MS) return;
    // Suppress known benign Firebase/auth promise rejections
    const code = String(event.reason?.code || '');
    const reasonMsg = String(event.reason?.message || event.reason || '');
    if (code.startsWith('auth/') || code === 'failed-precondition' ||
        code === 'unavailable' || code.includes('network-request-failed') ||
        reasonMsg.includes('network') || reasonMsg.includes('offline')) return;
    console.error('[QR] Unhandled async error:', event.reason);
    if (typeof showToast === 'function') {
        showToast('Please try that action once more.', 'info', 2500);
    }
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
    if (screenId === 'checkout') {
        if (cart.length === 0) {
            showToast(window.t('emptyCartWarning'), 'warning');
            screenId = 'cart';
        } else {
            // Validate cart items against local menu availability
            const menuItems = (window.AppState?.menu?.items || []);
            let outOfStockNames = [];
            cart.forEach(cartItem => {
                const menuItem = menuItems.find(item => item.id === (cartItem.itemId || cartItem.id));
                if (!menuItem || menuItem.isOutOfStock || (menuItem.availability && !menuItem.availability.isAvailable)) {
                    const itemName = window.currentLang === 'ar' && cartItem.name_ar ? cartItem.name_ar : cartItem.name;
                    outOfStockNames.push(itemName || 'Item');
                }
            });

            if (outOfStockNames.length > 0) {
                const list = outOfStockNames.join(', ');
                showToast(`${window.t('oosItemWarning') || 'Some items in your cart are currently out of stock:'} ${list}`, 'error', 5000);
                screenId = 'cart';
            }
        }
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
            if (typeof renderCheckoutContactMode === 'function') {
                renderCheckoutContactMode();
            }
        } else if (screenId === 'cart' && typeof updateCartUIImmediate === 'function') {
            updateCartUIImmediate();
        } else if (screenId === 'tracker' && typeof renderTrackerOrders === 'function') {
            renderTrackerOrders();
        }
    }
}

function showError(message, hideTryAgain = false) {
    const el = document.getElementById('error-message');
    if (el) el.textContent = message || 'An unexpected error occurred.';
    const tryBtn = document.querySelector('#error-screen .primary-btn');
    if (tryBtn) tryBtn.style.display = hideTryAgain ? 'none' : 'block';
    showScreen('error');
}

// ─── URL Params ───────────────────────────────────────────────────────────────
function getUrlParams() {
    const params = new URLSearchParams(window.location.search);
    let token = params.get('token');
    let tableId = params.get('t');
    let branchId = params.get('b');
    let rotationKey = params.get('r');
    let sessionId = params.get('session');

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
        sessionId: sessionId,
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

// ─── Menu Cache (localStorage) ────────────────────────────────────────────────
// Caches the full menu + branchInfo in localStorage per branch.
// On repeat scans the menu appears in <50ms before any network request fires.
const _MENU_CACHE_VERSION = 1;
const _MENU_CACHE_TTL_MS  = 5 * 60 * 1000; // 5 minutes (fresh menu availability)

function _menuStorageKey(branchId) {
    return `qr_menu_v${_MENU_CACHE_VERSION}_${branchId}`;
}

function loadMenuFromCache(branchId) {
    try {
        const raw = localStorage.getItem(_menuStorageKey(branchId));
        if (!raw) return null;
        const cached = JSON.parse(raw);
        // S2: Validate full structural integrity of cached object before trusting it
        if (!cached || !cached.ts || !cached.branchInfo) return null;
        if (!cached.menu || !Array.isArray(cached.menu.items) || !Array.isArray(cached.menu.categories)) {
            localStorage.removeItem(_menuStorageKey(branchId));
            return null;
        }
        if (Date.now() - cached.ts > _MENU_CACHE_TTL_MS) {
            localStorage.removeItem(_menuStorageKey(branchId));
            return null;
        }
        return cached;
    } catch (_) {
        return null;
    }
}

function saveMenuToCache(branchId, menu, branchInfo) {
    try {
        localStorage.setItem(_menuStorageKey(branchId), JSON.stringify({
            ts: Date.now(),
            menu,
            branchInfo,
        }));
    } catch (_) {
        // localStorage full or unavailable — ignore, not critical
    }
}

function _applyMenuToUI(menu, branchInfo, tableId, realTableName) {
    window.AppState.menu       = menu;
    window.AppState.branchInfo = branchInfo;
    const name = branchInfo.name || 'Restaurant';
    let displayTable = realTableName || branchInfo.tableName || tableId || '';
    if (window.currentLang === 'ar' && branchInfo.tableName_ar) {
        displayTable = branchInfo.tableName_ar;
    }
    const els = {
        'restaurant-name':      name,
        'menu-restaurant-name': name,
        'table-badge':          window.formatTableName(displayTable),
        'menu-table-name':      window.formatTableName(displayTable),
    };
    Object.entries(els).forEach(([id, val]) => {
        const el = document.getElementById(id);
        if (el) el.textContent = val;
    });
    if (typeof renderCategories === 'function') renderCategories();
    if (typeof renderMenu      === 'function') renderMenu();
    if (typeof updateCartUI    === 'function') updateCartUI();
}

// ─── Session Ready Promise ────────────────────────────────────────────────────
// order.js awaits this before submitting. Set to a resolved Promise after
// validateQrScan succeeds, or a rejecting Promise if validation fails hard.
let _sessionReadyResolve;
window._sessionReadyPromise = new Promise((res) => {
    _sessionReadyResolve = res;
});

// ─── Global App State ─────────────────────────────────────────────────────────
const previousAppState = window.AppState || {};
window.AppState = {
    ...previousAppState,
    session:    previousAppState.session || null,
    menu:       previousAppState.menu || null,
    branchInfo: previousAppState.branchInfo || { currency: 'QAR', name: '', tableName: '' }, // safe defaults (fixes H2)
    cart:       Array.isArray(previousAppState.cart) ? previousAppState.cart : [],
    params:     getUrlParams(),
    customer:   previousAppState.customer || { name: '', phone: '', email: '', marketingConsent: true },
    recipeStockControlEnabled: previousAppState.recipeStockControlEnabled === true,
    hydration: {
        sessionReady: false,
        ordersReady: false,
        ...(previousAppState.hydration || {}),
    },
    contactEditMode: previousAppState.contactEditMode === true,
};

function currentQrOrderIds() {
    const ids = window.AppState?.session?.orderIds;
    return Array.isArray(ids) ? ids.filter(Boolean) : [];
}

function hasExistingQrOrders() {
    return currentQrOrderIds().length > 0;
}

function isQrHydrating() {
    const hydration = window.AppState?.hydration || {};
    if (hydration.sessionReady !== true) return true;
    if (hasExistingQrOrders() && hydration.ordersReady !== true) return true;
    return false;
}

function setQrHydrationState(patch = {}) {
    window.AppState.hydration = {
        sessionReady: false,
        ordersReady: false,
        ...(window.AppState.hydration || {}),
        ...patch,
    };
    if (typeof updateCartUI === 'function') updateCartUI();
    if (typeof renderTrackerOrders === 'function' &&
        typeof getCurrentScreen === 'function' &&
        getCurrentScreen() === 'tracker') {
        renderTrackerOrders();
    }
}

window.currentQrOrderIds = currentQrOrderIds;
window.hasExistingQrOrders = hasExistingQrOrders;
window.isQrHydrating = isQrHydrating;
window.setQrHydrationState = setQrHydrationState;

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

// ─── Session Connecting Banner ────────────────────────────────────────────────
// Shows a subtle non-blocking "Connecting to table…" pill at the top of the
// menu screen while validateQrScan runs in background (cache-hit fast path).
function _showSessionConnecting(show) {
    let banner = document.getElementById('qr-session-connecting-banner');
    if (show) {
        if (!banner) {
            banner = document.createElement('div');
            banner.id = 'qr-session-connecting-banner';
            banner.style.cssText = [
                'position:fixed', 'top:calc(env(safe-area-inset-top,0px) + 10px)',
                'left:50%', 'transform:translateX(-50%)',
                'z-index:9990', 'display:flex', 'align-items:center', 'gap:7px',
                'padding:7px 14px', 'border-radius:20px',
                'background:rgba(0,0,0,0.72)', 'color:#fff', 'backdrop-filter:blur(8px)',
                'font:500 12px/1 system-ui,-apple-system,sans-serif',
                'pointer-events:none', 'white-space:nowrap',
            ].join(';');
            banner.innerHTML = '<span style="width:8px;height:8px;border-radius:50%;background:#4ADE80;display:inline-block;animation:qr-pulse 1.2s infinite"></span> Connecting to table…';
            // Add pulse keyframes if not present
            if (!document.getElementById('qr-pulse-style')) {
                const s = document.createElement('style');
                s.id = 'qr-pulse-style';
                s.textContent = '@keyframes qr-pulse{0%,100%{opacity:1}50%{opacity:0.4}}';
                document.head.appendChild(s);
            }
            document.body.appendChild(banner);
        }
        banner.style.display = 'flex';
    } else {
        if (banner) {
            banner.style.opacity = '0';
            banner.style.transition = 'opacity 0.4s';
            setTimeout(() => { if (banner) banner.remove(); }, 400);
        }
    }
}

// ─── Retry reveal timer ───────────────────────────────────────────────────────
// Show the retry button after 30s if we're still on the loading screen
const _RETRY_REVEAL_MS = 30000;
let   _retryRevealTimer = null;

function _startRetryTimer() {
    if (_retryRevealTimer) return;
    _retryRevealTimer = setTimeout(() => {
        const ls = document.getElementById('loading-screen');
        if (ls && ls.style.display !== 'none') showLoadingRetry();
    }, _RETRY_REVEAL_MS);
}
function _cancelRetryTimer() {
    if (_retryRevealTimer) { clearTimeout(_retryRevealTimer); _retryRevealTimer = null; }
}

// ─── Entry Point ──────────────────────────────────────────────────────────────
document.addEventListener('DOMContentLoaded', async () => {
    try {
        await _init();
        _appInitComplete = true;
    } catch (err) {
        console.error('[QR] Fatal init error:', err);
        _appInitComplete = true;
        showError(err.message || 'Failed to load. Please refresh and try again.');
    }
});
async function _init() {
    if (typeof window.setLanguage === 'function') {
        window.setLanguage(window.currentLang || 'en');
    }
    _startRetryTimer();

    // ── Step 1: Auth (required for Firestore security rules)
    setLoadingStep('auth', 'active');
    setLoadingStatusText('Authenticating…');
    await initFirebase();
    setLoadingStep('auth', 'done');

    // ── Step 2: Subscription check (hard-lock on expired licenses only)
    let appFeaturesDoc = null;
    try {
        appFeaturesDoc = await db.collection('config').doc('app_features').get();
        if (appFeaturesDoc.exists) {
            const data = appFeaturesDoc.data();
            const subscriptionEndDate = data.subscriptionEndDate;
            if (subscriptionEndDate) {
                const endDate = subscriptionEndDate.toDate();
                if (endDate < new Date()) {
                    const titleEl = document.querySelector('#error-screen .error-title');
                    const msgEl   = document.getElementById('error-message');
                    const tryBtn  = document.querySelector('#error-screen .primary-btn');
                    if (titleEl) titleEl.textContent = 'Access Suspended';
                    if (msgEl)   msgEl.textContent   = 'This restaurant\'s ordering system is temporarily unavailable. Please ask your server for assistance.';
                    if (tryBtn)  tryBtn.style.display = 'none';
                    showScreen('error');
                    return;
                }
            }
        }
    } catch (err) {
        console.warn('[QR] Could not verify subscription:', err);
    }

    // ── Step 3: Validate URL params (also resolve legacy /order?session=<id> links)
    let { token, tableId, sessionId } = window.AppState.params;
    let branchIds = Array.isArray(window.AppState.params.branchIds)
        ? window.AppState.params.branchIds : [];
    let branchId = branchIds[0] || '';

    if ((!token || !tableId || !branchId) && sessionId && typeof db !== 'undefined') {
        try {
            const sessSnap = await db.collection('qr_sessions').doc(sessionId).get();
            if (sessSnap.exists) {
                const sess = sessSnap.data() || {};
                const sBranch = (Array.isArray(sess.branchIds) && sess.branchIds[0]) || sess.branchId || '';
                const sTable = sess.tableId || sess.tableNumber || '';
                const sToken = sess.token || sess.qrToken || '';
                if (!branchId && sBranch) { branchId = String(sBranch); branchIds = [branchId]; }
                if (!tableId && sTable) tableId = String(sTable);
                if (!token && sToken) token = String(sToken);
                window.AppState.params = { ...window.AppState.params, token, tableId, branchIds };
            }
        } catch (sessErr) {
            console.warn('[QR] Legacy session link lookup failed:', sessErr);
        }
    }

    const isLocal = window.location.hostname === 'localhost' || window.location.hostname === '127.0.0.1';
    if (isLocal && (!token || !tableId || !branchId)) {
        console.warn('\uD83D\uDEE0\uFE0F Dev Mode: No QR parameters found. Loading with mock data.');
        token = 'dev-token'; tableId = 'Table 1'; branchId = 'dev-branch';
        branchIds = [branchId];
        window.AppState.params = { token, tableId, branchIds };
    } else if (!token || !tableId || !branchId) {
        showError(window.t('invalidQr'), true);
        return;
    }

    // ──────────────────────────────────────────────────────────────────────────
    // FAST PATH: If we have a valid menu cache for this branch, show the menu
    // *immediately* — skip the loading screen entirely and run session validation
    // in the background. This is how Petpooja-style speed is achieved.
    // ──────────────────────────────────────────────────────────────────────────
    const cached = !isLocal ? loadMenuFromCache(branchId) : null;
    let realTableName = tableId;

    if (cached) {
        // Instant render from cache — no loading screen shown at all
        // C5: Wrap in try/catch so a bad cache never propagates a fatal crash through _init()
        try {
            window.AppState.recipeStockControlEnabled =
                appFeaturesDoc?.exists ? recipeStockControlEnabled(appFeaturesDoc.data() || {}) : false;
            _applyMenuToUI(cached.menu, cached.branchInfo, tableId, cached.branchInfo.tableName || tableId);
            realTableName = cached.branchInfo.tableName || tableId;
            showScreen('menu');          // ← customer sees menu NOW
            setLoadingStep('menu', 'done');
            setLoadingStep('session', 'active');
            // Show a subtle non-blocking status bar
            _showSessionConnecting(true);
        } catch (cacheErr) {
            console.warn('[QR] Cached menu render failed, falling back to fresh load:', cacheErr);
            // Evict the bad cache entry so next load is clean
            try { localStorage.removeItem(_menuStorageKey(branchId)); } catch (_) {}
            window.AppState.menu = null;
            setLoadingStep('menu', 'active');
            setLoadingStatusText('Loading your menu\u2026');
        }
    } else {
        // SLOW PATH (first-ever scan): show loading screen while fetching
        setLoadingStep('menu', 'active');
        setLoadingStatusText('Loading your menu\u2026');
    }

    // ── Step 4: Load fresh menu from Firestore (always, even on cache hit)
    // On cache hit this runs in the background and updates the UI silently.
    let freshMenuLoaded = false;
    if (!isLocal && branchId) {
        const menuLoadPromise = (async () => {
            try {
                window.AppState.recipeStockControlEnabled = appFeaturesDoc?.exists
                    ? recipeStockControlEnabled(appFeaturesDoc.data() || {})
                    : false;

                const [branchDoc, categoriesSnap, itemsSnap] = await Promise.all([
                    db.collection('Branch').doc(branchId).get(),
                    // S1: Filter categories by branchId — prevents leaking other branches' menu categories
                    db.collection('menu_categories').where('branchIds', 'array-contains', branchId).get(),
                    db.collection('menu_items').where('branchIds', 'array-contains', branchId).get(),
                ]);

                if (!branchDoc.exists) {
                    // E1: Branch document missing — show a clear error rather than silently stalling
                    console.warn('[QR] Branch document not found:', branchId);
                    if (!cached) showError('This restaurant location could not be found. Please ask staff for assistance.', true);
                    return;
                }
                const bData = branchDoc.data();
                const tablesMap = bData.Tables || bData.tables || {};
                if (tablesMap[tableId] && (tablesMap[tableId].name || tablesMap[tableId].tableName)) {
                    realTableName = tablesMap[tableId].name || tablesMap[tableId].tableName;
                }

                const freshBranchInfo = {
                    name: bData.BranchName || bData.name || 'Restaurant',
                    currency: bData.currency || 'QAR',
                    tableName: realTableName,
                };

                const cleanBranchId = branchId.trim();
                const freshMenu = {
                    categories: categoriesSnap.docs.map(d => ({ id: d.id, ...d.data() })),
                    items: itemsSnap.docs.map(d => {
                        const data = d.data();
                        let isManual = false;
                        if (data.manualOutOfStockBranches && Array.isArray(data.manualOutOfStockBranches)) {
                            isManual = data.manualOutOfStockBranches.map(id => String(id).trim()).includes(cleanBranchId);
                        } else if ((data.outOfStockOverrideSource || '').trim() === 'manual') {
                            const legacy = Array.isArray(data.outOfStockBranches)
                                ? data.outOfStockBranches.map(id => String(id).trim()) : [];
                            isManual = legacy.includes(cleanBranchId);
                        }
                        let isIngredient = false;
                        if (window.AppState.recipeStockControlEnabled) {
                            const computed = Array.isArray(data.computedIngredientOutOfStockBranches)
                                ? data.computedIngredientOutOfStockBranches.map(id => String(id).trim()) : [];
                            const dynamic = Array.isArray(data.dynamicOutOfStockBranches)
                                ? data.dynamicOutOfStockBranches.map(id => String(id).trim()) : [];
                            isIngredient = computed.includes(cleanBranchId) || dynamic.includes(cleanBranchId);
                        }
                        const isOOS = isManual || isIngredient;
                        return {
                            id: d.id, ...data,
                            isOutOfStock: isOOS,
                            availability: {
                                isAvailable: !isOOS,
                                isIngredientOutOfStock: isIngredient,
                                severity: isOOS ? 'out' : 'ok',
                                reason: isOOS ? (isManual ? 'Manually marked out of stock' : 'Required ingredients are out of stock') : 'Available',
                            },
                        };
                    }).filter(customerVisibleMenuItem),
                };

                // Save to cache for next scan
                saveMenuToCache(branchId, freshMenu, freshBranchInfo);

                // Update UI (silently if cache was used; visually for first-time load)
                _applyMenuToUI(freshMenu, freshBranchInfo, tableId, realTableName);
                freshMenuLoaded = true;

                if (!cached) {
                    showScreen('menu'); // ← first-time: show menu now
                    setLoadingStep('menu', 'done');
                    setLoadingStep('session', 'active');
                    _showSessionConnecting(true);
                }
            } catch (err) {
                console.warn('[QR] Fresh menu load failed:', err);
                if (!cached && !freshMenuLoaded) {
                    setLoadingStep('menu', 'done');
                }
            }
        })();

        if (!cached) {
            // SLOW PATH: wait for menu before proceeding (no cache yet)
            await menuLoadPromise;
        }
        // FAST PATH: fire-and-forget — menu updates in background
    } else if (isLocal) {
        setLoadingStep('menu', 'done');
    }

    // ── Step 5: Session validation — runs in BACKGROUND
    // The customer is already browsing the menu. We only block on order placement.
    const QR_VALIDATE_TIMEOUT_MS = 35000;
    function _callWithTimeout(promise, ms) {
        return Promise.race([
            promise,
            new Promise((_, reject) =>
                setTimeout(() => reject(Object.assign(
                    new Error('Request timed out'),
                    { code: 'functions/deadline-exceeded', _isTimeout: true }
                )), ms)
            ),
        ]);
    }

    const _doValidateSession = async () => {
        let data;
        if (isLocal && token === 'dev-token') {
            data = getMockDevData(tableId, branchId);
            // Resolve immediately for dev mode
            _sessionReadyResolve(data);
            _showSessionConnecting(false);
            return data;
        }
        const validateFn = functions.httpsCallable('validateQrScan', { timeout: QR_VALIDATE_TIMEOUT_MS });
        const result = await _callWithTimeout(
            validateFn({
                token, tableId,
                branchIds: [branchId],
                rotationKey: window.AppState.params.rotationKey,
                deviceId: getDeviceId(),
            }),
            QR_VALIDATE_TIMEOUT_MS
        );
        data = result.data;
        return data;
    };

    // Fire validation — don't await it here
    const sessionValidationPromise = _doValidateSession()
        .then(async (data) => {
            _cancelRetryTimer();
            setLoadingStep('session', 'done');

            // Populate session state
            window.AppState.session    = { ...data.session, id: data.sessionId };
            window.AppState.menu       = data.menu || window.AppState.menu;
            window.AppState.branchInfo = data.branchInfo || window.AppState.branchInfo;
            window.AppState.recipeStockControlEnabled =
                data.recipeStockControlEnabled === true ||
                data.branchInfo?.recipeStockControlEnabled === true;

            const initialOrderIds = Array.isArray(data.session.orderIds)
                ? data.session.orderIds.filter(Boolean) : [];
            setQrHydrationState({
                sessionReady: true,
                ordersReady: initialOrderIds.length === 0 || token === 'dev-token',
            });

            // Restore cart from session or local backup (C2 fix: discard backup if orders exist)
            if (data.session.cart && Array.isArray(data.session.cart.items) && data.session.cart.items.length > 0) {
                window.AppState.cart = data.session.cart.items;
                if (typeof updateCartUI === 'function') updateCartUI();
            } else if (initialOrderIds.length > 0) {
                // Orders already placed for this session — discard stale pre-order backup
                try { localStorage.removeItem('qr_cart_backup'); } catch (e) {}
            } else {
                try {
                    const backupRaw = localStorage.getItem('qr_cart_backup');
                    if (backupRaw) {
                        const backup = JSON.parse(backupRaw);
                        const tableMatches = !backup.tableId || backup.tableId === (window.AppState.params?.tableId || '');
                        const isRecentPending = backup.sessionId === 'pending' && tableMatches && (Date.now() - (backup.ts || 0) < 30 * 60 * 1000);
                        const isSameSession = backup.sessionId === data.sessionId && (Date.now() - (backup.ts || 0) < 4 * 3600 * 1000);
                        if (backup && Array.isArray(backup.cart) && backup.cart.length > 0 &&
                            (isSameSession || isRecentPending)) {
                            window.AppState.cart = backup.cart;
                            window.AppState.hasUnsavedCartChanges = true;
                            if (typeof updateCartUI === 'function') updateCartUI();
                            if (typeof debouncedSyncCart === 'function') debouncedSyncCart();
                        }
                    }
                } catch (e) {}
            }

            // Update UI strings from server (authoritative table name)
            const name = data.branchInfo.name || 'Restaurant';
            const displayTableName = data.session.tableName || realTableName || tableId;
            ['restaurant-name', 'menu-restaurant-name'].forEach(id => {
                const el = document.getElementById(id);
                if (el) el.textContent = name;
            });
            ['table-badge', 'menu-table-name'].forEach(id => {
                const el = document.getElementById(id);
                if (el) el.textContent = window.formatTableName(displayTableName);
            });
            hydrateCustomerContactForm(data.session.customer);

            // Hydrate existing orders before listeners
            if (initialOrderIds.length > 0 && token !== 'dev-token') {
                if (typeof hydrateInitialOrders === 'function') {
                    await hydrateInitialOrders(initialOrderIds);
                } else {
                    setQrHydrationState({ ordersReady: true });
                }
            }

            // Start real-time listeners
            if (token !== 'dev-token') startSessionListener(data.sessionId);

            // Render with authoritative server data
            if (typeof renderCategories === 'function') renderCategories();
            if (typeof renderMenu      === 'function') renderMenu();
            if (typeof updateCartUI    === 'function') updateCartUI();

            // ── Redirect based on session state
            const sessionStatus = data.session.status;
            const currentScreen = typeof getCurrentScreen === 'function' ? getCurrentScreen() : '';

            if (sessionStatus === 'closed') {
                showScreen('closed');
            } else if (sessionStatus === 'waiting_payment') {
                if (typeof renderTrackerOrders === 'function') renderTrackerOrders();
                showScreen('tracker');
            } else if (data.session.orderIds && data.session.orderIds.length > 0) {
                if (typeof renderTrackerOrders === 'function') renderTrackerOrders();
                showScreen('tracker');
            } else {
                // Fresh session: silently call start_ordering so status is correct (H2 fix: preserve cover count)
                if (sessionStatus === 'open') {
                    const existingCover = data.session.coverCount || 1;
                    updateQrSession('start_ordering', { guestCount: existingCover })
                        .catch(e => console.warn('[QR] Silent start_ordering failed:', e));
                }
                // Stay on menu — customer is already browsing
                if (currentScreen !== 'menu') showScreen('menu');
            }

            _showSessionConnecting(false);
            // Resolve the promise so order.js can proceed
            _sessionReadyResolve({ success: true, data });
        })
        .catch((err) => {
            _cancelRetryTimer();
            const code = err.code || '';
            let errorMsg;
            let hideTryAgain = false;
            if (code === 'functions/permission-denied') {
                errorMsg = window.t('expiredQr');
                hideTryAgain = true;
            } else if (code === 'functions/not-found') {
                errorMsg = window.t('deactivatedQr');
                hideTryAgain = true;
            } else if (code === 'functions/failed-precondition') {
                errorMsg = err.message || window.t('restaurantClosed');
                hideTryAgain = true;
            } else if (code === 'functions/deadline-exceeded' || err._isTimeout ||
                       code === 'functions/unavailable' || code.includes('network')) {
                errorMsg = 'Connection timed out. Please check your network and tap Try Again.';
            } else {
                errorMsg = window.t('couldNotConnect');
            }

            // If customer hasn't placed an order yet, show the error screen.
            // If they already placed one (trackerscreen), show a toast instead.
            const cur = typeof getCurrentScreen === 'function' ? getCurrentScreen() : '';
            if (cur === 'tracker') {
                if (typeof showToast === 'function') showToast('\u26A0\uFE0F Connection issue. Pull down to retry.', 'warning', 5000);
            } else {
                showError(errorMsg, hideTryAgain);
            }

            _showSessionConnecting(false);
            _sessionReadyResolve({ success: false, error: err });
        });

    // For DEV mode only: immediately fire mock flow
    if (isLocal && token === 'dev-token') {
        await sessionValidationPromise;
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
document.getElementById('start-ordering-btn')?.addEventListener('click', async () => {
    const btn = document.getElementById('start-ordering-btn');
    btn.disabled = true;

    // If the user clicks very fast, the optimistic UI might be showing while the
    // backend session is still being created (cold start). Wait for it silently.
    if (!window.AppState.session || !window.AppState.session.id) {
        const originalText = btn.innerHTML;
        btn.innerHTML = '<span style="opacity:0.7">Connecting to table...</span>';
        let waitMs = 0;
        while ((!window.AppState.session || !window.AppState.session.id) && waitMs < 10000) {
            await new Promise(r => setTimeout(r, 200));
            waitMs += 200;
        }
        if (!window.AppState.session || !window.AppState.session.id) {
            btn.innerHTML = originalText;
            btn.disabled = false;
            if (typeof showToast === 'function') showToast('Connection timed out. Please try refreshing.', 'error');
            return;
        }
        btn.innerHTML = originalText;
    }

    const count = parseInt(document.getElementById('guest-count').getAttribute('data-guests') || '1') || 1;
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
document.getElementById('checkout-continue-btn')?.addEventListener('click', async (e) => {
    const btn = e.currentTarget;
    if (btn.classList.contains('loading')) return;
    btn.classList.add('loading');
    const originalText = btn.innerHTML;
    btn.innerHTML = 'Loading...';

    const cart = Array.isArray(window.AppState?.cart) ? window.AppState.cart : [];
    if (cart.length === 0) {
        showToast(window.t('emptyCartWarning'), 'warning');
        btn.classList.remove('loading');
        btn.innerHTML = originalText;
        return;
    }
    if (typeof refreshMenuAvailability === 'function') {
        await refreshMenuAvailability();
        if (typeof updateCartUI === 'function') updateCartUI();
    }
    
    // Check if any items are out of stock
    const outOfStockItems = cart.filter(item => {
        const menuMatch = window.AppState.menu?.items?.find(m => m.id === (item.itemId || item.id));
        return menuMatch && menuMatch.isOutOfStock;
    });

    if (outOfStockItems.length > 0) {
        showToast(window.t('someItemsOutOfStock') || 'Some items in your cart are no longer available. Please review.', 'error');
        btn.classList.remove('loading');
        btn.innerHTML = originalText;
        return;
    }

    btn.classList.remove('loading');
    btn.innerHTML = originalText;
    showScreen('checkout');
});
document.getElementById('checkout-back-btn')?.addEventListener('click', () => showScreen('cart'));

document.getElementById('order-more-btn')?.addEventListener('click', async () => { // C6: optional chaining
    // Don't clear cart — user may have items in it already
    // Just navigate back to menu so they can browse and add more
    const session = window.AppState.session;

    // If session was waiting_payment (bill requested), cancel it on server
    if (session && session.status === 'waiting_payment') {
        showToast('📋 Bill request cancelled. You can now add more items.', 'info', 3500);
        try {
            await updateQrSession('cancel_bill_request');
            if (window.AppState.session) {
                window.AppState.session.status = 'ordering';
            }
        } catch (e) {
            console.warn('Could not cancel bill request:', e);
        }
    }

    showScreen('menu');
});

document.getElementById('view-orders-btn')?.addEventListener('click', () => { // C7: optional chaining
    renderTrackerOrders();
    showScreen('tracker');
});
