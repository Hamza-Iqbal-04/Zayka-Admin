// js/cart.js — Cart state, UI rendering, Firestore sync
// Production-grade: race-condition-safe, flicker-free, session-aware

// ─── Debounce Helper ──────────────────────────────────────────────────────────
function debounce(fn, ms) {
    let t;
    return (...args) => { clearTimeout(t); t = setTimeout(() => fn(...args), ms); };
}

const debouncedSyncCart = debounce(_doSyncCart, 600);

// ─── Local Cart Version (race condition prevention) ──────────────────────────
window._localCartVersion = 0;
window._lastSyncedCartVersion = 0;
window._lastRenderedCartJSON = '';
let _pendingCartUIFrame = null;

function calculateCartTotals() {
    let totalItems = 0;
    let totalPrice = 0;

    (window.AppState.cart || []).forEach(item => {
        totalItems += (item.quantity || 0);
        const modTotal = (item.modifiers || []).reduce((s, m) => s + Number(m.price || 0), 0);
        totalPrice += (window.effectiveItemPrice(item) + modTotal) * (item.quantity || 0);
    });

    return { totalItems, totalPrice };
}

function renderChargesBreakdownHtml(breakdown, currency, includeTotalRow) {
    if (!breakdown || (breakdown.serviceAmount <= 0 && breakdown.taxAmount <= 0)) {
        return '';
    }
    const esc = window.escapeHtml;
    let html = '';
    if (breakdown.serviceAmount > 0) {
        const pct = Math.round(breakdown.serviceRate * 10000) / 100;
        html += `
            <div class="summary-row-sub">
                <span>${esc(window.t('serviceChargeLabel'))} (${window.tNum(pct)}%)</span>
                <span>${currency} ${window.tNum(breakdown.serviceAmount.toFixed(2))}</span>
            </div>`;
    }
    if (breakdown.taxAmount > 0) {
        const pct = Math.round(breakdown.taxRate * 10000) / 100;
        html += `
            <div class="summary-row-sub">
                <span>${esc(window.t('taxLabel'))} (${window.tNum(pct)}%)</span>
                <span>${currency} ${window.tNum(breakdown.taxAmount.toFixed(2))}</span>
            </div>`;
    }
    if (includeTotalRow) {
        html += `
            <div class="summary-row-total">
                <span>${esc(window.t('total'))}</span>
                <span>${currency} ${window.tNum(breakdown.grandTotal.toFixed(2))}</span>
            </div>`;
    }
    return html;
}

// ─── Immediate & Responsive UI Update ────────────────────────────────────────
function updateCartUI() {
    _doUpdateCartUI();
}

function updateCartUIImmediate() {
    if (_pendingCartUIFrame) {
        cancelAnimationFrame(_pendingCartUIFrame);
        _pendingCartUIFrame = null;
    }
    _doUpdateCartUI();
}

function _doUpdateCartUI() {
    _pendingCartUIFrame = null;

    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');
    const countEl  = document.getElementById('cart-count');
    const fcb      = document.getElementById('floating-cart');
    const fcbCount = document.getElementById('fcb-count');
    const ordBtn   = document.getElementById('view-orders-btn');
    const { totalItems, totalPrice } = calculateCartTotals();
    const breakdown = window.calculateTaxAndService(totalPrice, window.AppState.branchInfo);

    // Cart badge + floating bar
    if (countEl && fcb) {
        if (totalItems > 0) {
            countEl.textContent = totalItems > 99 ? window.tNum('+99') : window.tNum(totalItems);
            countEl.style.display = 'flex';
            countEl.classList.remove('bump');
            void countEl.offsetWidth;
            countEl.classList.add('bump');
            const itemLabel = totalItems === 1 ? window.t('item') : window.t('items');
            if (fcbCount) fcbCount.textContent = `${window.tNum(totalItems)} ${itemLabel}`;
            fcb.style.display = 'flex';
        } else {
            countEl.style.display = 'none';
            fcb.style.display     = 'none';
        }
    }

    const fcbTotalEl = document.getElementById('fcb-total');
    if (fcbTotalEl) {
        fcbTotalEl.textContent = `${currency} ${window.tNum(breakdown.grandTotal.toFixed(2))}`;
    }

    // Show "View Orders" only when session has past orders
    if (ordBtn) {
        const session   = window.AppState.session;
        const hasOrders = session && Array.isArray(session.orderIds) && session.orderIds.length > 0;
        ordBtn.style.display = hasOrders ? 'flex' : 'none';
    }

    renderCartScreen(currency, totalPrice);
    renderCheckoutSummary();

    // Sync menu card qty controls if on menu screen
    if (typeof getCurrentScreen === 'function' && getCurrentScreen() === 'menu') {
        if (typeof updateCardQtyUI === 'function') {
            document.querySelectorAll('.menu-item-card').forEach(card => {
                const itemId = card.getAttribute('data-id');
                if (itemId) updateCardQtyUI(itemId);
            });
        }
    }
}

function renderCartScreen(currency, totalPrice) {
    const container  = document.getElementById('cart-items');
    const emptyState = document.getElementById('cart-empty');
    const footer     = document.getElementById('cart-footer');
    const extraEl    = document.getElementById('cart-extra-charges');
    const subtotalEl = document.getElementById('cart-subtotal');
    if (!container || !emptyState || !footer) return;

    if ((window.AppState.cart || []).length === 0) {
        container.innerHTML      = '';
        emptyState.style.display = 'flex';
        footer.style.display     = 'none';
        if (extraEl) extraEl.innerHTML = '';
        window._lastRenderedCartJSON = '[]';
        return;
    }

    emptyState.style.display = 'none';
    footer.style.display     = 'flex';

    window.AppState.cart.forEach((item) => {
        if (!item.lineId) {
            item.lineId = `line_${Date.now()}_${Math.random().toString(36).slice(2, 9)}`;
        }
    });

    const breakdown = window.calculateTaxAndService(totalPrice, window.AppState.branchInfo);
    if (subtotalEl) subtotalEl.textContent = `${currency} ${window.tNum(totalPrice.toFixed(2))}`;
    if (extraEl) extraEl.innerHTML = renderChargesBreakdownHtml(breakdown, currency, true);

    // Only rebuild DOM when cart data or language actually changed (prevents flicker)
    const cartJSON = JSON.stringify(window.AppState.cart) + '|' + (window.currentLang || 'en');
    if (cartJSON === window._lastRenderedCartJSON) {
        return;
    }
    window._lastRenderedCartJSON = cartJSON;

    const esc = window.escapeHtml;
    let html = '';
    window.AppState.cart.forEach((item) => {
        const modTotal  = (item.modifiers || []).reduce((s, m) => s + Number(m.price || 0), 0);
        const itemTotal = (window.effectiveItemPrice(item) + modTotal) * (item.quantity || 0);

        const itemName  = window.currentLang === 'ar' && item.name_ar ? item.name_ar : item.name;
        const safeName  = esc(itemName || 'Item');
        const safeNotes = esc(item.specialInstructions || '');
        const safeLine  = esc(item.lineId);
        const safeMods  = (item.modifiers || []).map(m => {
            const mName = window.currentLang === 'ar' && m.name_ar ? m.name_ar : m.name;
            return `+ ${esc(mName)}`;
        }).join(' · ');

        const modsHtml  = safeMods ? `<div class="cart-item-mods">${safeMods}</div>` : '';
        const notesHtml = safeNotes ? `<div class="cart-item-notes">📝 ${safeNotes}</div>` : '';

        html += `
            <div class="cart-item" data-line-id="${safeLine}">
                <div class="cart-item-details">
                    <div class="cart-item-name">${safeName}</div>
                    ${modsHtml}
                    ${notesHtml}
                    <div class="cart-item-price">${currency} ${window.tNum(itemTotal.toFixed(2))}</div>
                </div>
                <div class="cart-item-actions">
                    <div class="qty-control" style="padding:2px;">
                        <button type="button" class="qty-btn" style="width:30px;height:30px;font-size:15px;"
                            data-action="dec" data-line-id="${safeLine}" aria-label="Decrease">−</button>
                        <span class="qty-value" style="width:28px;font-size:14px;">${window.tNum(item.quantity)}</span>
                        <button type="button" class="qty-btn" style="width:30px;height:30px;font-size:15px;"
                            data-action="inc" data-line-id="${safeLine}" aria-label="Increase">+</button>
                    </div>
                    <button type="button" class="remove-btn" data-action="remove" data-line-id="${safeLine}">${esc(window.t('remove') || 'Remove')}</button>
                </div>
            </div>`;
    });

    container.innerHTML = html;
}

// Delegated event listener for cart actions (no inline onclick handlers)
document.getElementById('cart-items')?.addEventListener('click', (e) => {
    const btn = e.target.closest('button[data-action][data-line-id]');
    if (!btn) return;
    const action = btn.getAttribute('data-action');
    const lineId = btn.getAttribute('data-line-id');
    if (!lineId) return;

    if (action === 'dec') {
        window.updateCartItemQtyByLine(lineId, -1);
    } else if (action === 'inc') {
        window.updateCartItemQtyByLine(lineId, 1);
    } else if (action === 'remove') {
        window.removeCartItemByLine(lineId);
    }
});

function renderCheckoutSummary() {
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');
    const { totalItems, totalPrice } = calculateCartTotals();
    const breakdown = window.calculateTaxAndService(totalPrice, window.AppState.branchInfo);
    const summaryLines = document.getElementById('checkout-summary-lines');
    const extraEl = document.getElementById('checkout-extra-charges');
    const subtotalEl = document.getElementById('checkout-subtotal');
    const countEl = document.getElementById('checkout-item-count');

    if (countEl) {
        const itemLabel = totalItems === 1 ? window.t('item') : window.t('items');
        countEl.textContent = `${window.tNum(totalItems)} ${itemLabel}`;
    }
    if (typeof window.updateDisplayedTableName === 'function') {
        window.updateDisplayedTableName();
    }
    if (extraEl) {
        const hasExtra = breakdown.serviceAmount > 0 || breakdown.taxAmount > 0;
        extraEl.innerHTML = hasExtra
            ? `<div class="checkout-extra-charges">
                 <div class="summary-row-sub">
                     <span>${window.escapeHtml(window.t('subtotal'))}</span>
                     <span>${currency} ${window.tNum(breakdown.subtotal.toFixed(2))}</span>
                 </div>
                 ${renderChargesBreakdownHtml(breakdown, currency, false)}
               </div>`
            : '';
    }
    if (subtotalEl) {
        subtotalEl.textContent = `${currency} ${window.tNum(breakdown.grandTotal.toFixed(2))}`;
    }
    if (!summaryLines) return;

    if ((window.AppState.cart || []).length === 0) {
        summaryLines.innerHTML = `<div class="checkout-summary-empty">${window.escapeHtml(window.t('noItemsInOrder'))}</div>`;
        return;
    }

    summaryLines.innerHTML = window.AppState.cart.map(item => {
        const modTotal = (item.modifiers || []).reduce((s, m) => s + Number(m.price || 0), 0);
        const itemTotal = (window.effectiveItemPrice(item) + modTotal) * (item.quantity || 0);
        const itemName = window.currentLang === 'ar' && item.name_ar ? item.name_ar : item.name;
        return `
            <div class="checkout-summary-line">
                <span>${window.tNum(item.quantity || 0)}× ${window.escapeHtml(itemName || 'Item')}</span>
                <strong>${currency} ${window.tNum(itemTotal.toFixed(2))}</strong>
            </div>`;
    }).join('');
}

window.updateCartItemQtyByLine = function(lineId, change) {
    if (_isSessionClosed()) return;
    let index = (window.AppState.cart || []).findIndex(c => c.lineId === lineId);
    if (index === -1 && typeof lineId === 'number') {
        index = lineId;
    }
    if (index === -1) return;
    const item = window.AppState.cart[index];
    if (!item) return;
    const newQty = (item.quantity || 1) + change;
    if (newQty <= 0) {
        removeCartItemByLine(lineId);
    } else if (newQty <= 20) {
        if (change > 0) {
            const { totalItems } = calculateCartTotals();
            if (totalItems + change > 50) {
                if (typeof showToast === 'function') showToast(window.t('cartFullLimit'), 'warning');
                return;
            }
        }
        item.quantity = newQty;
        syncCart();
    } else {
        if (typeof showToast === 'function') showToast(window.t('maxQtyReached'), 'warning');
    }
};

window.removeCartItemByLine = function(lineId) {
    let index = (window.AppState.cart || []).findIndex(c => c.lineId === lineId);
    if (index === -1 && typeof lineId === 'number') {
        index = lineId;
    }
    if (index !== -1) {
        window.AppState.cart.splice(index, 1);
        syncCart();
    }
};

// ─── Session Status Guard ─────────────────────────────────────────────────────
function _isSessionClosed() {
    const session = window.AppState.session;
    if (!session) return false;
    const status = String(session.status || '').toLowerCase();
    if (status === 'closed') {
        showToast(window.t('sessionClosed'), 'error');
        if (typeof showScreen === 'function') showScreen('closed');
        return true;
    }
    return false;
}

// Helper to persist local cart to localStorage
function persistLocalCart() {
    const sessionId = window.AppState.session?.id || 'pending';
    const payload = {
        sessionId,
        tableId: window.AppState.params?.tableId || '',
        cart: window.AppState.cart || [],
        ts: Date.now(),
    };
    window.safeSetStorage('local', 'qr_cart_backup', JSON.stringify(payload));
}

// Public — called immediately (e.g. after adding item)
function syncCart() {
    window._localCartVersion++;
    window.AppState.hasUnsavedCartChanges = true;
    persistLocalCart();
    updateCartUI();
    if (typeof getCurrentScreen === 'function' &&
        getCurrentScreen() === 'checkout' &&
        (window.AppState.cart || []).length === 0) {
        showScreen('cart');
    }
    debouncedSyncCart();
}

let _cartSyncRetryTimer = null;
let _cartSyncRetryCount = 0;
let _isSyncingCart = false;
let _cartSyncPending = false;

// Internal — debounced Firestore write (also callable directly for force-sync)
async function _doSyncCart() {
    if (!window.AppState.session?.id) return;
    if (_isSessionClosed()) return;

    if (_isSyncingCart) {
        _cartSyncPending = true;
        return;
    }

    _isSyncingCart = true;
    _cartSyncPending = false;

    const cartOperationId = `cart_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
    window.AppState.pendingCartOperationId = cartOperationId;
    if (typeof rememberOwnCartOperation === 'function') rememberOwnCartOperation(cartOperationId);
    if ((window.AppState.cart || []).length > 0) {
        window.AppState.lastSubmittedCartOperationId = null;
    }

    if (!navigator.onLine) {
        console.warn('[Cart] Offline — sync queued for reconnection');
        showToast(window.t('offlineSyncWarning'), 'warning', 3000);
        _isSyncingCart = false;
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
            showToast(window.t('sessionClosedRescan'), 'error');
            if (typeof showScreen === 'function') showScreen('closed');
        } else {
            showToast(window.t('cartNotSavedWarning'), 'warning', 3000);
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
    } finally {
        _isSyncingCart = false;
        if (_cartSyncPending && window.AppState.hasUnsavedCartChanges) {
            debouncedSyncCart();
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
