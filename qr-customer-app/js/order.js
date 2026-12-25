// js/order.js
// Handles order submission via Cloud Functions and tracker UI
// Robust: duplicate prevention, content-keyed idempotency, offline check, optimistic tracker hookup

let _isSubmitting = false; // Global guard against double-submission

// Deterministic lightweight hash for keying pending submit operationId to
// (sessionId, cartItems, orderNotes) so modifying the cart generates a new ID.
function _hashSubmitPayload(sessionId, cartItems, orderNotes) {
    const canonicalItems = (Array.isArray(cartItems) ? cartItems : []).map(item => ({
        id: String(item?.itemId || item?.id || ''),
        qty: Number(item?.quantity || 0),
        notes: String(item?.specialInstructions || item?.notes || '').trim(),
        mods: typeof window.canonicalizeModifiers === 'function'
            ? window.canonicalizeModifiers(item?.modifiers || item?.addons)
            : '',
    })).sort((a, b) => `${a.id}:${a.mods}:${a.notes}`.localeCompare(`${b.id}:${b.mods}:${b.notes}`));

    const raw = JSON.stringify({
        sessionId: String(sessionId || ''),
        items: canonicalItems,
        notes: String(orderNotes || '').trim(),
    });

    // FNV-1a 32-bit hash
    let hash = 0x811c9dc5;
    for (let i = 0; i < raw.length; i++) {
        hash ^= raw.charCodeAt(i);
        hash = Math.imul(hash, 0x01000193);
    }
    return (hash >>> 0).toString(36);
}

function getOrCreatePendingOperationId(sessionId, cartItems, orderNotes) {
    const payloadHash = _hashSubmitPayload(sessionId, cartItems, orderNotes);
    const storageKey = 'qr_pending_operation_id';
    const rawStored = window.safeGetStorage('session', storageKey);
    if (rawStored) {
        try {
            const parsed = JSON.parse(rawStored);
            if (parsed && parsed.hash === payloadHash && parsed.operationId) {
                return parsed.operationId;
            }
        } catch (_) {
            // Legacy plain-string value: discard and create hash-keyed record
        }
    }
    const operationId = `qr_submit_${Date.now()}_${Math.random().toString(36).slice(2, 10)}`;
    window.safeSetStorage('session', storageKey, JSON.stringify({ hash: payloadHash, operationId }));
    return operationId;
}

function clearPendingOperationId() {
    window.safeRemoveStorage('session', 'qr_pending_operation_id');
}

function normalizeCustomerPhoneInput(value) {
    const raw = String(value || '').replace(/[^\d+]/g, '');
    if (raw.startsWith('00')) return `+${raw.slice(2)}`;
    const digits = raw.replace(/[^\d]/g, '');
    if (!raw.startsWith('+') && digits.length === 8) return `+974${digits}`;
    if (!raw.startsWith('+') && digits.length > 8) return `+${digits}`;
    return raw;
}

function clearContactValidation() {
    ['customer-name', 'customer-phone', 'customer-email'].forEach(id => {
        const el = document.getElementById(id);
        if (el) el.classList.remove('contact-invalid');
        const msgEl = document.getElementById(`${id}-error`);
        if (msgEl) msgEl.textContent = '';
    });
}

function invalidContactField(id, message) {
    const el = document.getElementById(id);
    const msgEl = document.getElementById(`${id}-error`);
    if (el) {
        el.classList.add('contact-invalid');
        if (msgEl) msgEl.textContent = message;
        el.scrollIntoView({ block: 'center', behavior: 'smooth' });
        el.focus({ preventScroll: true });
    }
    showToast(message, 'warning', 4500);
    return null;
}

function collectCustomerContact() {
    clearContactValidation();
    const nameEl = document.getElementById('customer-name');
    const phoneEl = document.getElementById('customer-phone');
    const emailEl = document.getElementById('customer-email');
    const consentEl = document.getElementById('marketing-consent');

    const name = (nameEl?.value || '').trim().replace(/\s+/g, ' ');
    const phone = normalizeCustomerPhoneInput(phoneEl?.value || '');
    const email = (emailEl?.value || '').trim().toLowerCase();
    const marketingConsent = consentEl ? consentEl.checked === true : true;

    if (name.length < 2) {
        return invalidContactField('customer-name', window.t('enterNameWarning'));
    }

    const phoneDigits = phone.replace(/[^\d+]/g, '');
    const validPhoneRegex = /^\+?[0-9]{7,15}$/;
    if (!validPhoneRegex.test(phoneDigits)) {
        return invalidContactField('customer-phone', window.t('enterPhoneWarning'));
    }

    if (email && !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) {
        return invalidContactField('customer-email', window.t('enterEmailWarning'));
    }

    const customer = { name, phone, email, marketingConsent };
    persistCustomerContact(customer);
    return customer;
}

document.addEventListener('DOMContentLoaded', () => {
    ['customer-name', 'customer-phone', 'customer-email'].forEach(id => {
        const el = document.getElementById(id);
        if (el) {
            el.addEventListener('input', () => {
                el.classList.remove('contact-invalid');
                const msgEl = document.getElementById(`${id}-error`);
                if (msgEl) msgEl.textContent = '';
            });
        }
    });

    const notesEl = document.getElementById('order-notes');
    if (notesEl) {
        const savedNotes = window.safeGetStorage('session', 'qr_order_notes');
        if (savedNotes) notesEl.value = savedNotes;

        notesEl.addEventListener('input', (e) => {
            window.safeSetStorage('session', 'qr_order_notes', e.target.value);
        });
    }
});

// ─── Place Order ──────────────────────────────────────────────────────────────
document.getElementById('place-order-btn')?.addEventListener('click', async (e) => {
    // Guard: prevent double-tap
    if (_isSubmitting) {
        showToast(window.t('orderSubmitting'), 'warning');
        return;
    }

    const cart = Array.isArray(window.AppState?.cart) ? window.AppState.cart : [];
    if (cart.length === 0) {
        showToast(window.t('emptyCartWarning'), 'warning');
        return;
    }

    // Guard: check connectivity
    if (!navigator.onLine) {
        showToast(window.t('offlineError'), 'error');
        return;
    }

    const btn = e.currentTarget || e.target;

    // Guard: check session is still valid (or wait if validating in background)
    if (!window.AppState.session?.id) {
        const originalText = btn.textContent;
        btn.disabled = true;
        btn.textContent = window.t('connectingToTable');
        try {
            const res = await Promise.race([
                window._sessionReadyPromise,
                new Promise((_, r) => setTimeout(() => r(new Error('timeout')), 8000))
            ]);
            if (!res || res.success === false) {
                throw res?.error || new Error('Failed to connect');
            }
        } catch (err) {
            console.warn('[QR] Session connect failed or timed out:', err);
            showToast(window.t('couldNotConnectTable'), 'error');
            btn.disabled = false;
            btn.textContent = originalText;
            return;
        }
        btn.disabled = false;
        btn.textContent = originalText;
    }

    if (!window.AppState.session?.id) {
        showToast(window.t('expiredQr'), 'error');
        return;
    }

    const session = window.AppState.session;
    if (session.status === 'closed') {
        showToast(window.t('sessionClosed'), 'error');
        showScreen('closed');
        return;
    }

    const customer = collectCustomerContact();
    if (!customer) return;

    // Determine if this is an addon order (existing orders on this session)
    const hasExistingOrders = Array.isArray(session.orderIds) && session.orderIds.length > 0;
    const submitText = hasExistingOrders
        ? window.t('updatingOrder')
        : window.t('placingOrder');
    const successText = hasExistingOrders
        ? window.t('itemsAddedToast')
        : window.t('orderPlacedToast');

    _isSubmitting = true;
    btn.disabled = true;
    btn.textContent = submitText;

    try {
        const submittedItemCount = cart.reduce((sum, item) => sum + (item.quantity || 0), 0);
        const orderNotes = (document.getElementById('order-notes')?.value || '').trim();
        const submitCartSnapshot = JSON.parse(JSON.stringify(cart));

        // Force-sync cart to Firestore before submission
        const cartSyncResult = await _doSyncCart();

        const cartOperationId = getOrCreatePendingOperationId(
            window.AppState.session.id,
            submitCartSnapshot,
            orderNotes
        );
        if (typeof rememberOwnCartOperation === 'function') rememberOwnCartOperation(cartOperationId);

        const submitFn = functions.httpsCallable('submitQrOrder');

        const result = await submitFn({
            sessionId: window.AppState.session.id,
            orderNotes,
            customer,
            cartItems: submitCartSnapshot,
            cartVersion: cartSyncResult?.cartVersion ?? window.AppState.session?.cart?.version ?? 0,
            cartOperationId,
            deviceId: getDeviceId(),
        });

        const returnedOrderId = result.data?.orderId;

        // Clear local cart & notes & local backup
        window.AppState.cart = [];
        window.safeRemoveStorage('local', 'qr_cart_backup');
        clearPendingOperationId();
        window.AppState.hasUnsavedCartChanges = false;
        window.AppState.pendingCartOperationId = null;
        window.AppState.lastAcknowledgedCartOperationId =
            result.data?.cartClientOperationId || cartOperationId;
        window.AppState.lastSubmittedCartOperationId =
            result.data?.cartClientOperationId || cartOperationId;
        if (typeof rememberOwnCartOperation === 'function') {
            rememberOwnCartOperation(result.data?.cartClientOperationId || cartOperationId);
        }

        if (window.AppState.session) {
            window.AppState.session.cart = {
                items: [],
                version: result.data?.cartVersion ?? window.AppState.session?.cart?.version ?? 0,
                updatedByDeviceId: getDeviceId(),
                clientOperationId: result.data?.cartClientOperationId || cartOperationId,
                clearedAt: new Date(),
            };
            // Optimistically add returned orderId to session.orderIds and start order listener immediately
            if (returnedOrderId) {
                const currentIds = Array.isArray(window.AppState.session.orderIds)
                    ? window.AppState.session.orderIds
                    : [];
                if (!currentIds.includes(returnedOrderId)) {
                    window.AppState.session.orderIds = [...currentIds, returnedOrderId];
                }
                if (typeof trackedOrderIds !== 'undefined' && typeof startOrderListener === 'function') {
                    if (!trackedOrderIds.has(returnedOrderId)) {
                        trackedOrderIds.add(returnedOrderId);
                        startOrderListener(returnedOrderId);
                    }
                }
            }
        }

        const notesEl = document.getElementById('order-notes');
        if (notesEl) notesEl.value = '';
        window.safeRemoveStorage('session', 'qr_order_notes');
        if (typeof dismissCartConflictBanner === 'function') dismissCartConflictBanner();
        updateCartUI();
        if (typeof resetMenuCache === 'function') resetMenuCache();
        if (typeof renderMenu === 'function') {
            renderMenu(document.getElementById('menu-search')?.value || '', true);
        }

        if (session.status === 'waiting_payment') {
            if (window.AppState.session) window.AppState.session.status = 'ordering';
            if (typeof updateBillRequestedUI === 'function') updateBillRequestedUI(false);
            showToast(window.t('billRequestCancelled'), 'info', 4000);
        }

        const itemLabel = submittedItemCount === 1 ? window.t('item') : window.t('items');
        const appendedMsg = result.data?.appended
            ? window.t('itemsAddedOrderNum')
                .replace('{count}', window.tNum(submittedItemCount || 1))
                .replace('{label}', itemLabel)
                .replace('{orderNum}', window.tNum(result.data.orderNumber || ''))
            : successText;
        showToast(appendedMsg, 'success', 4000);

        // Haptic feedback
        if (navigator.vibrate) {
            try { navigator.vibrate(100); } catch (_) {}
        }

        const overlay = document.getElementById('order-placed-overlay');
        if (overlay) {
            const titleEl = document.getElementById('order-placed-title');
            if (titleEl && result.data?.appended) {
                titleEl.textContent = window.t('orderUpdatedTitle');
            } else if (titleEl) {
                titleEl.textContent = window.t('orderPlaced');
            }

            overlay.style.display = 'flex';
            overlay.classList.add('anim-in');
            setTimeout(() => {
                overlay.classList.remove('anim-in');
                overlay.classList.add('anim-out');
                setTimeout(() => {
                    overlay.style.display = 'none';
                    overlay.classList.remove('anim-out');
                    showScreen('tracker');
                    if (typeof renderTrackerOrders === 'function') renderTrackerOrders();
                }, 400);
            }, 2500);
        } else {
            showScreen('tracker');
            if (typeof renderTrackerOrders === 'function') renderTrackerOrders();
        }

    } catch (err) {
        console.error('Order submission failed:', err);

        const code = err?.code || '';
        let userMsg = window.t('orderError');

        if (code === 'functions/failed-precondition') {
            userMsg = err.message || window.t('someItemsOutOfStock');
        } else if (code === 'functions/not-found') {
            userMsg = window.t('sessionNotFound');
        } else if (code === 'functions/unavailable' || !navigator.onLine) {
            userMsg = window.t('connectionLostOrder');
        } else if (err.message && !/internal/i.test(err.message)) {
            userMsg = err.message;
        }

        showToast(userMsg, 'error', 5000);
    } finally {
        _isSubmitting = false;
        btn.disabled = false;
        btn.textContent = window.t('placeOrder');
    }
});
