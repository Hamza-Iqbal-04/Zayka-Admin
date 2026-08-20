// js/order.js
// Handles order submission via Cloud Functions and tracker UI
// Robust: duplicate prevention, offline check, force sync, context-aware UI

let _isSubmitting = false; // Global guard against double-submission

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
        return invalidContactField('customer-name', window.t('enterNameWarning') || 'Please enter your name before placing the order.');
    }

    const phoneDigits = phone.replace(/[^\d+]/g, '');
    const validPhoneRegex = /^\+?[0-9]{7,15}$/;
    if (!validPhoneRegex.test(phoneDigits)) {
        return invalidContactField('customer-phone', window.t('enterPhoneWarning') || 'Please enter a valid phone number (e.g. +974...).');
    }

    if (email && !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) {
        return invalidContactField('customer-email', window.t('enterEmailWarning') || 'Please enter a valid email address or leave it blank.');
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
        const savedNotes = sessionStorage.getItem('qr_order_notes');
        if (savedNotes) notesEl.value = savedNotes;
        
        notesEl.addEventListener('input', (e) => {
            try { sessionStorage.setItem('qr_order_notes', e.target.value); } catch(err) {}
        });
    }
});

// ─── Place Order ──────────────────────────────────────────────────────────────
document.getElementById('place-order-btn')?.addEventListener('click', async (e) => {
    // Guard: prevent double-tap
    if (_isSubmitting) {
        showToast(window.t('orderSubmitting') || 'Order is already being submitted…', 'warning');
        return;
    }

    const cart = Array.isArray(window.AppState?.cart) ? window.AppState.cart : [];
    if (cart.length === 0) {
        showToast(window.t('emptyCartWarning'), 'warning');
        return;
    }

    // Guard: check connectivity
    if (!navigator.onLine) {
        showToast(window.t('offlineError') || 'You are offline. Please check your connection and try again.', 'error');
        return;
    }

    // Guard: check session is still valid (or wait if validating in background)
    if (!window.AppState.session?.id) {
        const btn = e.currentTarget || e.target;
        const originalText = btn.textContent;
        btn.disabled = true;
        btn.textContent = '⏳ Connecting to table…';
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
            showToast('Could not connect to table. Please try again.', 'error');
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
        showToast(window.t('sessionClosed') || 'This session has been closed. Please scan the QR code again.', 'error');
        showScreen('closed');
        return;
    }

    const customer = collectCustomerContact();
    if (!customer) return;

    // Determine if this is an addon order (existing orders on this session)
    const hasExistingOrders = (session.orderIds || []).length > 0;
    const submitText = hasExistingOrders 
        ? (window.t('updatingOrder') || '⏳ Updating order…') 
        : (window.t('placingOrder') || '⏳ Placing order…');
    const successText = hasExistingOrders
        ? (window.t('itemsAddedToast') || '🎉 Items added to your order!')
        : (window.t('orderPlacedToast') || '🎉 Order placed! The kitchen is on it.');

    _isSubmitting = true;
    const btn = e.currentTarget || e.target;
    btn.disabled = true;
    btn.textContent = submitText;

    try {
        const submittedItemCount = cart.reduce((sum, item) => sum + (item.quantity || 0), 0);
        const isLocalHost = window.location.hostname === 'localhost' || window.location.hostname === '127.0.0.1';
        // DEV MODE: Mock success (only when running on localhost)
        if (isLocalHost && window.AppState.params.token === 'dev-token') {
            await new Promise(r => setTimeout(r, 800)); // simulate lag
            
            // Add a mock order to our liveOrders local cache
            const mockId = 'order-' + Math.random().toString(36).substr(2, 5);
            const mockOrder = {
                id: mockId,
                status: 'preparing',
                paymentStatus: 'unpaid',
                items: [...cart],
                customer,
                customerName: customer.name,
                customerPhone: customer.phone,
                customerEmail: customer.email,
                totalAmount: cart.reduce((sum, i) => sum + (i.price * i.quantity), 0),
                createdAt: new Date()
            };
            
            // In dev mode, we manually push to our local state since Firestore won't sync it
            if (typeof liveOrders !== 'undefined') {
                liveOrders[mockId] = mockOrder;
                if (!window.AppState.session.orderIds) window.AppState.session.orderIds = [];
                window.AppState.session.orderIds.push(mockId);
            }

            showToast('🎉 Mock Order placed! (Dev Mode)', 'success', 3000);
            window.AppState.cart = [];
            try { localStorage.removeItem('qr_cart_backup'); } catch (e) {}
            updateCartUI();
            
            const overlay = document.getElementById('order-placed-overlay');
            if (overlay) {
                overlay.style.display = 'flex';
                overlay.classList.add('anim-in');
                setTimeout(() => {
                    overlay.classList.remove('anim-in');
                    overlay.classList.add('anim-out');
                    setTimeout(() => {
                        overlay.style.display = 'none';
                        overlay.classList.remove('anim-out');
                        showScreen('tracker');
                        renderTrackerOrders();
                    }, 400);
                }, 2500);
            } else {
                showScreen('tracker');
                renderTrackerOrders();
            }
            return;
        }

        // Production Flow: Force-sync cart to Firestore before submission
        // This ensures the server has the absolute latest cart
	        const submitCartSnapshot = JSON.parse(JSON.stringify(cart));
	        const cartSyncResult = await _doSyncCart();
	        
	        let cartOperationId = sessionStorage.getItem('qr_pending_operation_id');
	        if (!cartOperationId) {
	            cartOperationId = `qr_submit_${Date.now()}_${Math.random().toString(36).slice(2, 10)}`;
	            try { sessionStorage.setItem('qr_pending_operation_id', cartOperationId); } catch(_) {}
	        }
	        
	        if (typeof rememberOwnCartOperation === 'function') rememberOwnCartOperation(cartOperationId);

        const orderNotes = (document.getElementById('order-notes')?.value || '').trim();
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

        // Clear local cart & notes & local backup
        window.AppState.cart = [];
        try { localStorage.removeItem('qr_cart_backup'); } catch (e) {}
        try { sessionStorage.removeItem('qr_pending_operation_id'); } catch (e) {}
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
        }
        const notesEl = document.getElementById('order-notes');
        if (notesEl) notesEl.value = '';
        try { sessionStorage.removeItem('qr_order_notes'); } catch(e) {}
        dismissCartConflictBanner();
	        updateCartUI();
	        if (typeof resetMenuCache === 'function') resetMenuCache();
	        if (typeof renderMenu === 'function') {
	            renderMenu(document.getElementById('menu-search')?.value || '', true);
	        }

        // If session was in 'waiting_payment' and user ordered more, the session
        // status will be updated back to 'ordering' by the Cloud Function
        if (session.status === 'waiting_payment') {
            showToast('📋 Bill request cancelled — new items added to your order.', 'info', 4000);
        }

        // Show appropriate success message
        const appendedMsg = result.data?.appended
            ? `✅ ${submittedItemCount || 'New'} item${submittedItemCount === 1 ? '' : 's'} added to Order #${result.data.orderNumber || ''}`
            : successText;
        showToast(appendedMsg, 'success', 4000);

        // Haptic feedback
        if (navigator.vibrate) {
            navigator.vibrate(100);
        }

        const overlay = document.getElementById('order-placed-overlay');
        if (overlay) {
            const titleEl = document.getElementById('order-placed-title');
            if (titleEl && result.data?.appended) {
                titleEl.textContent = window.currentLang === 'ar' ? 'تم تحديث الطلب!' : 'Order Updated!';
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
                    renderTrackerOrders();
                }, 400);
            }, 2500);
        } else {
            showScreen('tracker');
            renderTrackerOrders();
        }

    } catch (err) {
        console.error('Order submission failed:', err);

        // Specific error handling
        const code = err?.code || '';
        let userMsg = 'Failed to place order. Please try again.';

        if (code === 'functions/failed-precondition') {
            // Cart empty, item out of stock, or session closed
            userMsg = err.message || 'Some items are no longer available.';
        } else if (code === 'functions/not-found') {
            userMsg = 'Session not found. Please refresh the page.';
        } else if (code === 'functions/unavailable' || !navigator.onLine) {
            userMsg = 'Connection lost. Your order was not placed. Please try again.';
        } else if (err.message && !err.message.includes('internal')) {
            userMsg = err.message;
        }

        showToast(userMsg, 'error', 5000);
    } finally {
        _isSubmitting = false;
        btn.disabled = false;
        btn.textContent = window.t('submitOrder');
    }
});
