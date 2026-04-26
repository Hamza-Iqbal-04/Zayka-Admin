// js/order.js
// Handles order submission via Cloud Functions and tracker UI

// ─── Place Order ──────────────────────────────────────────────────────────────
document.getElementById('place-order-btn').addEventListener('click', async (e) => {
    if (window.AppState.cart.length === 0) {
        showToast('Your cart is empty!', 'warning');
        return;
    }

    const btn = e.target;
    btn.disabled = true;
    btn.textContent = '⏳ Submitting...';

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
                window.AppState.session.orderIds.push(mockId);
            }

            showToast('🎉 Mock Order placed! (Dev Mode)', 'success', 3000);
            window.AppState.cart = [];
            updateCartUI();
            showScreen('tracker');
            renderTrackerOrders();
            return;
        }

        // Production Flow
        await syncCart();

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

        // Session listener will pick up the new orderId automatically via onSnapshot
        showToast('🎉 Order placed! The kitchen is on it.', 'success', 4000);

        // Navigate to tracker
        showScreen('tracker');
        renderTrackerOrders();

    } catch (err) {
        console.error('Order submission failed:', err);
        const userMsg = err.message && !err.message.includes('internal')
            ? err.message
            : 'Failed to place order. Please try again.';
        showToast(userMsg, 'error', 5000);
    } finally {
        btn.disabled = false;
        btn.textContent = 'Place Order';
    }
});
