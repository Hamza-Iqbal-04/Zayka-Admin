// js/order.js
// Handles order submission via Cloud Functions and tracker UI
// Robust: duplicate prevention, offline check, force sync, context-aware UI

let _isSubmitting = false; // Global guard against double-submission

// ─── Place Order ──────────────────────────────────────────────────────────────
document.getElementById('place-order-btn').addEventListener('click', async (e) => {
    // Guard: prevent double-tap
    if (_isSubmitting) {
        showToast('Order is already being submitted…', 'warning');
        return;
    }

    if (window.AppState.cart.length === 0) {
        showToast('Your cart is empty!', 'warning');
        return;
    }

    // Guard: check connectivity
    if (!navigator.onLine) {
        showToast('You are offline. Please check your connection and try again.', 'error');
        return;
    }

    // Guard: check session is still valid
    if (!window.AppState.session?.id) {
        showToast('Session expired. Please refresh the page.', 'error');
        return;
    }

    const session = window.AppState.session;
    if (session.status === 'closed') {
        showToast('This session has been closed. Please scan the QR code again.', 'error');
        showScreen('closed');
        return;
    }

    // Determine if this is an addon order (existing orders on this session)
    const hasExistingOrders = (session.orderIds || []).length > 0;
    const submitText = hasExistingOrders ? '⏳ Updating order…' : '⏳ Placing order…';
    const successText = hasExistingOrders
        ? '🎉 Items added to your order!'
        : '🎉 Order placed! The kitchen is on it.';

    _isSubmitting = true;
    const btn = e.currentTarget || e.target;
    btn.disabled = true;
    btn.textContent = submitText;

    try {
        // DEV MODE: Mock success
        if (window.AppState.params.token === 'dev-token') {
            await new Promise(r => setTimeout(r, 800)); // simulate lag
            
            // Add a mock order to our liveOrders local cache
            const mockId = 'order-' + Math.random().toString(36).substr(2, 5);
            const mockOrder = {
                id: mockId,
                status: 'preparing',
                paymentStatus: 'unpaid',
                items: [...window.AppState.cart],
                totalAmount: window.AppState.cart.reduce((sum, i) => sum + (i.price * i.quantity), 0),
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
            updateCartUI();
            showScreen('tracker');
            renderTrackerOrders();
            return;
        }

        // Production Flow: Force-sync cart to Firestore before submission
        // This ensures the server has the absolute latest cart
        await _doSyncCart();

        const orderNotes = document.getElementById('order-notes').value.trim();
        const submitFn = functions.httpsCallable('submitQrOrder');

        const result = await submitFn({
            sessionId: window.AppState.session.id,
            notes: orderNotes,
        });

        // Clear local cart & notes
        window.AppState.cart = [];
        document.getElementById('order-notes').value = '';
        updateCartUI();

        // If session was in 'waiting_payment' and user ordered more, the session
        // status will be updated back to 'ordering' by the Cloud Function
        if (session.status === 'waiting_payment') {
            showToast('📋 Bill request cancelled — new items added to your order.', 'info', 4000);
        }

        // Show appropriate success message
        const appendedMsg = result.data?.appended
            ? `✅ ${window.AppState.cart.length || 'New'} items added to Order #${result.data.orderNumber || ''}`
            : successText;
        showToast(appendedMsg, 'success', 4000);

        // Navigate to tracker — Session listener will pick up the new orderId automatically
        showScreen('tracker');
        renderTrackerOrders();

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
        btn.textContent = 'Place Order';
    }
});
