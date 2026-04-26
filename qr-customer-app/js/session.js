// js/session.js — Production-grade session + tracker management

let sessionUnsubscribe = null;
let orderUnsubscribes = [];
const trackedOrderIds = new Set();
const liveOrders = {};         // orderId → latest order data

// Payment animation guard: use two flags so staff-close and payment-close
// are handled independently without interfering (C1/C7 fix)
let paymentAnimationTriggered = false;  // set true the moment we start any close flow
let staffClosedSession = false;         // set true when session.status → 'closed'

// ─── Toast ─────────────────────────────────────────────────────────────────────
function showToast(message, type = 'info', duration = 3500) {
    const container = document.getElementById('toast-container');
    if (!container) return;
    const toast = document.createElement('div');
    toast.className = `toast toast-${type}`;
    toast.textContent = message;
    container.appendChild(toast);
    requestAnimationFrame(() => requestAnimationFrame(() => toast.classList.add('toast-visible')));
    setTimeout(() => {
        toast.classList.remove('toast-visible');
        setTimeout(() => toast.remove(), 400);
    }, duration);
}

window.addEventListener('online',  () => showToast('✅ Connection restored', 'success'));
window.addEventListener('offline', () => showToast('⚠️ You are offline — changes sync when reconnected', 'warning', 6000));

// ─── Cleanup All Listeners ────────────────────────────────────────────────────
function tearDownListeners() {
    if (sessionUnsubscribe) { sessionUnsubscribe(); sessionUnsubscribe = null; }
    orderUnsubscribes.forEach(u => u());
    orderUnsubscribes = [];
}

// ─── Session Listener ─────────────────────────────────────────────────────────
function startSessionListener(sessionId) {
    if (sessionUnsubscribe) sessionUnsubscribe();

    sessionUnsubscribe = db.collection('qr_sessions').doc(sessionId)
        .onSnapshot(doc => {
            if (!doc.exists) {
                if (!paymentAnimationTriggered) showError('Session ended. Please rescan the QR code.');
                return;
            }
            const data = doc.data();
            window.AppState.session = { id: doc.id, ...data };

            // Restore cart from server ONLY when not on cart screen (H5 fix)
            // Also skip if tracker screen to avoid cart wiping on "order more" flow
            const cur = getCurrentScreen();
            if (cur !== 'cart' && cur !== 'tracker') {
                if (data.cart && Array.isArray(data.cart.items)) {
                    window.AppState.cart = data.cart.items;
                    updateCartUI();
                }
            }

            // Show/hide "View Orders" button
            const ordBtn = document.getElementById('view-orders-btn');
            if (ordBtn) ordBtn.style.display = (data.orderIds && data.orderIds.length > 0) ? 'flex' : 'none';

            // Subscribe to new order IDs
            (data.orderIds || []).forEach(id => {
                if (!trackedOrderIds.has(id)) {
                    trackedOrderIds.add(id);
                    startOrderListener(id);
                }
            });

            // C1/C7: staff closed session (could be with or without payment)
            if (data.status === 'closed' && !paymentAnimationTriggered) {
                paymentAnimationTriggered = true;
                staffClosedSession = true;

                // Check if at least one order was actually paid
                const orderIds = data.orderIds || [];
                const anyPaid  = orderIds.some(id => liveOrders[id]?.paymentStatus === 'paid');

                if (anyPaid) {
                    // Show payment celebration
                    showPaymentAnimation(() => showScreen('closed'));
                } else {
                    // Staff-closed without payment — just go to closed screen
                    showScreen('closed');
                }
                tearDownListeners();
                return;
            }

            if (cur === 'tracker') renderTrackerOrders();

        }, err => console.error('Session listener error:', err));
}

// ─── Per-Order Listener ───────────────────────────────────────────────────────
function startOrderListener(orderId) {
    const unsub = db.collection('Orders').doc(orderId)
        .onSnapshot(doc => {
            if (!doc.exists) return;
            const data  = { id: doc.id, ...doc.data() };
            const prev  = liveOrders[orderId];
            liveOrders[orderId] = data;

            // C2: Only trigger payment animation if ALL non-cancelled orders in the session are paid
            // This prevents premature closure when there are multiple orders
            if (!paymentAnimationTriggered &&
                data.paymentStatus === 'paid' &&
                (!prev || prev.paymentStatus !== 'paid')) {

                const session  = window.AppState.session;
                const orderIds = (session && session.orderIds) || [];
                const allPaid  = orderIds.every(id => {
                    const o = liveOrders[id];
                    return !o || o.paymentStatus === 'paid' || o.status === 'cancelled';
                });

                if (allPaid && orderIds.length > 0) {
                    paymentAnimationTriggered = true;
                    showPaymentAnimation(() => {
                        // Close session — anonymous auth is allowed in closeQrSession now
                        functions.httpsCallable('closeQrSession')({
                            sessionId: session.id
                        }).catch(e => console.warn('Auto-close error:', e));
                        tearDownListeners();
                        showScreen('closed');
                    });
                }
            }

            renderTrackerOrders();
        }, err => console.error(`Order listener error (${orderId}):`, err));

    orderUnsubscribes.push(unsub);
}

// ─── Payment Animation ────────────────────────────────────────────────────────
function showPaymentAnimation(onComplete) {
    const overlay = document.getElementById('payment-overlay');
    if (!overlay) { if (onComplete) onComplete(); return; }
    overlay.style.display = 'flex';
    requestAnimationFrame(() => overlay.classList.add('anim-in'));
    setTimeout(() => {
        overlay.classList.remove('anim-in');
        overlay.classList.add('anim-out');
        setTimeout(() => {
            overlay.style.display  = 'none';
            overlay.classList.remove('anim-out');
            if (onComplete) onComplete();
        }, 600);
    }, 3200);
}

// ─── Tracker Rendering ────────────────────────────────────────────────────────
const STATUS_RANK = {
    pending:0, accepted:1, preparing:1, prepared:2,
    served:3, completed:3, cancelled:-1
};
const STATUS_LABELS = {
    pending:   { label:'Order Placed', icon:'🕐', color:'#FF9500' },
    accepted:  { label:'Confirmed',    icon:'✅', color:'#34C759' },
    preparing: { label:'Preparing',    icon:'👨‍🍳', color:'#007AFF' },
    prepared:  { label:'Ready! 🔔',   icon:'🔔', color:'#AF52DE' },
    served:    { label:'Served',       icon:'🍽️', color:'#32ADE6' },
    completed: { label:'Served',       icon:'🍽️', color:'#32ADE6' },
    cancelled: { label:'Cancelled',    icon:'❌', color:'#FF3B30' },
};

function renderTrackerOrders() {
    const session  = window.AppState.session;
    const orderIds = (session && session.orderIds) || [];
    const currency = (window.AppState.branchInfo || {}).currency || 'QAR';
    const el       = document.getElementById('tracker-items');
    if (!el) return;

    if (orderIds.length === 0) {
        el.innerHTML = `<div class="tracker-empty">Your orders will appear here once placed.</div>`;
        updateTrackerProgressBar('pending');
        return;
    }

    let html = '';
    let overallStatus = 'pending';

    // Show newest orders first
    [...orderIds].reverse().forEach((orderId, revIdx) => {
        const order    = liveOrders[orderId];
        const orderNum = orderIds.length - revIdx;

        if (!order) {
            html += `<div class="order-card loading-card">
                <div class="order-card-header">
                    <span class="order-number">Order #${orderNum}</span>
                    <span class="order-status-badge" style="background:#F2F2F7;color:#8E8E93;">Loading…</span>
                </div>
            </div>`;
            return;
        }

        const status = order.status || 'pending';
        const info   = STATUS_LABELS[status] || STATUS_LABELS.pending;
        const rank   = STATUS_RANK[status] ?? 0;
        if (rank > (STATUS_RANK[overallStatus] ?? 0)) overallStatus = status;

        const isPaid = order.paymentStatus === 'paid';
        const items  = order.items || [];

        // Split: isSent = already-sent items (show crossed out), rest = new additions
        const sentItems = items.filter(i => i.isSent === true);
        const newItems  = items.filter(i => !i.isSent);
        const showSplit = sentItems.length > 0 && newItems.length > 0;

        const renderItemRows = (arr, crossed) => arr.map(item => {
            const tot    = (item.total || (item.price || 0) * (item.quantity || 1));
            const xStyle = crossed ? ' style="opacity:0.4;text-decoration:line-through;"' : '';
            // P3: escape item name to prevent XSS
            const safeName = escapeHtml(item.name || '');
            return `<div class="tracker-item-row"${xStyle}>
                <span class="tracker-item-qty">${item.quantity}×</span>
                <span class="tracker-item-name">${safeName}</span>
                <span class="tracker-item-price">${currency} ${tot.toFixed(2)}</span>
            </div>`;
        }).join('');

        const itemsHtml = showSplit
            ? `${renderItemRows(sentItems, true)}
               <div class="addon-divider">➕ Additional items</div>
               ${renderItemRows(newItems, false)}`
            : renderItemRows(items, false);

        const paidBadge = isPaid ? `<span class="paid-badge">PAID ✓</span>` : '';

        html += `<div class="order-card${status === 'cancelled' ? ' cancelled-card' : ''}">
            <div class="order-card-header">
                <span class="order-number">Order #${orderNum}${paidBadge}</span>
                <span class="order-status-badge" style="background:${info.color}20;color:${info.color};">
                    ${info.icon} ${info.label}
                </span>
            </div>
            <div class="order-card-items">${itemsHtml}</div>
            <div class="order-card-footer">
                <span class="order-card-total">${currency} ${(order.totalAmount || 0).toFixed(2)}</span>
            </div>
        </div>`;
    });

    // DEV MODE: Add Simulate Payment Button
    if (window.AppState.params.token === 'dev-token' && orderIds.length > 0) {
        html += `<div style="margin-top:24px; padding:16px; background:var(--bg-main); border-radius:var(--radius-md); border:1px dashed var(--border); text-align:center;">
            <p style="font-size:13px; color:var(--text-secondary); margin-bottom:12px;">🛠️ Dev Tool: Test your payment UI</p>
            <button class="primary-btn" onclick="showPaymentAnimation(() => showScreen('closed'))">
                ✨ Simulate Payment Received
            </button>
        </div>`;
    }

    el.innerHTML = html;
    updateTrackerProgressBar(overallStatus);
}

function updateTrackerProgressBar(status) {
    const map = {
        pending:0, accepted:1, preparing:1,
        prepared:2, served:3, completed:3, cancelled:0
    };
    const activeIdx = map[status] ?? 0;
    document.querySelectorAll('.status-step').forEach((step, i) => {
        step.classList.remove('active', 'completed');
        if (i < activeIdx)      step.classList.add('completed');
        else if (i === activeIdx) step.classList.add('active');
    });
}

// ─── Service Requests ─────────────────────────────────────────────────────────
const lastServiceRequest = {};   // P6: reset on each page load (acceptable)

async function requestService(type) {
    if (!window.AppState.session) return;
    const now = Date.now();
    if (lastServiceRequest[type] && now - lastServiceRequest[type] < 30000) {
        const secsLeft = Math.ceil((30000 - (now - lastServiceRequest[type])) / 1000);
        showToast(`Please wait ${secsLeft}s before sending another request.`, 'warning');
        return;
    }

    const btnId = type === 'call_waiter' ? 'call-waiter-btn' : 'request-bill-btn';
    const btn   = document.getElementById(btnId);
    if (btn) { btn.disabled = true; btn.style.opacity = '0.55'; }

    try {
        await functions.httpsCallable('createServiceRequest')({
            sessionId: window.AppState.session.id,
            type,
            message: ''
        });
        lastServiceRequest[type] = now;
        showToast(
            type === 'call_waiter'
                ? '🔔 A waiter has been notified!'
                : '💳 Bill is being prepared. Please wait.',
            'success', 4000
        );
    } catch (err) {
        console.error('Service request failed:', err);
        showToast(err.message || 'Request failed. Please try again.', 'error');
        if (btn) { btn.disabled = false; btn.style.opacity = '1'; }
        return; // don't start re-enable timer on failure
    }

    // M4: track the exact re-enable time using a stored timestamp
    if (btn) {
        const enableAt = Date.now() + 30000;
        const interval = setInterval(() => {
            if (Date.now() >= enableAt) {
                btn.disabled = false;
                btn.style.opacity = '1';
                clearInterval(interval);
            }
        }, 1000);
    }
}

document.getElementById('call-waiter-btn').addEventListener('click', () => requestService('call_waiter'));
document.getElementById('request-bill-btn').addEventListener('click', () => requestService('request_bill'));

// ─── Helper ───────────────────────────────────────────────────────────────────
function getCurrentScreen() {
    for (const id of SCREEN_IDS) {
        const el = document.getElementById(`${id}-screen`);
        if (el && el.style.display !== 'none' && el.style.display !== '') return id;
    }
    return 'loading';
}
