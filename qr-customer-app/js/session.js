// js/session.js — Production-grade session + tracker management
// Robust: handles offline, visibility change, reconnection, service requests

let sessionUnsubscribe = null;
let orderUnsubscribes = [];
const trackedOrderIds = new Set();
const liveOrders = {};         // orderId → latest order data
let _reconnectTimer = null;
let _sessionReconnectAttempt = 0; // E2: declared here to prevent ReferenceError in the listener error handler

// Minimal HTML escaping helper fallback for session.js
function escapeHtml(str) {
    if (!str) return '';
    return String(str)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
}

// Helper to merge two carts (local and server) silently and return the result
function mergeCarts(cartA, cartB, preferLocalQuantity = false) {
    const merged = [];
    const itemsMatch = (item1, item2) => {
        const id1 = item1.itemId || item1.id || '';
        const id2 = item2.itemId || item2.id || '';
        if (id1 !== id2) return false;

        const note1 = item1.specialInstructions || item1.notes || '';
        const note2 = item2.specialInstructions || item2.notes || '';
        if (note1.trim() !== note2.trim()) return false;

        const getModString = (mods) => {
            if (!Array.isArray(mods)) return '';
            return mods.map(m => `${m.name || m.name_ar || ''}:${m.price || 0}`).sort().join('|');
        };
        return getModString(item1.modifiers || item1.addons) === getModString(item2.modifiers || item2.addons);
    };

    // Copy local items
    (cartA || []).forEach(item => {
        merged.push({ ...item });
    });

    // Build a set of itemIds the local user has actively kept (if removed, it's missing)
    const localItemIds = new Set((cartA || []).map(i => i.itemId || i.id));

    // Merge server items
    (cartB || []).forEach(serverItem => {
        const localMatch = merged.find(localItem => itemsMatch(localItem, serverItem));
        const id = serverItem.itemId || serverItem.id;
        if (localMatch) {
            localMatch.quantity = preferLocalQuantity ? (localMatch.quantity || 1) : (serverItem.quantity || localMatch.quantity || 1);
        } else {
            // If local user doesn't have this item at all (they deleted it), skip it
            if (preferLocalQuantity && !localItemIds.has(id)) return;
            merged.push({ ...serverItem });
        }
    });

    return merged;
}

// ─── Multi-Device Cart Synchronization & Merge ──────────────────────────────
window.AppState = window.AppState || {};
window.AppState.hasUnsavedCartChanges = false;
window.AppState.ownCartOperationIds = window.AppState.ownCartOperationIds || [];
window.AppState.ownCartOperationTimestamps = window.AppState.ownCartOperationTimestamps || {};

function rememberOwnCartOperation(operationId) {
    const clean = (operationId || '').toString().trim();
    if (!clean) return;
    const ids = window.AppState.ownCartOperationIds || [];
    if (!ids.includes(clean)) ids.push(clean);
    window.AppState.ownCartOperationIds = ids.slice(-30);
    window.AppState.ownCartOperationTimestamps[clean] = Date.now();

    // Prune timestamps older than 60s
    const now = Date.now();
    Object.keys(window.AppState.ownCartOperationTimestamps).forEach(k => {
        if (now - window.AppState.ownCartOperationTimestamps[k] > 60000) {
            delete window.AppState.ownCartOperationTimestamps[k];
        }
    });
}

function isKnownOwnCartOperation(operationId) {
    const clean = (operationId || '').toString().trim();
    if (!clean) return false;
    if ((window.AppState.ownCartOperationIds || []).includes(clean)) return true;
    return !!window.AppState.ownCartOperationTimestamps[clean];
}

function isCartEqual(cartA, cartB) {
    if (!Array.isArray(cartA) || !Array.isArray(cartB)) return false;
    if (cartA.length !== cartB.length) return false;

    const getItemKey = (item) => {
        const id = item.itemId || item.id || '';
        const note = (item.specialInstructions || item.notes || '').trim();
        const mods = Array.isArray(item.modifiers || item.addons)
            ? (item.modifiers || item.addons).map(m => `${m.name || m.name_ar || ''}:${m.price || 0}`).sort().join('|')
            : '';
        return `${id}:${item.quantity}:${note}:${mods}`;
    };

    const keysA = cartA.map(getItemKey).sort();
    const keysB = cartB.map(getItemKey).sort();

    return keysA.every((key, idx) => key === keysB[idx]);
}

let pendingServerCart = null;

function showCartConflictBanner(serverCart) {
    pendingServerCart = serverCart;
    const banner = document.getElementById('cart-sync-banner');
    if (banner) {
        banner.style.display = 'flex';
        if (typeof window.updateUIStrings === 'function') window.updateUIStrings();
    }
}

function dismissCartConflictBanner() {
    const banner = document.getElementById('cart-sync-banner');
    if (banner) banner.style.display = 'none';
    pendingServerCart = null;
}

function acceptServerCart() {
    if (pendingServerCart) {
        window.AppState.cart = pendingServerCart;
        window.AppState.hasUnsavedCartChanges = false;
        updateCartUI();
        showToast('🛒 Cart updated to match other guests.', 'success');
    }
    dismissCartConflictBanner();
}

// Bind event listeners for conflict banner buttons
document.addEventListener('DOMContentLoaded', () => {
    const acceptBtn = document.getElementById('cart-accept-btn');
    const ignoreBtn = document.getElementById('cart-ignore-btn');
    if (acceptBtn) acceptBtn.addEventListener('click', acceptServerCart);
    if (ignoreBtn) {
        ignoreBtn.addEventListener('click', () => {
            dismissCartConflictBanner();
            if (typeof _doSyncCart === 'function') {
                _doSyncCart();
            }
            showToast('🛒 Kept your cart changes.', 'info');
        });
    }
});

// Payment animation guard: use two flags so staff-close and payment-close
// are handled independently without interfering (C1/C7 fix)
let paymentAnimationTriggered = false;  // set true the moment we start any close flow
let staffClosedSession = false;         // set true when session.status → 'closed'
const paidNoticeShownForOrders = new Set();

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

window.addEventListener('online',  () => {
    showToast('✅ Connection restored', 'success');
    const banner = document.getElementById('offline-banner');
    if (banner) banner.style.display = 'none';
});
window.addEventListener('offline', () => {
    showToast('⚠️ You are offline — changes sync when reconnected', 'warning', 6000);
    const banner = document.getElementById('offline-banner');
    if (banner) banner.style.display = 'flex';
});

// ─── Cleanup All Listeners ────────────────────────────────────────────────────
function tearDownListeners() {
    if (sessionUnsubscribe) { sessionUnsubscribe(); sessionUnsubscribe = null; }
    orderUnsubscribes.forEach(u => u());
    orderUnsubscribes = [];
}

// ─── Hydrate Initial Orders ───────────────────────────────────────────────────
// Pre-fetches all existing order docs from Firestore before real-time listeners
// take over. This eliminates the "Loading…" flash when re-scanning mid-session.
// Called from app.js immediately after the session is validated.
async function hydrateInitialOrders(orderIds) {
    if (!Array.isArray(orderIds) || orderIds.length === 0) {
        if (typeof setQrHydrationState === 'function') setQrHydrationState({ ordersReady: true });
        return;
    }
    try {
        const fallbackTimer = setTimeout(() => {
            if (typeof setQrHydrationState === 'function') setQrHydrationState({ ordersReady: true });
        }, 8000);
        
        const promises = orderIds.map(id =>
            db.collection('Orders').doc(id).get()
                .then(doc => {
                    if (doc.exists) liveOrders[id] = { id: doc.id, ...doc.data() };
                })
                .catch(err => console.warn(`[QR] hydrateInitialOrders: failed to fetch order ${id}:`, err))
        );
        await Promise.all(promises);
        clearTimeout(fallbackTimer);

        // Check if all orders are already closed post-hydration (H6 fix for page refresh)
        if (!paymentAnimationTriggered && allSessionOrdersClosedForCustomer()) {
            const session = window.AppState.session;
            const hasAnySuccessfulOrder = (orderIds || []).some(id => {
                const o = liveOrders[id];
                if (!o) return false;
                const oStatus = getNormalizedOrderStatus(o);
                const oPayment = String(o.paymentStatus || '').toLowerCase();
                return oPayment === 'paid' || ['completed', 'delivered', 'served'].includes(oStatus);
            });
            if (hasAnySuccessfulOrder && session) {
                paymentAnimationTriggered = true;
                showPaymentAnimation(() => {
                    functions.httpsCallable('closeQrSession')({
                        sessionId: session.id,
                        deviceId: localStorage.getItem('qr_device_id') || '',
                        reason: 'payment_collected',
                    }).catch(e => console.warn('Auto-close error:', e));
                    tearDownListeners();
                    showScreen('closed');
                });
            }
        }
    } catch (e) {
        console.warn('[QR] hydrateInitialOrders: batch fetch failed:', e);
    } finally {
        if (typeof setQrHydrationState === 'function') setQrHydrationState({ ordersReady: true });
    }
}
// Expose so app.js can call it
window.hydrateInitialOrders = hydrateInitialOrders;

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
            const cur = getCurrentScreen();

            if (data.tableName || data.tableId) {
                const tableName = data.tableName || data.tableId;
                window.AppState.branchInfo = {
                    ...(window.AppState.branchInfo || {}),
                    tableName,
                };
                ['table-badge', 'menu-table-name', 'checkout-table-name'].forEach(id => {
                    const el = document.getElementById(id);
                    if (el) el.textContent = window.formatTableName(tableName);
                });
            }

            // Restore cart from server with multi-device sync & merge logic
            const serverCartMeta = data.cart && typeof data.cart === 'object' ? data.cart : {};
            const serverCart = Array.isArray(serverCartMeta.items) ? serverCartMeta.items : [];
            const localCart = window.AppState.cart || [];
            const serverCartDeviceId = (serverCartMeta.updatedByDeviceId || '').toString();
            const serverCartOperationId = (serverCartMeta.clientOperationId || '').toString();
            const currentDeviceId = typeof getDeviceId === 'function' ? getDeviceId() : '';
            const isOwnCartEcho =
                (serverCartDeviceId && currentDeviceId && serverCartDeviceId === currentDeviceId) ||
                (serverCartOperationId &&
                    (serverCartOperationId === window.AppState.pendingCartOperationId ||
                     serverCartOperationId === window.AppState.lastAcknowledgedCartOperationId ||
                     serverCartOperationId === window.AppState.lastSubmittedCartOperationId ||
                     isKnownOwnCartOperation(serverCartOperationId)));
            const isExternalCartUpdate = !isOwnCartEcho &&
                (!serverCartDeviceId || !currentDeviceId || serverCartDeviceId !== currentDeviceId);

            // Skip session listener cart overwrites when we have pending unsynced local mutations
            const hasUnsyncedLocalMutations = (window._localCartVersion || 0) > (window._lastSyncedCartVersion || 0);

            if (!hasUnsyncedLocalMutations) {
                if (isCartEqual(localCart, serverCart)) {
                    dismissCartConflictBanner();
                } else if (!doc.metadata.hasPendingWrites) {
                    const isStalePreSubmitEcho = isOwnCartEcho &&
                        window.AppState.lastSubmittedCartOperationId &&
                        serverCartOperationId &&
                        serverCartOperationId !== window.AppState.lastSubmittedCartOperationId &&
                        localCart.length === 0 &&
                        serverCart.length > 0;
                    if (isStalePreSubmitEcho) {
                        dismissCartConflictBanner();
                    } else if (isOwnCartEcho) {
                        window.AppState.cart = serverCart;
                        window.AppState.hasUnsavedCartChanges = false;
                        window.AppState.lastAcknowledgedCartOperationId =
                            serverCartOperationId || window.AppState.lastAcknowledgedCartOperationId;
                        rememberOwnCartOperation(serverCartOperationId);
                        updateCartUI();
                        dismissCartConflictBanner();
                        if (typeof renderMenu === 'function') {
                            renderMenu(document.getElementById('menu-search')?.value || '', true);
                        }
                    } else if (cur !== 'cart' && cur !== 'checkout' && cur !== 'tracker') {
                        if (window.AppState.hasUnsavedCartChanges && isExternalCartUpdate) {
                            const merged = mergeCarts(localCart, serverCart, true);
                            window.AppState.cart = merged;
                            window.AppState.hasUnsavedCartChanges = true; // KEEP changes as unsaved
                            updateCartUI();
                            if (typeof renderMenu === 'function') {
                                renderMenu(document.getElementById('menu-search')?.value || '', true);
                            }
                            showToast('🛒 Cart automatically merged with other table guests.', 'success', 3500);
                            if (typeof _doSyncCart === 'function') {
                                _doSyncCart();
                            }
                        } else {
                            window.AppState.cart = serverCart;
                            window.AppState.hasUnsavedCartChanges = false;
                            updateCartUI();
                            if (typeof renderMenu === 'function') {
                                renderMenu(document.getElementById('menu-search')?.value || '', true);
                            }
                            dismissCartConflictBanner();
                            if (isExternalCartUpdate) {
                                showToast('🛒 Table cart updated by another guest.', 'info', 3000);
                            }
                        }
                    } else if (isExternalCartUpdate && localCart.length > 0) {
                        showCartConflictBanner(serverCart);
                    }
                }
            }

            // Reset session reconnect attempts on successful snapshot
            _sessionReconnectAttempt = 0;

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

            // Handle session status transitions
            if (data.status === 'waiting_payment' && cur === 'tracker') {
                updateBillRequestedUI(true);
            } else {
                updateBillRequestedUI(false);
            }

            // C1/C7: staff closed session (could be with or without payment)
            if (data.status === 'closed' && !paymentAnimationTriggered) {
                paymentAnimationTriggered = true;
                staffClosedSession = true;

                // Check if at least one order was actually paid
                const orderIds = data.orderIds || [];
                const closeReason = String(data.closeReason || data.closedReason || '').toLowerCase();
                const anyPaid  = closeReason === 'payment_collected' ||
                    orderIds.some(id => liveOrders[id]?.paymentStatus === 'paid');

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

        }, err => {
            console.error('Session listener error:', err);
            // Exponential backoff reconnect
            if (!paymentAnimationTriggered) {
                _sessionReconnectAttempt++;
                const delay = Math.min(60000, 3000 * Math.pow(2, Math.min(4, _sessionReconnectAttempt - 1)));
                console.log(`[QR] Reconnecting session listener in ${delay}ms (attempt ${_sessionReconnectAttempt})...`);
                if (_reconnectTimer) clearTimeout(_reconnectTimer);
                _reconnectTimer = setTimeout(() => {
                    _reconnectTimer = null;
                    if (window.AppState.session?.id) {
                        startSessionListener(window.AppState.session.id);
                    }
                }, delay);
            }
        });
}

// ─── Cancellation Reason Normalization ────────────────────────────────────────
function getCancellationReason(order) {
    if (!order) return '';
    if (order.cancellationReason) return order.cancellationReason;
    if (order.cancelReason) return order.cancelReason;
    if (order.rejectionReason) return order.rejectionReason;
    if (order.orderCancellationReason) return order.orderCancellationReason;
    if (order.cancelledReason) return order.cancelledReason;
    if (order.cancellation && typeof order.cancellation === 'object') {
        if (order.cancellation.reason) return order.cancellation.reason;
    }
    return '';
}

// ─── Per-Order Listener ───────────────────────────────────────────────────────
function getNormalizedOrderStatus(order) {
    if (!order) return 'pending';
    const rawStatus = String(order.status || '').toLowerCase().trim();
    if (['cancelled', 'canceled', 'void', 'voided', 'failed', 'rejected', 'forcecleared'].includes(rawStatus)) {
        return 'cancelled';
    }
    if (['completed', 'closed', 'delivered', 'collected'].includes(rawStatus)) {
        return 'completed';
    }
    let raw = order.orderStatus || order.status || 'pending';
    raw = String(raw).toLowerCase().trim();
    if (raw === 'placed') return 'pending';
    // Map POS-internal routing status to 'pending' so the customer
    // never sees a frozen tracker while the kitchen assigns the order.
    if (raw === 'needsassignment' || raw === 'needs_assignment') return 'pending';
    if (raw === 'ready') return 'prepared';
    if (['cancelled', 'canceled', 'void', 'voided', 'failed', 'rejected'].includes(raw)) {
        return 'cancelled';
    }
    return raw;
}

function startOrderListener(orderId) {
    const unsub = db.collection('Orders').doc(orderId)
        .onSnapshot(doc => {
            if (!doc.exists) return;
            const data  = { id: doc.id, ...doc.data() };
            const prev  = liveOrders[orderId];
            liveOrders[orderId] = data;

            const prevStatus = getNormalizedOrderStatus(prev);
            const currentStatus = getNormalizedOrderStatus(data);

            const paymentChangedToPaid = data.paymentStatus === 'paid' &&
                (!prev || prev.paymentStatus !== 'paid');
            const statusChanged = prev && prevStatus !== currentStatus;

            if (paymentChangedToPaid && !paidNoticeShownForOrders.has(orderId)) {
                paidNoticeShownForOrders.add(orderId);
                if (!isQrOrderClosedForSession(data)) {
                    showToast('✅ Payment received. We will keep tracking your order until it is served.', 'success', 4500);
                }
            }

            // Close only when every non-cancelled order is actually session-closed.
            // Paid-before-served QR dine-in orders must remain trackable.
            // Only auto-close if there is at least one successful order in the session.
            const session = window.AppState.session;
            const orderIds = (session && session.orderIds) || [];
            const hasAnySuccessfulOrder = orderIds.some(id => {
                const o = liveOrders[id];
                if (!o) return false;
                const oStatus = getNormalizedOrderStatus(o);
                const oPayment = String(o.paymentStatus || '').toLowerCase();
                return oPayment === 'paid' || ['completed', 'delivered', 'served'].includes(oStatus);
            });

            if (!paymentAnimationTriggered &&
                (paymentChangedToPaid || statusChanged) &&
                allSessionOrdersClosedForCustomer() &&
                hasAnySuccessfulOrder) {
                paymentAnimationTriggered = true;
                showPaymentAnimation(() => {
	                    functions.httpsCallable('closeQrSession')({
	                        sessionId: session.id,
	                        deviceId: localStorage.getItem('qr_device_id') || '',
	                        reason: 'payment_collected',
	                    }).catch(e => console.warn('Auto-close error:', e));
                    tearDownListeners();
                    showScreen('closed');
                });
            }

            // If ALL orders are cancelled and none were paid or served, the QR
            // session should stay open so the customer can place a new order.
            // Do NOT tear down listeners or close the session in this case.
            if (!paymentAnimationTriggered &&
                statusChanged &&
                orderIds.length > 0 &&
                !hasAnySuccessfulOrder &&
                allSessionOrdersClosedForCustomer() &&
                orderIds.every(id => liveOrders[id] && getNormalizedOrderStatus(liveOrders[id]) === 'cancelled')) {
                const allCancelReason = getCancellationReason(liveOrders[orderId]);
                showToast(
                    allCancelReason
                        ? `❌ Order cancelled: ${allCancelReason}`
                        : '❌ Your order was cancelled. You can place a new order.',
                    'error', 5500
                );
                // Send customer back to the menu to reorder — session stays open.
                showScreen('menu');
                return;
            }

            // Status change toast notifications — include reason for cancellations.
            if (statusChanged) {
                if (currentStatus === 'cancelled') {
                    const cancelReason = getCancellationReason(liveOrders[orderId]);
                    showToast(
                        cancelReason
                            ? `❌ Order cancelled: ${cancelReason}`
                            : '❌ Your order has been cancelled.',
                        'error', 5000
                    );
                } else {
                    const statusMessages = {
                        'accepted':  '✅ Order confirmed by the kitchen!',
                        'preparing': '👨‍🍳 Your food is being prepared!',
                        'prepared':  '🔔 Your food is ready!',
                        'served':    '🍽️ Your food has been served! Enjoy!',
                    };
                    const msg = statusMessages[currentStatus];
                    if (msg) showToast(msg, 'success', 4000);
                }
            }

            // Reset order reconnect attempts on snapshot success
            _orderReconnectAttempts[orderId] = 0;
            renderTrackerOrders();
        }, err => {
            console.error(`Order listener error (${orderId}):`, err);
            const attempts = (_orderReconnectAttempts[orderId] || 0) + 1;
            _orderReconnectAttempts[orderId] = attempts;
            const delay = Math.min(60000, 3000 * Math.pow(2, Math.min(4, attempts - 1)));
            console.log(`[QR] Reconnecting order listener for ${orderId} in ${delay}ms (attempt ${attempts})...`);
            setTimeout(() => {
                if (trackedOrderIds.has(orderId) && !paymentAnimationTriggered) {
                    startOrderListener(orderId);
                }
            }, delay);
        });

    orderUnsubscribes.push(unsub);
}

function isQrOrderClosedForSession(order) {
    const status = getNormalizedOrderStatus(order);
    const paymentStatus = String(order?.paymentStatus || '').toLowerCase();
    const foodDelivered = ['served', 'delivered', 'completed', 'collected', 'closed'].includes(status);
    
    if (status === 'cancelled') {
        return true;
    }
    if (['paid', 'collected', 'settled'].includes(paymentStatus) && !foodDelivered) {
        return false;
    }
    if (['paid', 'collected', 'settled', 'closed', 'completed', 'delivered'].includes(status)) {
        return true;
    }
    return ['paid', 'collected', 'settled'].includes(paymentStatus);
}

function allSessionOrdersClosedForCustomer() {
    const session = window.AppState.session;
    const orderIds = (session && session.orderIds) || [];
    if (!session || orderIds.length === 0) return false;
    return orderIds.every(id => liveOrders[id] && isQrOrderClosedForSession(liveOrders[id]));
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
    pending:   { translationKey:'statusPlaced',    icon:'🕐', color:'#FF9500' },
    accepted:  { translationKey:'statusConfirmed', icon:'✅', color:'#34C759' },
    preparing: { translationKey:'statusPreparing', icon:'👨‍🍳', color:'#007AFF' },
    prepared:  { translationKey:'statusReady',     icon:'🔔', color:'#AF52DE' },
    served:    { translationKey:'statusServed',    icon:'🍽️', color:'#32ADE6' },
    completed: { translationKey:'statusServed',    icon:'🍽️', color:'#32ADE6' },
    cancelled: { translationKey:'statusCancelled', icon:'❌', color:'#FF3B30' },
};

function renderTrackerOrders() {
    const session  = window.AppState.session;
    const allOrderIds = (session && session.orderIds) || [];
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');
    const el       = document.getElementById('tracker-items');
    if (!el) return;

    // ── Filter out terminal orders (paid + closed) that belong to PREVIOUS sessions.
    // These are orders whose paymentStatus is 'paid' AND whose status is a terminal
    // state (completed/delivered/collected/closed). They should not appear as active
    // orders in the tracker because they've already been settled and a new session
    // might be in progress. Cancelled orders are always shown (for reorder UX).
    const orderIds = allOrderIds.filter(id => {
        const order = liveOrders[id];
        if (!order) return true; // keep unknown orders (listener will populate)
        const normStatus = getNormalizedOrderStatus(order);
        const payStatus = String(order.paymentStatus || '').toLowerCase();
        // Hide if paid AND in a fully terminal state (not just served)
        const isTerminalPaid =
            payStatus === 'paid' &&
            ['completed', 'delivered', 'collected', 'closed'].includes(normStatus);
        return !isTerminalPaid;
    });

    if (orderIds.length === 0) {
        el.innerHTML = `<div class="tracker-empty">Your orders will appear here once placed.</div>`;
        updateTrackerProgressBar('pending');
        return;
    }

    let html = '';
    let overallStatus = 'pending';
    
    const activeOrders = orderIds.map(id => liveOrders[id]).filter(o => o && getNormalizedOrderStatus(o) !== 'cancelled');
    if (activeOrders.length > 0) {
        let minRank = Infinity;
        activeOrders.forEach(o => {
            const status = getNormalizedOrderStatus(o);
            const rank = STATUS_RANK[status] ?? 0;
            if (rank < minRank) {
                minRank = rank;
                overallStatus = status;
            }
        });
    }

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

        const status = getNormalizedOrderStatus(order);
        const info   = STATUS_LABELS[status] || STATUS_LABELS.pending;
        const rank   = STATUS_RANK[status] ?? 0;

        const isPaid = order.paymentStatus === 'paid';
        const items  = order.items || [];
        const isServedOrClosed = ['prepared', 'served', 'completed', 'paid', 'collected', 'closed'].includes(status);

        // Determine which items are "already served/sent" and which are newly added.
        // Primary signal: isSent === true (set by the backend on append).
        // Secondary signal: addOnRound — items with an earlier addOnRound than the
        // latest round are treated as sent, covering cases where isSent may not be
        // set (e.g., original items placed before the first add-on).
        const maxAddOnRound = Math.max(0, ...items.map(i => i.addOnRound || 0));
        const sentItems = items.filter(i =>
            i.isSent === true ||
            (maxAddOnRound > 0 && !i.isAddOn && (i.addOnRound || 0) < maxAddOnRound)
        );
        const newItems = items.filter(i => !sentItems.includes(i));
        const showSplit = sentItems.length > 0 && newItems.length > 0;

        const renderItemRows = (arr, crossed) => arr.map(item => {
            const itemStatus = String(item.status || item.itemStatus || '').toLowerCase().trim();
            const isItemCancelled = ['cancelled', 'canceled', 'void', 'voided', 'rejected'].includes(itemStatus) || item.isVoided === true || item.isCancelled === true;
            
            const tot    = (item.total || (item.price || 0) * (item.quantity || 1));
            // Also explicitly consider items completed if the order is prepared or served.
            const isItemCompleted = item.kdsCompleted === true || item.completed === true || isServedOrClosed;
            const isCrossed = crossed || isItemCancelled || isItemCompleted;
            const xStyle = isCrossed ? ' style="opacity:0.4;text-decoration:line-through;"' : '';
            // P3: escape item name to prevent XSS
            const safeName = escapeHtml(item.name || '');
            const cancelLabel = isItemCancelled ? ` <span class="item-cancelled-label">(${window.t('cancelled') || 'Cancelled'})</span>` : '';
            
            return `<div class="tracker-item-row"${xStyle}>
                <span class="tracker-item-qty">${window.tNum(item.quantity)}×</span>
                <span class="tracker-item-name">${safeName}${cancelLabel}</span>
                <span class="tracker-item-price">${currency} ${window.tNum(tot.toFixed(2))}</span>
            </div>`;
        }).join('');

        const itemsHtml = isServedOrClosed
            ? renderItemRows(items, true)
            : showSplit
            ? `${renderItemRows(sentItems, false)}
               <div class="addon-divider">${window.t('additionalItems')}</div>
               ${renderItemRows(newItems, false)}`
            : renderItemRows(items, false);

        const paidBadge = isPaid ? `<span class="paid-badge">PAID ✓</span>` : '';
        const cancelReason = status === 'cancelled'
            ? escapeHtml(getCancellationReason(order))
            : '';
        const cancelReasonHtml = cancelReason
            ? `<div class="order-cancel-reason">Reason: ${cancelReason}</div>`
            : '';

        html += `<div class="order-card${status === 'cancelled' ? ' cancelled-card' : ''}">
            <div class="order-card-header">
                <span class="order-number">${window.t('orderNumPrefix')}${window.tNum(orderNum)}${paidBadge}</span>
                <span class="order-status-badge" style="background:${info.color}20;color:${info.color};">
                    ${info.icon} ${window.t(info.translationKey)}
                </span>
            </div>
            <div class="order-card-items">${itemsHtml}</div>
            <div class="order-card-footer">
                <span class="order-card-total">${currency} ${window.tNum((order.totalAmount || 0).toFixed(2))}</span>
            </div>
            ${cancelReasonHtml}
        </div>`;
    });

    const allLoaded = orderIds.every(id => !!liveOrders[id]);
    const allCancelled = allLoaded && orderIds.length > 0 &&
        orderIds.every(id => getNormalizedOrderStatus(liveOrders[id]) === 'cancelled');
    
    // Toggle Reorder Button in Tracker Actions
    const hasCancelledOrder = orderIds.some(id => liveOrders[id] && getNormalizedOrderStatus(liveOrders[id]) === 'cancelled');
    const sessionStatus = String((session && session.status) || '').toLowerCase();
    const canContinue = !['closed', 'completed', 'expired'].includes(sessionStatus);
    const reorderBtn = document.getElementById('reorder-btn');
    if (reorderBtn) {
        reorderBtn.style.display = (hasCancelledOrder && canContinue) ? 'block' : 'none';
    }

    if (allCancelled) {
        html += `<div class="tracker-empty cancelled-session-note">
            <strong>All current orders were cancelled.</strong>
            <span>${canContinue ? 'You can adjust your cart and place a new order.' : 'Please ask staff if you need help.'}</span>
            ${canContinue ? '<button class="secondary-btn" type="button" onclick="showScreen(\'menu\')">Back to menu</button>' : ''}
        </div>`;
        overallStatus = 'cancelled';
    }

    // DEV MODE: Add Simulate Payment Button (only on localhost)
    const isLocalHost = window.location.hostname === 'localhost' || window.location.hostname === '127.0.0.1';
    if (isLocalHost && window.AppState.params.token === 'dev-token' && orderIds.length > 0) {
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

// ─── Bill Requested UI ────────────────────────────────────────────────────────
function updateBillRequestedUI(show) {
    const badge = document.getElementById('bill-requested-badge');
    const billBtn = document.getElementById('request-bill-btn');
    if (badge) badge.style.display = show ? 'flex' : 'none';
    if (billBtn) {
        if (show) {
            billBtn.disabled = true;
            if (billBtn.querySelector('span')) {
                billBtn.querySelector('span').textContent = window.t('billRequestedToast') || 'Bill Requested';
            }
            billBtn.classList.add('service-btn-active');
        } else {
            billBtn.disabled = false;
            billBtn.style.opacity = '1';
            billBtn.classList.remove('service-btn-active', 'service-btn-cooldown');
            if (billBtn.querySelector('span')) {
                billBtn.querySelector('span').textContent = window.t('requestBill') || 'Request Bill';
            }
        }
    }
}

// Helper for persisting service request cooldowns across page reloads (keyed by sessionId)
function getStoredServiceCooldown(type) {
    try {
        const sessionId = window.AppState.session?.id || 'default';
        const val = sessionStorage.getItem(`qr_svc_cooldown_${sessionId}_${type}`);
        return val ? parseInt(val, 10) || 0 : 0;
    } catch (_) {
        return 0;
    }
}
function setStoredServiceCooldown(type, timestamp) {
    try {
        const sessionId = window.AppState.session?.id || 'default';
        sessionStorage.setItem(`qr_svc_cooldown_${sessionId}_${type}`, String(timestamp));
    } catch (_) {}
}

const serviceRequestState = {
    call_waiter:  { lastSentAt: getStoredServiceCooldown('call_waiter'), cooldownTimer: null, inFlight: false },
    request_bill: { lastSentAt: getStoredServiceCooldown('request_bill'), cooldownTimer: null, inFlight: false },
};

async function requestService(type) {
    console.log(`[QR] requestService called: type=${type}`);

    const state = serviceRequestState[type];

    // Guard: prevent double-tap while in flight
    if (state.inFlight) {
        console.log('[QR] Request already in flight, ignoring');
        return;
    }

    if (!window.AppState.session) {
        showToast(window.t('sessionNotFound') || 'Session not found. Please refresh.', 'error');
        return;
    }

    // Check connectivity
    if (!navigator.onLine) {
        showToast(window.t('offlineError') || 'You are offline. Please check your connection.', 'warning');
        return;
    }

    const now = Date.now();
    const cooldownMs = 30000;

    // Check cooldown
    if (state.lastSentAt && now - state.lastSentAt < cooldownMs) {
        const secsLeft = Math.ceil((cooldownMs - (now - state.lastSentAt)) / 1000);
        showToast((window.t('waiterCooldownWarning') || 'Please wait {secs}s before sending another request.').replace('{secs}', secsLeft), 'warning');
        return;
    }

    // For bill request, check if there are any orders
    if (type === 'request_bill') {
        const orderIds = window.AppState.session.orderIds || [];
        if (orderIds.length === 0) {
            showToast(window.t('noOrdersWarning') || 'You haven\'t placed any orders yet.', 'warning');
            return;
        }
        if ((window.AppState.cart || []).length > 0) {
            showToast(window.t('cartItemsWarning') || 'Please place or remove the items in your cart before requesting the bill.', 'warning', 4500);
            if (typeof updateCartUIImmediate === 'function') updateCartUIImmediate();
            showScreen('cart');
            return;
        }
    }

    // Show confirmation dialog (with timeout safety)
    let confirmed = false;
    try {
        confirmed = await showServiceConfirmation(type);
    } catch (dialogErr) {
        console.error('[QR] Confirmation dialog error:', dialogErr);
        // Fallback: treat as confirmed if dialog itself broke
        confirmed = true;
    }
    if (!confirmed) return;

    const btnId = type === 'call_waiter' ? 'call-waiter-btn' : 'request-bill-btn';
    const btn   = document.getElementById(btnId);
    const spanEl = btn?.querySelector('span');
    const originalText = type === 'call_waiter' ? (window.t('callWaiter') || 'Call Waiter') : (window.t('requestBill') || 'Request Bill');

    // Visual loading state
    state.inFlight = true;
    if (btn) { btn.disabled = true; btn.style.opacity = '0.8'; }
    if (spanEl) spanEl.textContent = type === 'call_waiter' ? 'Calling...' : 'Requesting...';

    try {
        console.log(`[QR] Calling createServiceRequest: sessionId=${window.AppState.session.id}, type=${type}`);
        // Log functions state for debugging
        console.log('[QR] Functions object state:', { 
            exists: !!functions, 
            type: typeof functions 
        });

        const result = await functions.httpsCallable('createServiceRequest')({
            sessionId: window.AppState.session.id,
            type,
            message: '',
            deviceId: localStorage.getItem('qr_device_id') || ''
        });
        console.log('[QR] createServiceRequest success:', result?.data);

        if (type === 'request_bill') {
            window.AppState.session.status = 'waiting_payment';
        }

        state.lastSentAt = Date.now();
        setStoredServiceCooldown(type, state.lastSentAt);
        showToast(
            type === 'call_waiter'
                ? (window.t('waiterCalled') || '🔔 A waiter has been notified!')
                : (window.t('billRequestedToast') || '💳 Bill is being prepared. Please wait.'),
            'success', 4000
        );

        // Start countdown UI
        startServiceCooldown(type, btnId, cooldownMs);

    } catch (err) {
        console.error('[QR] Service request failed:', err);
        console.error('[QR] Error properties:', {
            code: err?.code,
            message: err?.message,
            details: err?.details,
            stack: err?.stack
        });

        const code = err?.code || '';
        let userMsg = 'Request failed. Please try again.';
        
        if (code === 'functions/resource-exhausted' || code === 'resource-exhausted') {
            userMsg = 'Too many requests. Please wait a moment.';
        } else if (code === 'functions/not-found' || code === 'not-found') {
            userMsg = 'Session not found. Please refresh the page.';
        } else if (code === 'functions/failed-precondition' || code === 'failed-precondition') {
            userMsg = err?.message || 'This request cannot be sent yet.';
        } else if (code === 'functions/invalid-argument' || code === 'invalid-argument') {
            userMsg = 'Please refresh the QR page and try again.';
        } else if (code === 'functions/unavailable' || code === 'unavailable') {
            userMsg = 'Could not send the request right now. Please try again.';
        } else if (code === 'functions/unauthenticated' || code === 'unauthenticated') {
            userMsg = 'Authentication error. Please refresh the page.';
        } else if (err?.message && !/internal/i.test(err.message)) {
            userMsg = err.message;
        }
        
        showToast(userMsg, 'error', 5000);
        if (btn) { btn.disabled = false; btn.style.opacity = '1'; }
        if (spanEl) spanEl.textContent = originalText;
    } finally {
        state.inFlight = false;
    }
}

function startServiceCooldown(type, btnId, cooldownMs) {
    const btn = document.getElementById(btnId);
    if (!btn) return;

    const state = serviceRequestState[type];
    const spanEl = btn.querySelector('span');
    const originalText = type === 'call_waiter' ? (window.t('callWaiter') || 'Call Waiter') : (window.t('requestBill') || 'Request Bill');

    // Clear any existing timer
    if (state.cooldownTimer) clearInterval(state.cooldownTimer);

    const updateCountdown = () => {
        const elapsed = Date.now() - state.lastSentAt;
        const remaining = Math.max(0, cooldownMs - elapsed);
        const secs = Math.ceil(remaining / 1000);

        if (remaining <= 0) {
            clearInterval(state.cooldownTimer);
            state.cooldownTimer = null;
            btn.disabled = false;
            btn.style.opacity = '1';
            if (spanEl) spanEl.textContent = originalText;
            btn.classList.remove('service-btn-cooldown');
            return;
        }

        if (spanEl) spanEl.textContent = `${originalText} (${secs}s)`;
        btn.classList.add('service-btn-cooldown');
    };

    updateCountdown();
    state.cooldownTimer = setInterval(updateCountdown, 1000);
}

function showServiceConfirmation(type) {
    return new Promise((resolve) => {
        const dialog = document.getElementById('service-confirm-dialog');
        if (!dialog) {
            console.warn('[QR] service-confirm-dialog not found, auto-confirming');
            resolve(true);
            return;
        }

        const title = dialog.querySelector('.confirm-title');
        const msg = dialog.querySelector('.confirm-message');
        const icon = dialog.querySelector('.confirm-icon');
        const confirmBtn = dialog.querySelector('.confirm-yes');
        const cancelBtn = dialog.querySelector('.confirm-no');
        const overlay = dialog.querySelector('.confirm-overlay');

        // Safety: if dialog elements are missing, auto-confirm
        if (!confirmBtn || !cancelBtn) {
            console.warn('[QR] Confirm/cancel buttons missing, auto-confirming');
            resolve(true);
            return;
        }

        if (type === 'call_waiter') {
            if (icon) icon.textContent = '🔔';
            if (title) title.textContent = window.t('callWaiterTitle') || 'Call a Waiter?';
            if (msg) msg.textContent = window.t('callWaiterMsg') || 'A waiter will be notified and will come to your table shortly.';
        } else {
            if (icon) icon.textContent = '💳';
            if (title) title.textContent = window.t('requestBillTitle') || 'Request Bill?';
            if (msg) msg.textContent = window.t('requestBillMsg') || 'Your bill will be prepared and a waiter will bring it to your table.';
        }

        if (confirmBtn) confirmBtn.textContent = window.t('confirm') || 'Confirm';
        if (cancelBtn) cancelBtn.textContent = window.t('cancel') || 'Cancel';

        dialog.style.display = 'flex';
        document.body.style.overflow = 'hidden';

        let resolved = false;

        const cleanup = (result) => {
            if (resolved) return; // Prevent double-resolve
            resolved = true;
            dialog.style.display = 'none';
            document.body.style.overflow = '';
            confirmBtn.removeEventListener('click', onConfirm);
            cancelBtn.removeEventListener('click', onCancel);
            if (overlay) overlay.removeEventListener('click', onCancel);
            clearTimeout(safetyTimeout);
            resolve(result);
        };

        const onConfirm = () => cleanup(true);
        const onCancel = () => cleanup(false);

        confirmBtn.addEventListener('click', onConfirm);
        cancelBtn.addEventListener('click', onCancel);
        if (overlay) overlay.addEventListener('click', onCancel);

        // Safety timeout: auto-cancel after 8s if dialog is stuck
        const safetyTimeout = setTimeout(() => {
            console.warn('[QR] Service confirmation dialog timed out after 8s');
            cleanup(false);
        }, 8000);
    });
}

// Attach button listeners with safety checks
try {
    const callWaiterBtn = document.getElementById('call-waiter-btn');
    const requestBillBtn = document.getElementById('request-bill-btn');
    if (callWaiterBtn) {
        callWaiterBtn.addEventListener('click', () => requestService('call_waiter'));
    } else {
        console.warn('[QR] call-waiter-btn not found in DOM');
    }
    if (requestBillBtn) {
        requestBillBtn.addEventListener('click', () => requestService('request_bill'));
    } else {
        console.warn('[QR] request-bill-btn not found in DOM');
    }
} catch (btnErr) {
    console.error('[QR] Failed to attach service request listeners:', btnErr);
}

// ─── Visibility Change Handler ────────────────────────────────────────────────
// Re-sync session data when user returns from background (lock screen, tab switch)
document.addEventListener('visibilitychange', () => {
    if (document.visibilityState !== 'visible') return;
    if (!window.AppState.session?.id) return;
    if (paymentAnimationTriggered) return;

    console.log('[QR] Tab regained focus — re-syncing...');

    // Force sync cart if on menu/cart screen
    const cur = getCurrentScreen();
    if ((cur === 'menu' || cur === 'cart') && window.AppState.cart.length > 0) {
        _doSyncCart();
    }

    // Refresh menu items availability
    if (typeof refreshMenuAvailability === 'function') {
        refreshMenuAvailability();
    }

    // Resubscribe session listener in case it went stale/silent
    if (!sessionUnsubscribe) {
        startSessionListener(window.AppState.session.id);
    }

    // Touch session to keep it alive through the same server-owned path.
    updateQrSession('touch_activity').catch(err => console.warn('Activity touch failed:', err));
});

// ─── Helper ───────────────────────────────────────────────────────────────────
function getCurrentScreen() {
    for (const id of SCREEN_IDS) {
        const el = document.getElementById(`${id}-screen`);
        if (el && el.style.display !== 'none') return id;
    }
    return 'loading';
}

// ─── Reorder Previous Items functionality ──────────────────────────────────────
window.reorderPreviousItems = function() {
    const session = window.AppState.session;
    const orderIds = (session && session.orderIds) || [];
    if (orderIds.length === 0) return;

    let itemsToReorder = [];
    orderIds.forEach(id => {
        const order = liveOrders[id];
        if (order && Array.isArray(order.items)) {
            const orderStatus = getNormalizedOrderStatus(order);
            if (orderStatus !== 'cancelled') return; // skip served/completed orders
            
            order.items.forEach(item => {
                itemsToReorder.push(item);
            });
        }
    });

    if (itemsToReorder.length === 0) {
        showToast('No items to reorder.', 'warning');
        return;
    }

    // Map fields back to cart item format using current menu prices if available (H1 fix)
    const menuItems = (window.AppState.menu && Array.isArray(window.AppState.menu.items)) ? window.AppState.menu.items : [];
    const newCart = itemsToReorder.map(item => {
        const itemId = item.itemId || item.id;
        const menuItem = menuItems.find(m => m.id === itemId);
        const currentPrice = menuItem ? (menuItem.discountedPrice || menuItem.price || menuItem.basePrice || 0) : (item.price || 0);
        return {
            itemId: itemId,
            name: item.name || (menuItem ? menuItem.name : ''),
            name_ar: item.name_ar || (menuItem ? menuItem.name_ar : ''),
            price: currentPrice,
            quantity: item.quantity || 1,
            specialInstructions: item.specialInstructions || item.notes || '',
            modifiers: item.modifiers || item.addons || [],
        };
    });

    // Merge newCart into existing cart instead of wiping it
    if (!window.AppState.cart) {
        window.AppState.cart = [];
    }
    
    newCart.forEach(newItem => {
        if (typeof calculateCartTotals === 'function' && calculateCartTotals().totalItems + (newItem.quantity || 1) > 50) {
            showToast(window.t('cartFullLimit') || 'Cart cannot exceed 50 items. Some items skipped.', 'warning');
            return;
        }
        const existingIdx = window.AppState.cart.findIndex(c => 
            (c.itemId || c.id) === newItem.itemId &&
            c.specialInstructions === newItem.specialInstructions &&
            JSON.stringify(c.modifiers) === JSON.stringify(newItem.modifiers)
        );
        if (existingIdx >= 0) {
            window.AppState.cart[existingIdx].quantity = Math.min(20, (window.AppState.cart[existingIdx].quantity || 0) + (newItem.quantity || 1));
        } else {
            window.AppState.cart.push(newItem);
        }
    });

    if (typeof syncCart === 'function') {
        syncCart();
    }
    showToast('🛒 Items added back to your cart!', 'success');
    showScreen('cart');
};

// ─── Pull to Refresh on Tracker ──────────────────────────────────────────────
function initPullToRefresh() {
    const trackerScreen = document.getElementById('tracker-screen');
    if (!trackerScreen) return;

    let touchStartY = 0;
    let touchMoveY = 0;
    let isDragging = false;

    // Create a pull indicator element if it doesn't exist
    let pullIndicator = document.getElementById('tracker-pull-indicator');
    if (!pullIndicator) {
        pullIndicator = document.createElement('div');
        pullIndicator.id = 'tracker-pull-indicator';
        pullIndicator.style.cssText = 'height: 0px; overflow: hidden; display: flex; align-items: center; justify-content: center; font-size: 13px; color: var(--text-secondary); transition: height 0.15s ease; font-weight: 600; background: var(--bg-main); border-bottom: 1px solid var(--border);';
        pullIndicator.innerHTML = `<span class="offline-spinner" style="margin-inline-end:8px; display:none;"></span><span class="pull-text">${window.t('pullToRefresh') || 'Pull down to refresh'}</span>`;
        
        // Insert below tracker-header
        const header = trackerScreen.querySelector('.tracker-header');
        if (header) {
            header.after(pullIndicator);
        }
    }

    trackerScreen.addEventListener('touchstart', (e) => {
        if (trackerScreen.scrollTop === 0) {
            touchStartY = e.touches[0].clientY;
            isDragging = true;
        }
    }, { passive: true });

    trackerScreen.addEventListener('touchmove', (e) => {
        if (!isDragging) return;
        touchMoveY = e.touches[0].clientY;
        const diff = touchMoveY - touchStartY;

        if (diff > 0) {
            const height = Math.min(80, diff * 0.4);
            pullIndicator.style.height = `${height}px`;
            
            const textEl = pullIndicator.querySelector('.pull-text');
            if (height >= 50) {
                textEl.textContent = window.t('releaseToRefresh') || 'Release to refresh';
            } else {
                textEl.textContent = window.t('pullToRefresh') || 'Pull down to refresh';
            }
        }
    }, { passive: true });

    trackerScreen.addEventListener('touchend', async () => {
        if (!isDragging) return;
        isDragging = false;
        const diff = touchMoveY - touchStartY;
        
        if (diff > 120) {
            pullIndicator.style.height = '50px';
            const spinner = pullIndicator.querySelector('.offline-spinner');
            const textEl = pullIndicator.querySelector('.pull-text');
            if (spinner) spinner.style.display = 'inline-block';
            textEl.textContent = window.t('refreshing') || 'Refreshing...';

            if (window.AppState.session?.id) {
                try {
                    await updateQrSession('touch_activity');
                    const orderIds = window.AppState.session.orderIds || [];
                    const promises = orderIds.map(async id => {
                        const doc = await db.collection('Orders').doc(id).get();
                        if (doc.exists) {
                            liveOrders[id] = { id: doc.id, ...doc.data() };
                        }
                    });
                    await Promise.all(promises);
                    renderTrackerOrders();
                    showToast('🔄 Order status updated', 'success', 2000);
                } catch (err) {
                    console.error('Manual refresh failed:', err);
                }
            }

            setTimeout(() => {
                pullIndicator.style.height = '0px';
                if (spinner) spinner.style.display = 'none';
            }, 600);
        } else {
            pullIndicator.style.height = '0px';
        }
        
        touchStartY = 0;
        touchMoveY = 0;
    });
}

document.addEventListener('DOMContentLoaded', initPullToRefresh);
