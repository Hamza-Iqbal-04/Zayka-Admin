// js/cart.js — Cart state, UI rendering, Firestore sync
// Production-grade: race-condition-safe, flicker-free, session-aware

// ─── Debounce Helper ──────────────────────────────────────────────────────────
function debounce(fn, ms) {
    let t;
    return (...args) => { clearTimeout(t); t = setTimeout(() => fn(...args), ms); };
}

const debouncedSyncCart = debounce(_doSyncCart, 600);

// ─── Local Cart Version (race condition prevention) ──────────────────────────
// Increments on every LOCAL cart mutation. The session listener uses this to
// avoid overwriting local changes with stale Firestore echoes.
window._localCartVersion = 0;
window._lastSyncedCartVersion = 0;
window._lastRenderedCartJSON = '';
let _pendingCartUIFrame = null;

function calculateCartTotals() {
    let totalItems = 0;
    let totalPrice = 0;

    window.AppState.cart.forEach(item => {
        totalItems += (item.quantity || 0);
        const modTotal = (item.modifiers || []).reduce((s, m) => s + (m.price || 0), 0);
        totalPrice += ((item.price || 0) + modTotal) * (item.quantity || 0);
    });

    return { totalItems, totalPrice };
}

// ─── Batched UI Update (prevents flicker from rapid successive calls) ────────
function updateCartUI() {
    if (_pendingCartUIFrame) return; // Already scheduled
    _pendingCartUIFrame = requestAnimationFrame(_doUpdateCartUI);
}

// Force-immediate version for critical paths (e.g., after order submission)
function updateCartUIImmediate() {
    if (_pendingCartUIFrame) {
        cancelAnimationFrame(_pendingCartUIFrame);
        _pendingCartUIFrame = null;
    }
    _doUpdateCartUI();
}

function _doUpdateCartUI() {
    _pendingCartUIFrame = null;

    const cart     = window.AppState.cart;
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');
    const countEl  = document.getElementById('cart-count');
    const fcb      = document.getElementById('floating-cart');
    const ordBtn   = document.getElementById('view-orders-btn');
    const { totalItems, totalPrice } = calculateCartTotals();

    // Cart badge + floating bar
    if (totalItems > 0) {
        countEl.textContent = totalItems > 99 ? window.tNum('+99') : window.tNum(totalItems);
        countEl.style.display = 'flex';
        countEl.classList.remove('bump');
        void countEl.offsetWidth;
        countEl.classList.add('bump');
        const itemLabel = totalItems === 1 ? window.t('item') : window.t('items');
        document.getElementById('fcb-count').textContent = `${window.tNum(totalItems)} ${itemLabel}`;
        document.getElementById('fcb-total').textContent = `${currency} ${window.tNum(totalPrice.toFixed(2))}`;
        fcb.style.display = 'flex';
    } else {
        countEl.style.display = 'none';
        fcb.style.display     = 'none';
    }

    // Show "View Orders" only when session has past orders
    if (ordBtn) {
        const session   = window.AppState.session;
        const hasOrders = session && session.orderIds && session.orderIds.length > 0;
        ordBtn.style.display = hasOrders ? 'flex' : 'none';
    }

    renderCartScreen(currency, totalPrice);
    renderCheckoutSummary();

    // Sync menu card qty controls if on menu screen
    if (typeof getCurrentScreen === 'function' && getCurrentScreen() === 'menu') {
        if (typeof renderMenu === 'function') {
            renderMenu(document.getElementById('menu-search')?.value || '', true);
        }
    }
}

function renderCartScreen(currency, totalPrice) {
    const container  = document.getElementById('cart-items');
    const emptyState = document.getElementById('cart-empty');
    const footer     = document.getElementById('cart-footer');
    if (!container || !emptyState || !footer) return;

    if (window.AppState.cart.length === 0) {
        container.innerHTML  = '';
        emptyState.style.display = 'flex';
        footer.style.display     = 'none';
        window._lastRenderedCartJSON = '[]';
        return;
    }

    emptyState.style.display = 'none';
    footer.style.display     = 'flex';

    // Only rebuild DOM when cart data actually changed (prevents flicker)
    const cartJSON = JSON.stringify(window.AppState.cart);
    if (cartJSON === window._lastRenderedCartJSON) {
        // Just update the subtotal in case currency/lang changed
        const subtotalEl = document.getElementById('cart-subtotal');
        if (subtotalEl) subtotalEl.textContent = `${currency} ${window.tNum(totalPrice.toFixed(2))}`;
        return;
    }
    window._lastRenderedCartJSON = cartJSON;

    let html = '';
    window.AppState.cart.forEach((item, idx) => {
        const modTotal  = (item.modifiers || []).reduce((s, m) => s + (m.price || 0), 0);
        const itemTotal = ((item.price || 0) + modTotal) * (item.quantity || 0);

        const itemName  = window.currentLang === 'ar' && item.name_ar ? item.name_ar : item.name;
        const safeName  = escapeHtml(itemName || 'Item');
        const safeNotes = escapeHtml(item.specialInstructions || '');
        const safeMods  = (item.modifiers || []).map(m => {
            const mName = window.currentLang === 'ar' && m.name_ar ? m.name_ar : m.name;
            return `+ ${escapeHtml(mName)}`;
        }).join(' · ');

        const modsHtml  = safeMods ? `<div class="cart-item-mods">${safeMods}</div>` : '';
        const notesHtml = safeNotes ? `<div class="cart-item-notes">📝 ${safeNotes}</div>` : '';

        html += `
            <div class="cart-item">
                <div class="cart-item-details">
                    <div class="cart-item-name">${safeName}</div>
                    ${modsHtml}
                    ${notesHtml}
                    <div class="cart-item-price">${currency} ${window.tNum(itemTotal.toFixed(2))}</div>
                </div>
                <div class="cart-item-actions">
                    <div class="qty-control" style="padding:2px;">
                        <button class="qty-btn" style="width:30px;height:30px;font-size:15px;"
                            onclick="updateCartItemQty(${idx}, -1)" aria-label="Decrease">−</button>
                        <span class="qty-value" style="width:28px;font-size:14px;">${window.tNum(item.quantity)}</span>
                        <button class="qty-btn" style="width:30px;height:30px;font-size:15px;"
                            onclick="updateCartItemQty(${idx}, 1)" aria-label="Increase">+</button>
                    </div>
                    <button class="remove-btn" onclick="removeCartItem(${idx})">${window.t('remove') || 'Remove'}</button>
                </div>
            </div>`;
    });

    container.innerHTML = html;
    document.getElementById('cart-subtotal').textContent = `${currency} ${window.tNum(totalPrice.toFixed(2))}`;
}

function renderCheckoutSummary() {
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');
    const { totalItems, totalPrice } = calculateCartTotals();
    const summaryLines = document.getElementById('checkout-summary-lines');
    const subtotalEl = document.getElementById('checkout-subtotal');
    const countEl = document.getElementById('checkout-item-count');
    const tableEl = document.getElementById('checkout-table-name');

    if (countEl) {
        const itemLabel = totalItems === 1 ? window.t('item') : window.t('items');
        countEl.textContent = `${window.tNum(totalItems)} ${itemLabel}`;
    }
    if (tableEl) {
        const session = window.AppState.session || {};
        tableEl.textContent = window.formatTableName(session.tableName || window.AppState.params.tableId || 'Your table');
    }
    if (subtotalEl) {
        subtotalEl.textContent = `${currency} ${window.tNum(totalPrice.toFixed(2))}`;
    }
    if (!summaryLines) return;

    if (window.AppState.cart.length === 0) {
        summaryLines.innerHTML = '<div class="checkout-summary-empty">No items in your order.</div>';
        return;
    }

    summaryLines.innerHTML = window.AppState.cart.map(item => {
        const modTotal = (item.modifiers || []).reduce((s, m) => s + (m.price || 0), 0);
        const itemTotal = ((item.price || 0) + modTotal) * (item.quantity || 0);
        const itemName = window.currentLang === 'ar' && item.name_ar ? item.name_ar : item.name;
        return `
            <div class="checkout-summary-line">
                <span>${window.tNum(item.quantity || 0)}x ${escapeHtml(itemName || 'Item')}</span>
                <strong>${currency} ${window.tNum(itemTotal.toFixed(2))}</strong>
            </div>`;
    }).join('');
}

function updateCartItemQty(index, change) {
    // Session guard
    if (_isSessionClosed()) return;

    const item = window.AppState.cart[index];
    if (!item) return;
    const newQty = (item.quantity || 1) + change;
    if (newQty <= 0) {
        removeCartItem(index);
    } else if (newQty <= 20) {
        item.quantity = newQty;
        syncCart();
    } else {
        showToast(window.t('maxQtyReached') || 'Maximum 20 per item.', 'warning');
    }
}

function removeCartItem(index) {
    window.AppState.cart.splice(index, 1);
    syncCart();
}

// ─── Session Status Guard ─────────────────────────────────────────────────────
function _isSessionClosed() {
    const session = window.AppState.session;
    if (!session) return false;
    const status = String(session.status || '').toLowerCase();
    if (status === 'closed') {
        showToast(window.t('sessionClosed') || 'This session has been closed. Please scan the QR code again.', 'error');
        if (typeof showScreen === 'function') showScreen('closed');
        return true;
    }
    return false;
}

// Helper to persist local cart to localStorage
function persistLocalCart() {
    try {
        const sessionId = window.AppState.session?.id || 'pending';
        const payload = {
            sessionId,
            cart: window.AppState.cart || [],
            ts: Date.now(),
        };
        localStorage.setItem('qr_cart_backup', JSON.stringify(payload));
    } catch (e) {}
}

// Public — called immediately (e.g. after adding item)
function syncCart() {
    window._localCartVersion++;
    window.AppState.hasUnsavedCartChanges = true;
    persistLocalCart();
    updateCartUI();
    if (typeof getCurrentScreen === 'function' &&
        getCurrentScreen() === 'checkout' &&
        window.AppState.cart.length === 0) {
        showScreen('cart');
    }
    debouncedSyncCart();
}

let _cartSyncRetryTimer = null;
let _cartSyncRetryCount = 0;

// Internal — debounced Firestore write (also callable directly for force-sync)
async function _doSyncCart() {
    if (!window.AppState.session?.id) return;
    if (_isSessionClosed()) return;

    const cartOperationId = `cart_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
    window.AppState.pendingCartOperationId = cartOperationId;
    if (typeof rememberOwnCartOperation === 'function') rememberOwnCartOperation(cartOperationId);
    if ((window.AppState.cart || []).length > 0) {
        window.AppState.lastSubmittedCartOperationId = null;
    }

    if (!navigator.onLine) {
        console.warn('[Cart] Offline — sync queued for reconnection');
        showToast('⚠️ Offline — cart changes will sync when connected.', 'warning', 3000);
        return;
    }

    try {
        const result = await updateQrSession('sync_cart', {
            cartItems: window.AppState.cart,
            cartOperationId,
        });
        _cartSyncRetryCount = 0;
        if (window.AppState.session) {
            window.AppState.session.cart = {
                items: window.AppState.cart,
                version: result.cartVersion ?? window.AppState.session.cart?.version ?? 0,
                updatedByDeviceId: result.updatedByDeviceId || getDeviceId(),
                clientOperationId: result.clientOperationId || cartOperationId,
                updatedAt: new Date(),
            };
        }
        window.AppState.lastAcknowledgedCartOperationId =
            result.clientOperationId || cartOperationId;
        if (typeof rememberOwnCartOperation === 'function') {
            rememberOwnCartOperation(result.clientOperationId || cartOperationId);
        }
        window.AppState.hasUnsavedCartChanges = false;
        window._lastSyncedCartVersion = window._localCartVersion;
        persistLocalCart();

        // Keep pendingCartOperationId set for 5s post-sync to safely recognize listener echo
        setTimeout(() => {
            if (window.AppState.pendingCartOperationId === cartOperationId) {
                window.AppState.pendingCartOperationId = null;
            }
        }, 5000);

        return result;
    } catch (err) {
        console.error('Failed to sync cart to Firestore:', err);
        setTimeout(() => {
            if (window.AppState.pendingCartOperationId === cartOperationId) {
                window.AppState.pendingCartOperationId = null;
            }
        }, 3000);

        if (err.code === 'not-found' || err.code === 'permission-denied') {
            showToast(window.t('expiredQr'), 'error');
        } else if (err.code === 'failed-precondition') {
            // Session closed on server
            showToast(window.t('sessionClosed') || 'Session closed. Please scan QR again.', 'error');
            if (typeof showScreen === 'function') showScreen('closed');
        } else {
            showToast('⚠️ Cart not saved yet — please stay connected.', 'warning', 3000);
            // Retry logic for transient failures (max 3 retries)
            if (_cartSyncRetryCount < 3) {
                _cartSyncRetryCount++;
                clearTimeout(_cartSyncRetryTimer);
                _cartSyncRetryTimer = setTimeout(() => {
                    if (window.AppState.hasUnsavedCartChanges) {
                        console.log(`[Cart] Retrying cart sync (attempt ${_cartSyncRetryCount})...`);
                        _doSyncCart();
                    }
                }, 3000 * _cartSyncRetryCount);
            }
        }
    }
}

// Automatically flush pending cart sync when device reconnects
window.addEventListener('online', () => {
    if (window.AppState.hasUnsavedCartChanges && window.AppState.session?.id) {
        console.log('[Cart] Connection restored — flushing queued cart sync...');
        _doSyncCart();
    }
});
