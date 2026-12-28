// js/app.js — Main controller: screen navigation, URL parsing, init
// Robust: better screen routing, session expiry handling, visibility listener

const isLocal = window.location.hostname === 'localhost' || window.location.hostname === '127.0.0.1';

// ─── Init Error Guard ────────────────────────────────────────────────────────
let _appInitComplete = false;
const _appInitStartMs = Date.now();
const _INIT_GRACE_MS = 10000;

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
        const iconSpan = document.createElement('span');
        iconSpan.style.fontSize = '18px';
        iconSpan.textContent = '\u21BB';
        const textSpan = document.createElement('span');
        textSpan.id = 'qr-runtime-recovery-text';
        textSpan.style.flex = '1';
        banner.appendChild(iconSpan);
        banner.appendChild(textSpan);
        document.body.appendChild(banner);
    }
    const textSpan = document.getElementById('qr-runtime-recovery-text');
    if (textSpan) textSpan.textContent = String(message || '');
    banner.style.display = 'flex';
    setTimeout(() => {
        if (banner) banner.style.display = 'none';
    }, 6500);
}

window.addEventListener('error', (event) => {
    if (!_appInitComplete && (Date.now() - _appInitStartMs) < _INIT_GRACE_MS) return;
    if (_isExternalErrorSource(event)) return;
    const msg = String(event.message || '');
    if (msg.includes('ResizeObserver') || (msg === 'Script error.' && !event.filename)) return;
    console.error('[QR] Runtime error:', event.error || event.message);
    if (typeof showToast === 'function') {
        showToast(window.t('actionRetryToast'), 'info', 2500);
    }
});

window.addEventListener('unhandledrejection', (event) => {
    if (!_appInitComplete && (Date.now() - _appInitStartMs) < _INIT_GRACE_MS) return;
    const code = String(event.reason?.code || '');
    const reasonMsg = String(event.reason?.message || event.reason || '');
    if (code.startsWith('auth/') || code === 'failed-precondition' ||
        code === 'unavailable' || code.includes('network-request-failed') ||
        reasonMsg.includes('network') || reasonMsg.includes('offline')) return;
    console.error('[QR] Unhandled async error:', event.reason);
    if (typeof showToast === 'function') {
        showToast(window.t('actionRetryToast'), 'info', 2500);
    }
});

// ─── Loading Step Indicator ───────────────────────────────────────────────────
function setLoadingStep(stepId, state) {
    const el = document.getElementById(`lstep-${stepId}`);
    if (!el) return;
    el.classList.remove('loading-step-active', 'loading-step-done');
    if (state === 'active') el.classList.add('loading-step-active');
    if (state === 'done') el.classList.add('loading-step-done');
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
    const note = document.getElementById('loading-timeout-note');
    if (retryBtn) retryBtn.style.display = 'flex';
    if (note) note.style.display = 'block';
    setLoadingStatusText(window.t('connectionTakingLong'));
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
            const menuItems = (window.AppState?.menu?.items || []);
            const outOfStockNames = [];
            cart.forEach(cartItem => {
                const menuItem = menuItems.find(item => item.id === (cartItem.itemId || cartItem.id));
                if (!menuItem || menuItem.isOutOfStock || (menuItem.availability && !menuItem.availability.isAvailable)) {
                    const itemName = window.currentLang === 'ar' && cartItem.name_ar ? cartItem.name_ar : cartItem.name;
                    outOfStockNames.push(itemName || 'Item');
                }
            });

            if (outOfStockNames.length > 0) {
                const list = outOfStockNames.join(', ');
                showToast(`${window.t('oosItemWarning')} ${list}`, 'error', 5000);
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
        target.scrollTop = 0;
        if (screenId === 'checkout') {
            if (typeof renderCheckoutSummary === 'function') renderCheckoutSummary();
            if (typeof renderCheckoutContactMode === 'function') renderCheckoutContactMode();
        } else if (screenId === 'cart' && typeof updateCartUIImmediate === 'function') {
            updateCartUIImmediate();
        } else if (screenId === 'tracker') {
            if (typeof window.restoreServiceCooldowns === 'function') window.restoreServiceCooldowns();
            if (typeof renderTrackerOrders === 'function') renderTrackerOrders();
        }
    }
}

function showError(message, hideTryAgain = false) {
    const el = document.getElementById('error-message');
    if (el) el.textContent = message || window.t('errorDefaultMsg');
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
    const rotationKey = params.get('r');
    const sessionId = params.get('session');

    const path = window.location.pathname;
    const pathSegments = path.split('/').filter(s => s.trim().length > 0);
    if (pathSegments.length >= 3 && pathSegments[0] === 'scan') {
        branchId = window.safeDecode(pathSegments[1]);
        tableId = window.safeDecode(pathSegments[2]);
    }

    return {
        token,
        tableId,
        branchIds: branchId ? [branchId] : [],
        rotationKey,
        sessionId,
    };
}

// ─── Device ID (persistent per-browser) ──────────────────────────────────────
function getDeviceId() {
    let id = window.safeGetStorage('local', 'qr_device_id');
    if (!id) {
        const randomId = (globalThis.crypto?.randomUUID?.()) ||
            (Math.random().toString(36).slice(2, 11) + Date.now().toString(36));
        id = `dev_${randomId}`;
        window.safeSetStorage('local', 'qr_device_id', id);
    }
    return id;
}

// ─── Menu Cache (localStorage) ────────────────────────────────────────────────
const _MENU_CACHE_VERSION = 1;
const _MENU_CACHE_TTL_MS = 5 * 60 * 1000;

function _menuStorageKey(branchId) {
    return `qr_menu_v${_MENU_CACHE_VERSION}_${branchId}`;
}

function loadMenuFromCache(branchId) {
    try {
        const raw = window.safeGetStorage('local', _menuStorageKey(branchId));
        if (!raw) return null;
        const cached = JSON.parse(raw);
        if (!cached || !cached.ts || !cached.branchInfo) return null;
        if (!cached.menu || !Array.isArray(cached.menu.items) || !Array.isArray(cached.menu.categories)) {
            window.safeRemoveStorage('local', _menuStorageKey(branchId));
            return null;
        }
        if (Date.now() - cached.ts > _MENU_CACHE_TTL_MS) {
            window.safeRemoveStorage('local', _menuStorageKey(branchId));
            return null;
        }
        return cached;
    } catch (_) {
        return null;
    }
}

function saveMenuToCache(branchId, menu, branchInfo) {
    window.safeSetStorage('local', _menuStorageKey(branchId), JSON.stringify({
        ts: Date.now(),
        menu,
        branchInfo,
    }));
}

function _applyMenuToUI(menu, branchInfo, tableId, realTableName) {
    window.AppState.menu = menu;
    window.AppState.branchInfo = branchInfo;
    const name = branchInfo.name || 'Restaurant';
    const els = {
        'restaurant-name': name,
        'menu-restaurant-name': name,
    };
    Object.entries(els).forEach(([id, val]) => {
        const el = document.getElementById(id);
        if (el) el.textContent = val;
    });
    window.updateDisplayedTableName(realTableName || branchInfo.tableName || tableId || '');
    if (typeof renderCategories === 'function') renderCategories();
    if (typeof renderMenu === 'function') renderMenu();
    if (typeof updateCartUI === 'function') updateCartUI();
}

// ─── Session Ready Promise ────────────────────────────────────────────────────
let _sessionReadyResolve;
window._sessionReadyPromise = new Promise((res) => {
    _sessionReadyResolve = res;
});

// ─── Global App State ─────────────────────────────────────────────────────────
const previousAppState = window.AppState || {};
window.AppState = {
    ...previousAppState,
    session: previousAppState.session || null,
    menu: previousAppState.menu || null,
    branchInfo: previousAppState.branchInfo || { currency: 'QAR', name: '', tableName: '' },
    cart: Array.isArray(previousAppState.cart) ? previousAppState.cart : [],
    params: getUrlParams(),
    customer: previousAppState.customer || { name: '', phone: '', email: '', marketingConsent: true },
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
    if (!item || item.isActive === false || item.isAvailable === false) return false;
    const branchId = String(window.AppState?.branchId || '').trim();
    if (branchId && item.channelAvailabilityByBranch && typeof item.channelAvailabilityByBranch === 'object') {
        const branchAvail = item.channelAvailabilityByBranch[branchId];
        if (branchAvail && branchAvail.web === false) return false;
    }
    if (item.channelAvailability && item.channelAvailability.web === false) return false;
    return true;
}

// ─── Session Connecting Banner ────────────────────────────────────────────────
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
            const dot = document.createElement('span');
            dot.style.cssText = 'width:8px;height:8px;border-radius:50%;background:#4ADE80;display:inline-block;animation:qr-pulse 1.2s infinite';
            const label = document.createElement('span');
            label.textContent = window.t('connectingToTable');
            banner.appendChild(dot);
            banner.appendChild(label);
            if (!document.getElementById('qr-pulse-style')) {
                const s = document.createElement('style');
                s.id = 'qr-pulse-style';
                s.textContent = '@keyframes qr-pulse{0%,100%{opacity:1}50%{opacity:0.4}}';
                document.head.appendChild(s);
            }
            document.body.appendChild(banner);
        }
        banner.style.display = 'flex';
    } else if (banner) {
        banner.style.opacity = '0';
        banner.style.transition = 'opacity 0.4s';
        setTimeout(() => { if (banner) banner.remove(); }, 400);
    }
}

// ─── Retry reveal timer ───────────────────────────────────────────────────────
const _RETRY_REVEAL_MS = 30000;
let _retryRevealTimer = null;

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

// ─── Bind Static Header/Dialog Buttons (No inline onclick) ────────────────────
document.addEventListener('DOMContentLoaded', () => {
    document.getElementById('loading-retry-btn')?.addEventListener('click', () => window.location.reload());
    document.getElementById('error-retry-btn')?.addEventListener('click', () => window.location.reload());
    document.getElementById('reorder-btn')?.addEventListener('click', () => {
        if (typeof window.reorderPreviousItems === 'function') window.reorderPreviousItems();
    });
    document.querySelectorAll('.theme-toggle').forEach(btn => {
        btn.addEventListener('click', () => {
            if (typeof toggleTheme === 'function') toggleTheme();
        });
    });
    document.querySelectorAll('.lang-toggle-btn').forEach(btn => {
        btn.addEventListener('click', () => {
            window.setLanguage(window.currentLang === 'en' ? 'ar' : 'en');
        });
    });
});

// ─── Entry Point ──────────────────────────────────────────────────────────────
document.addEventListener('DOMContentLoaded', async () => {
    try {
        await _init();
        _appInitComplete = true;
    } catch (err) {
        console.error('[QR] Fatal init error:', err);
        _appInitComplete = true;
        showError(err.message || window.t('couldNotConnect'));
    }
});

async function _init() {
    if (typeof window.setLanguage === 'function') {
        window.setLanguage(window.currentLang || 'en');
    }
    _startRetryTimer();

    // ── Step 1: Auth
    setLoadingStep('auth', 'active');
    setLoadingStatusText(window.t('authenticating'));
    await initFirebase();
    setLoadingStep('auth', 'done');

    // ── Step 2: Subscription check
    let appFeaturesDoc = null;
    try {
        appFeaturesDoc = await db.collection('config').doc('app_features').get();
        if (appFeaturesDoc.exists) {
            const data = appFeaturesDoc.data();
            const subscriptionEndDate = data.subscriptionEndDate;
            if (subscriptionEndDate) {
                const endDate = subscriptionEndDate.toDate();
                if (endDate < new Date()) {
                    const titleEl = document.getElementById('error-title');
                    const msgEl = document.getElementById('error-message');
                    const tryBtn = document.querySelector('#error-screen .primary-btn');
                    if (titleEl) titleEl.textContent = window.t('accessSuspendedTitle');
                    if (msgEl) msgEl.textContent = window.t('accessSuspendedMsg');
                    if (tryBtn) tryBtn.style.display = 'none';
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

    // Local dev mock shortcut
    if (isLocal && token === 'dev-token') {
        const mock = getMockDevData(tableId || 'Table 1', branchId || 'dev-branch');
        window.AppState.session = { ...mock.session, id: mock.sessionId };
        _applyMenuToUI(mock.menu, mock.branchInfo, tableId || 'Table 1', mock.branchInfo.tableName);
        setQrHydrationState({ sessionReady: true, ordersReady: true });
        _cancelRetryTimer();
        showScreen(window.safeGetStorage('session', 'hasStartedOrdering') ? 'menu' : 'landing');
        _sessionReadyResolve({ success: true, data: mock });
        return;
    }

    if (!token || !tableId || !branchId) {
        showError(window.t('invalidQr'), true);
        return;
    }

    // FAST PATH: valid menu cache
    const cached = !isLocal ? loadMenuFromCache(branchId) : null;
    let realTableName = tableId;

    if (cached) {
        try {
            window.AppState.recipeStockControlEnabled =
                appFeaturesDoc?.exists ? recipeStockControlEnabled(appFeaturesDoc.data() || {}) : false;
            _applyMenuToUI(cached.menu, cached.branchInfo, tableId, cached.branchInfo.tableName || tableId);
            realTableName = cached.branchInfo.tableName || tableId;
            showScreen('menu');
            setLoadingStep('menu', 'done');
            setLoadingStep('session', 'active');
            _showSessionConnecting(true);
        } catch (cacheErr) {
            console.warn('[QR] Cached menu render failed, falling back to fresh load:', cacheErr);
            window.safeRemoveStorage('local', _menuStorageKey(branchId));
            window.AppState.menu = null;
            setLoadingStep('menu', 'active');
            setLoadingStatusText(window.t('loadingMenu'));
        }
    } else {
        setLoadingStep('menu', 'active');
        setLoadingStatusText(window.t('loadingMenu'));
    }

    // ── Step 4: Load fresh menu from Firestore
    let freshMenuLoaded = false;
    if (!isLocal && branchId) {
        const menuLoadPromise = (async () => {
            try {
                window.AppState.recipeStockControlEnabled = appFeaturesDoc?.exists
                    ? recipeStockControlEnabled(appFeaturesDoc.data() || {})
                    : false;

                const [branchDoc, categoriesSnap, itemsSnap] = await Promise.all([
                    db.collection('Branch').doc(branchId).get(),
                    db.collection('menu_categories').where('branchIds', 'array-contains', branchId).get(),
                    db.collection('menu_items').where('branchIds', 'array-contains', branchId).get(),
                ]);

                if (!branchDoc.exists) {
                    console.warn('[QR] Branch document not found:', branchId);
                    if (!cached) showError(window.t('branchNotFound'), true);
                    return;
                }
                const bData = branchDoc.data() || {};
                const tablesMap = bData.Tables || bData.tables || {};
                if (tablesMap[tableId] && (tablesMap[tableId].name || tablesMap[tableId].tableName)) {
                    realTableName = tablesMap[tableId].name || tablesMap[tableId].tableName;
                }

                const freshBranchInfo = {
                    name: bData.BranchName || bData.name || 'Restaurant',
                    currency: bData.currency || 'QAR',
                    tableName: realTableName,
                    taxPercent: bData.taxPercent,
                    taxRate: bData.taxRate,
                    vatRate: bData.vatRate,
                    vatPercent: bData.vatPercent,
                    serviceChargePercent: bData.serviceChargePercent,
                    serviceChargeRate: bData.serviceChargeRate,
                    serviceCharge: bData.serviceCharge,
                };

                const cleanBranchId = branchId.trim();
                const freshMenu = {
                    categories: categoriesSnap.docs.map(d => ({ id: d.id, ...d.data() })),
                    items: itemsSnap.docs.map(d => {
                        const data = d.data();
                        let isManual = false;
                        if (data.manualOutOfStockBranches && Array.isArray(data.manualOutOfStockBranches)) {
                            isManual = data.manualOutOfStockBranches.map(id => String(id).trim()).includes(cleanBranchId);
                        } else if (String(data.outOfStockOverrideSource || '').trim() === 'manual') {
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

                saveMenuToCache(branchId, freshMenu, freshBranchInfo);
                _applyMenuToUI(freshMenu, freshBranchInfo, tableId, realTableName);
                freshMenuLoaded = true;

                if (!cached) {
                    showScreen('menu');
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
            await menuLoadPromise;
        }
    } else if (isLocal) {
        setLoadingStep('menu', 'done');
    }

    // ── Step 5: Session validation — runs in BACKGROUND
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
        return result.data;
    };

    _doValidateSession()
        .then(async (data) => {
            _cancelRetryTimer();
            setLoadingStep('session', 'done');

            window.AppState.session = { ...data.session, id: data.sessionId };
            window.AppState.menu = data.menu || window.AppState.menu;
            window.AppState.branchInfo = {
                ...(window.AppState.branchInfo || {}),
                ...(data.branchInfo || {}),
            };
            window.AppState.recipeStockControlEnabled =
                data.recipeStockControlEnabled === true ||
                data.branchInfo?.recipeStockControlEnabled === true;

            const initialOrderIds = Array.isArray(data.session.orderIds)
                ? data.session.orderIds.filter(Boolean) : [];
            setQrHydrationState({
                sessionReady: true,
                ordersReady: initialOrderIds.length === 0 || token === 'dev-token',
            });

            // Restore cart from session or local backup
            if (data.session.cart && Array.isArray(data.session.cart.items) && data.session.cart.items.length > 0) {
                window.AppState.cart = data.session.cart.items;
                if (typeof persistLocalCart === 'function') persistLocalCart();
                if (typeof updateCartUI === 'function') updateCartUI();
            } else if (initialOrderIds.length > 0) {
                window.safeRemoveStorage('local', 'qr_cart_backup');
            } else {
                try {
                    const backupRaw = window.safeGetStorage('local', 'qr_cart_backup');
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
                } catch (_) {}
            }

            const name = window.AppState.branchInfo.name || 'Restaurant';
            const displayTableName = data.session.tableName || realTableName || tableId;
            ['restaurant-name', 'menu-restaurant-name'].forEach(id => {
                const el = document.getElementById(id);
                if (el) el.textContent = name;
            });
            window.updateDisplayedTableName(displayTableName);
            hydrateCustomerContactForm(data.session.customer);

            if (initialOrderIds.length > 0 && token !== 'dev-token') {
                if (typeof hydrateInitialOrders === 'function') {
                    await hydrateInitialOrders(initialOrderIds);
                } else {
                    setQrHydrationState({ ordersReady: true });
                }
            }

            if (token !== 'dev-token') startSessionListener(data.sessionId);

            if (typeof window.restoreServiceCooldowns === 'function') {
                window.restoreServiceCooldowns();
            }

            if (typeof renderCategories === 'function') renderCategories();
            if (typeof renderMenu === 'function') renderMenu();
            if (typeof updateCartUI === 'function') updateCartUI();

            // ── Redirect based on session state
            const sessionStatus = data.session.status;
            const currentScreen = typeof getCurrentScreen === 'function' ? getCurrentScreen() : '';
            const hasStarted = window.safeGetStorage('session', 'hasStartedOrdering') === 'true';

            if (sessionStatus === 'closed') {
                showScreen('closed');
            } else if (sessionStatus === 'waiting_payment') {
                if (typeof renderTrackerOrders === 'function') renderTrackerOrders();
                showScreen('tracker');
            } else if (initialOrderIds.length > 0) {
                if (typeof renderTrackerOrders === 'function') renderTrackerOrders();
                showScreen('tracker');
            } else if (sessionStatus === 'open' && !hasStarted && (window.AppState.cart || []).length === 0) {
                showScreen('landing');
            } else {
                if (sessionStatus === 'open') {
                    const existingCover = data.session.coverCount || 1;
                    updateQrSession('start_ordering', { guestCount: existingCover })
                        .catch(e => console.warn('[QR] Silent start_ordering failed:', e));
                }
                if (currentScreen !== 'menu' && currentScreen !== 'cart' && currentScreen !== 'checkout') {
                    showScreen('menu');
                }
            }

            _showSessionConnecting(false);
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
                errorMsg = window.t('connectionTimedOut');
            } else {
                errorMsg = window.t('couldNotConnect');
            }

            const cur = typeof getCurrentScreen === 'function' ? getCurrentScreen() : '';
            if (cur === 'tracker') {
                if (typeof showToast === 'function') showToast(window.t('connectionIssuePullRetry'), 'warning', 5000);
            } else {
                showError(errorMsg, hideTryAgain);
            }

            _showSessionConnecting(false);
            _sessionReadyResolve({ success: false, error: err });
        });
}

function storedCustomerContact() {
    try {
        const raw = window.safeGetStorage('local', 'qr_customer_contact');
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
    window.safeSetStorage('local', 'qr_customer_contact', JSON.stringify(clean));
}

function getMockDevData(tableId, branchId) {
    return {
        sessionId: 'dev-session-123',
        branchInfo: {
            name: 'Qore Restaurant (Dev)',
            currency: 'QAR',
            tableName: tableId,
        },
        session: {
            status: 'open',
            tableName: tableId,
            orderIds: [],
        },
        menu: {
            categories: [
                { id: 'cat1', name: 'Main Course', sortOrder: 1 },
                { id: 'cat2', name: 'Beverages', sortOrder: 2 },
            ],
            items: [
                { id: 'item1', name: 'Classic Burger', price: 45.00, categoryId: 'cat1', description: 'Juicy beef patty with cheese and lettuce', isNonVeg: true, tags: 'Spicy' },
                { id: 'item2', name: 'Fresh Lime Soda', price: 15.00, categoryId: 'cat2', description: 'Refreshing lime and soda water', isVeg: true, tags: ['Healthy'] },
            ],
        },
    };
}

// ─── Landing ──────────────────────────────────────────────────────────────────
document.getElementById('start-ordering-btn')?.addEventListener('click', async () => {
    const btn = document.getElementById('start-ordering-btn');
    btn.disabled = true;

    if (!window.AppState.session || !window.AppState.session.id) {
        const originalHtml = btn.innerHTML;
        btn.textContent = window.t('connectingToTable');
        let waitMs = 0;
        while ((!window.AppState.session || !window.AppState.session.id) && waitMs < 10000) {
            await new Promise(r => setTimeout(r, 200));
            waitMs += 200;
        }
        if (!window.AppState.session || !window.AppState.session.id) {
            btn.innerHTML = originalHtml;
            btn.disabled = false;
            if (typeof showToast === 'function') showToast(window.t('connectionTimedOut'), 'error');
            return;
        }
        btn.innerHTML = originalHtml;
    }

    const count = parseInt(document.getElementById('guest-count')?.getAttribute('data-guests') || '1', 10) || 1;
    try {
        await updateQrSession('start_ordering', { guestCount: count });
        window.AppState.session.coverCount = count;
        window.AppState.session.status = 'ordering';
    } catch (e) {
        console.warn('Could not update cover count:', e);
        if (!isLocal || window.AppState.params.token !== 'dev-token') {
            showToast(e?.message || window.t('couldNotStartSession'), 'warning', 4500);
            btn.disabled = false;
            return;
        }
    } finally {
        btn.disabled = false;
    }
    window.safeSetStorage('session', 'hasStartedOrdering', 'true');
    showScreen('menu');
});

document.getElementById('guest-plus')?.addEventListener('click', () => {
    const el = document.getElementById('guest-count');
    if (!el) return;
    const currentVal = parseInt(el.getAttribute('data-guests') || el.textContent, 10) || 1;
    const newVal = Math.min(20, currentVal + 1);
    el.setAttribute('data-guests', newVal);
    el.textContent = window.tNum(newVal);
});
document.getElementById('guest-minus')?.addEventListener('click', () => {
    const el = document.getElementById('guest-count');
    if (!el) return;
    const currentVal = parseInt(el.getAttribute('data-guests') || el.textContent, 10) || 1;
    const newVal = Math.max(1, currentVal - 1);
    el.setAttribute('data-guests', newVal);
    el.textContent = window.tNum(newVal);
});

// ─── Navigation ───────────────────────────────────────────────────────────────
document.getElementById('view-cart-btn')?.addEventListener('click', () => showScreen('cart'));
document.getElementById('fcb-view-cart')?.addEventListener('click', () => showScreen('cart'));
document.getElementById('cart-back-btn')?.addEventListener('click', () => showScreen('menu'));
document.getElementById('cart-browse-btn')?.addEventListener('click', () => showScreen('menu'));
document.getElementById('checkout-continue-btn')?.addEventListener('click', async (e) => {
    const btn = e.currentTarget;
    if (btn.classList.contains('loading')) return;
    btn.classList.add('loading');
    const originalText = btn.textContent;
    btn.textContent = window.t('loadingShort');

    const cart = Array.isArray(window.AppState?.cart) ? window.AppState.cart : [];
    if (cart.length === 0) {
        showToast(window.t('emptyCartWarning'), 'warning');
        btn.classList.remove('loading');
        btn.textContent = originalText;
        return;
    }
    if (!isLocal && typeof refreshMenuAvailability === 'function') {
        await refreshMenuAvailability();
        if (typeof updateCartUI === 'function') updateCartUI();
    }

    const outOfStockItems = cart.filter(item => {
        const menuMatch = window.AppState.menu?.items?.find(m => m.id === (item.itemId || item.id));
        return menuMatch && menuMatch.isOutOfStock;
    });

    if (outOfStockItems.length > 0) {
        showToast(window.t('someItemsOutOfStock'), 'error');
        btn.classList.remove('loading');
        btn.textContent = originalText;
        return;
    }

    btn.classList.remove('loading');
    btn.textContent = originalText;
    showScreen('checkout');
});
document.getElementById('checkout-back-btn')?.addEventListener('click', () => showScreen('cart'));

document.getElementById('order-more-btn')?.addEventListener('click', async () => {
    const session = window.AppState.session;
    if (session && session.status === 'waiting_payment') {
        showToast(window.t('billRequestCancelledMoreItems'), 'info', 3500);
        try {
            await updateQrSession('cancel_bill_request');
            if (window.AppState.session) {
                window.AppState.session.status = 'ordering';
            }
            if (typeof updateBillRequestedUI === 'function') updateBillRequestedUI(false);
        } catch (e) {
            console.warn('Could not cancel bill request:', e);
        }
    }
    showScreen('menu');
});

document.getElementById('view-orders-btn')?.addEventListener('click', () => {
    if (typeof renderTrackerOrders === 'function') renderTrackerOrders();
    showScreen('tracker');
});
