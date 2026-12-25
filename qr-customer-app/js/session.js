// js/session.js — Production-grade session + tracker management
// Robust: handles offline, visibility change, reconnection, table transfer, service requests

let sessionUnsubscribe = null;
const orderUnsubMap = {};          // orderId → unsubscribe fn
const orderReconnectTimers = {};   // orderId → timeout id
const trackedOrderIds = new Set();
const liveOrders = {};             // orderId → latest order data
let _reconnectTimer = null;
let _sessionReconnectAttempt = 0;
const _orderReconnectAttempts = {};
let _lastKnownTableId = null;
let _lastKnownTransferOpId = null;
let _selectedBillPaymentMethod = 'cash';

// Helper to merge two carts (local and server) without silently dropping
// other guests' newly added items.
function mergeCarts(cartA, cartB, preferLocalQuantity = false) {
    const merged = [];
    const itemsMatch = (item1, item2) => {
        const id1 = item1.itemId || item1.id || '';
        const id2 = item2.itemId || item2.id || '';
        if (id1 !== id2) return false;

        const note1 = String(item1.specialInstructions || item1.notes || '').trim();
        const note2 = String(item2.specialInstructions || item2.notes || '').trim();
        if (note1 !== note2) return false;

        return window.canonicalizeModifiers(item1.modifiers || item1.addons) ===
               window.canonicalizeModifiers(item2.modifiers || item2.addons);
    };

    (cartA || []).forEach(item => {
        merged.push({ ...item });
    });

    (cartB || []).forEach(serverItem => {
        const localMatch = merged.find(localItem => itemsMatch(localItem, serverItem));
        if (localMatch) {
            localMatch.quantity = preferLocalQuantity
                ? Math.max(1, Math.min(20, localMatch.quantity || 1))
                : Math.max(1, Math.min(20, serverItem.quantity || localMatch.quantity || 1));
        } else {
            merged.push({
                ...serverItem,
                lineId: serverItem.lineId || `line_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`,
            });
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
        const note = String(item.specialInstructions || item.notes || '').trim();
        const mods = window.canonicalizeModifiers(item.modifiers || item.addons);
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
    if (Array.isArray(pendingServerCart)) {
        const merged = mergeCarts(window.AppState.cart || [], pendingServerCart, false);
        window.AppState.cart = merged;
        window.AppState.hasUnsavedCartChanges = true;
        if (typeof persistLocalCart === 'function') persistLocalCart();
        updateCartUI();
        if (typeof renderMenu === 'function') {
            renderMenu(document.getElementById('menu-search')?.value || '', true);
        }
        if (typeof _doSyncCart === 'function') {
            _doSyncCart();
        }
        showToast(window.t('cartSyncedGuests'), 'success');
    }
    dismissCartConflictBanner();
}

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
            showToast(window.t('cartKeptChanges'), 'info');
        });
    }
});

// Payment animation guard
let paymentAnimationTriggered = false;
let staffClosedSession = false;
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

window.addEventListener('online', () => {
    showToast(window.t('connectionRestored'), 'success');
    const banner = document.getElementById('offline-banner');
    if (banner) banner.style.display = 'none';
});
window.addEventListener('offline', () => {
    showToast(window.t('offlineSyncWarning'), 'warning', 6000);
    const banner = document.getElementById('offline-banner');
    if (banner) banner.style.display = 'flex';
});

// ─── Cleanup All Listeners & Timers ───────────────────────────────────────────
function tearDownListeners() {
    if (_reconnectTimer) {
        clearTimeout(_reconnectTimer);
        _reconnectTimer = null;
    }
    if (sessionUnsubscribe) {
        try { sessionUnsubscribe(); } catch (_) {}
        sessionUnsubscribe = null;
    }
    Object.keys(orderUnsubMap).forEach(orderId => {
        try { orderUnsubMap[orderId](); } catch (_) {}
        delete orderUnsubMap[orderId];
    });
    Object.keys(orderReconnectTimers).forEach(orderId => {
        clearTimeout(orderReconnectTimers[orderId]);
        delete orderReconnectTimers[orderId];
    });
    trackedOrderIds.clear();
}

// ─── Hydrate Initial Orders ───────────────────────────────────────────────────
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
                        deviceId: window.safeGetStorage('local', 'qr_device_id') || '',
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
window.hydrateInitialOrders = hydrateInitialOrders;

// ─── Update Local Backup Table ID on Table Transfer ───────────────────────────
function _updateCartBackupTableId(newTableId) {
    try {
        const raw = window.safeGetStorage('local', 'qr_cart_backup');
        if (!raw) return;
        const backup = JSON.parse(raw);
        if (backup && typeof backup === 'object') {
            backup.tableId = newTableId;
            window.safeSetStorage('local', 'qr_cart_backup', JSON.stringify(backup));
        }
    } catch (_) {}
}

// ─── Session Listener ─────────────────────────────────────────────────────────
function startSessionListener(sessionId) {
    if (_reconnectTimer) {
        clearTimeout(_reconnectTimer);
        _reconnectTimer = null;
    }
    if (sessionUnsubscribe) {
        try { sessionUnsubscribe(); } catch (_) {}
        sessionUnsubscribe = null;
    }

    sessionUnsubscribe = db.collection('qr_sessions').doc(sessionId)
        .onSnapshot(doc => {
            if (!doc.exists) {
                if (!paymentAnimationTriggered) showError(window.t('sessionClosed'));
                return;
            }
            const data = doc.data() || {};
            const prevTableId = _lastKnownTableId ?? window.AppState.params?.tableId ?? null;
            const prevTransferOpId = _lastKnownTransferOpId;
            const newTableId = data.tableId || prevTableId || '';
            const newTransferOpId = data.lastTableTransferOperationId || null;

            const tableChanged =
                (prevTableId && newTableId && String(prevTableId) !== String(newTableId)) ||
                (newTransferOpId && prevTransferOpId && String(prevTransferOpId) !== String(newTransferOpId)) ||
                (newTransferOpId && !prevTransferOpId && prevTableId && String(prevTableId) !== String(newTableId));

            window.AppState.session = { id: doc.id, ...data };
            const cur = getCurrentScreen();

            if (data.tableName || data.tableId) {
                const tableName = data.tableName || data.tableId;
                const updatedBranchInfo = {
                    ...(window.AppState.branchInfo || {}),
                    tableName,
                };
                if (data.tableName_ar) {
                    updatedBranchInfo.tableName_ar = data.tableName_ar;
                } else if (tableChanged) {
                    delete updatedBranchInfo.tableName_ar;
                }
                window.AppState.branchInfo = updatedBranchInfo;

                if (newTableId) {
                    window.AppState.params = {
                        ...(window.AppState.params || {}),
                        tableId: newTableId,
                    };
                }

                if (tableChanged) {
                    _updateCartBackupTableId(newTableId);
                    const formattedTable = window.formatTableName(
                        (window.currentLang === 'ar' && data.tableName_ar) ? data.tableName_ar : tableName
                    );
                    showToast(
                        window.t('tableTransferredToast').replace('{table}', formattedTable),
                        'info',
                        5000
                    );
                }

                window.updateDisplayedTableName(tableName);
            }

            _lastKnownTableId = newTableId || null;
            _lastKnownTransferOpId = newTransferOpId;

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
                        if (typeof persistLocalCart === 'function') persistLocalCart();
                        updateCartUI();
                        dismissCartConflictBanner();
                        if (typeof renderMenu === 'function') {
                            renderMenu(document.getElementById('menu-search')?.value || '', true);
                        }
                    } else if (cur !== 'cart' && cur !== 'checkout' && cur !== 'tracker') {
                        if (window.AppState.hasUnsavedCartChanges && isExternalCartUpdate) {
                            const merged = mergeCarts(localCart, serverCart, true);
                            window.AppState.cart = merged;
                            window.AppState.hasUnsavedCartChanges = true;
                            if (typeof persistLocalCart === 'function') persistLocalCart();
                            updateCartUI();
                            if (typeof renderMenu === 'function') {
                                renderMenu(document.getElementById('menu-search')?.value || '', true);
                            }
                            showToast(window.t('cartAutoMerged'), 'success', 3500);
                            if (typeof _doSyncCart === 'function') {
                                _doSyncCart();
                            }
                        } else {
                            window.AppState.cart = serverCart;
                            window.AppState.hasUnsavedCartChanges = false;
                            if (typeof persistLocalCart === 'function') persistLocalCart();
                            updateCartUI();
                            if (typeof renderMenu === 'function') {
                                renderMenu(document.getElementById('menu-search')?.value || '', true);
                            }
                            dismissCartConflictBanner();
                            if (isExternalCartUpdate) {
                                showToast(window.t('cartUpdatedOtherGuest'), 'info', 3000);
                            }
                        }
                    } else if (isExternalCartUpdate && localCart.length > 0) {
                        showCartConflictBanner(serverCart);
                    }
                }
            }

            _sessionReconnectAttempt = 0;

            const ordBtn = document.getElementById('view-orders-btn');
            if (ordBtn) ordBtn.style.display = (data.orderIds && data.orderIds.length > 0) ? 'flex' : 'none';

            (data.orderIds || []).forEach(id => {
                if (!trackedOrderIds.has(id)) {
                    trackedOrderIds.add(id);
                    startOrderListener(id);
                }
            });

            if (data.status === 'waiting_payment') {
                if (cur === 'tracker') updateBillRequestedUI(true);
            } else {
                updateBillRequestedUI(false);
            }

            if (data.status === 'closed' && !paymentAnimationTriggered) {
                paymentAnimationTriggered = true;
                staffClosedSession = true;

                const orderIds = data.orderIds || [];
                const closeReason = String(data.closeReason || data.closedReason || '').toLowerCase();
                const anyPaid = closeReason === 'payment_collected' ||
                    orderIds.some(id => liveOrders[id]?.paymentStatus === 'paid');

                if (anyPaid) {
                    showPaymentAnimation(() => showScreen('closed'));
                } else {
                    showScreen('closed');
                }
                tearDownListeners();
                return;
            }

            if (cur === 'tracker') renderTrackerOrders();

        }, err => {
            console.error('Session listener error:', err);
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
    if (order.cancellation && typeof order.cancellation === 'object' && order.cancellation.reason) {
        return order.cancellation.reason;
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
    if (raw === 'needsassignment' || raw === 'needs_assignment') return 'pending';
    if (raw === 'ready') return 'prepared';
    if (['cancelled', 'canceled', 'void', 'voided', 'failed', 'rejected'].includes(raw)) {
        return 'cancelled';
    }
    return raw;
}

function startOrderListener(orderId) {
    if (orderUnsubMap[orderId]) {
        try { orderUnsubMap[orderId](); } catch (_) {}
        delete orderUnsubMap[orderId];
    }
    if (orderReconnectTimers[orderId]) {
        clearTimeout(orderReconnectTimers[orderId]);
        delete orderReconnectTimers[orderId];
    }

    const unsub = db.collection('Orders').doc(orderId)
        .onSnapshot(doc => {
            if (!doc.exists) return;
            const data = { id: doc.id, ...doc.data() };
            const prev = liveOrders[orderId];
            liveOrders[orderId] = data;

            const prevStatus = getNormalizedOrderStatus(prev);
            const currentStatus = getNormalizedOrderStatus(data);

            const paymentChangedToPaid = data.paymentStatus === 'paid' &&
                (!prev || prev.paymentStatus !== 'paid');
            const statusChanged = prev && prevStatus !== currentStatus;

            if (paymentChangedToPaid && !paidNoticeShownForOrders.has(orderId)) {
                paidNoticeShownForOrders.add(orderId);
                if (!isQrOrderClosedForSession(data)) {
                    showToast(window.t('paymentReceivedTracking'), 'success', 4500);
                }
            }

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
                        deviceId: window.safeGetStorage('local', 'qr_device_id') || '',
                        reason: 'payment_collected',
                    }).catch(e => console.warn('Auto-close error:', e));
                    tearDownListeners();
                    showScreen('closed');
                });
            }

            if (!paymentAnimationTriggered &&
                statusChanged &&
                orderIds.length > 0 &&
                !hasAnySuccessfulOrder &&
                allSessionOrdersClosedForCustomer() &&
                orderIds.every(id => liveOrders[id] && getNormalizedOrderStatus(liveOrders[id]) === 'cancelled')) {
                const allCancelReason = getCancellationReason(liveOrders[orderId]);
                showToast(
                    allCancelReason
                        ? window.t('orderCancelledReasonToast').replace('{reason}', allCancelReason)
                        : window.t('orderCancelledToast'),
                    'error', 5500
                );
                showScreen('menu');
                return;
            }

            if (statusChanged) {
                if (currentStatus === 'cancelled') {
                    const cancelReason = getCancellationReason(liveOrders[orderId]);
                    showToast(
                        cancelReason
                            ? window.t('orderCancelledReasonToast').replace('{reason}', cancelReason)
                            : window.t('orderCancelledToast'),
                        'error', 5000
                    );
                } else {
                    const statusMessages = {
                        accepted:  window.t('orderConfirmedKitchen'),
                        preparing: window.t('foodPreparing'),
                        prepared:  window.t('foodReady'),
                        served:    window.t('foodServed'),
                    };
                    const msg = statusMessages[currentStatus];
                    if (msg) showToast(msg, 'success', 4000);
                }
            }

            _orderReconnectAttempts[orderId] = 0;
            renderTrackerOrders();
        }, err => {
            console.error(`Order listener error (${orderId}):`, err);
            delete orderUnsubMap[orderId];
            const attempts = (_orderReconnectAttempts[orderId] || 0) + 1;
            _orderReconnectAttempts[orderId] = attempts;
            const delay = Math.min(60000, 3000 * Math.pow(2, Math.min(4, attempts - 1)));
            console.log(`[QR] Reconnecting order listener for ${orderId} in ${delay}ms (attempt ${attempts})...`);
            orderReconnectTimers[orderId] = setTimeout(() => {
                delete orderReconnectTimers[orderId];
                if (trackedOrderIds.has(orderId) && !paymentAnimationTriggered) {
                    startOrderListener(orderId);
                }
            }, delay);
        });

    orderUnsubMap[orderId] = unsub;
}

function isQrOrderClosedForSession(order) {
    const status = getNormalizedOrderStatus(order);
    const paymentStatus = String(order?.paymentStatus || '').toLowerCase();
    const foodDelivered = ['served', 'delivered', 'completed', 'collected', 'closed'].includes(status);

    if (status === 'cancelled') return true;
    if (['paid', 'collected', 'settled'].includes(paymentStatus) && !foodDelivered) return false;
    if (['paid', 'collected', 'settled', 'closed', 'completed', 'delivered'].includes(status)) return true;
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
            overlay.style.display = 'none';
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
    const session = window.AppState.session;
    const allOrderIds = (session && session.orderIds) || [];
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');
    const el = document.getElementById('tracker-items');
    if (!el) return;

    if (typeof window.updateDisplayedTableName === 'function') {
        window.updateDisplayedTableName();
    }

    const esc = window.escapeHtml;
    const orderIds = allOrderIds.filter(id => {
        const order = liveOrders[id];
        if (!order) return true;
        const normStatus = getNormalizedOrderStatus(order);
        const payStatus = String(order.paymentStatus || '').toLowerCase();
        const isTerminalPaid =
            payStatus === 'paid' &&
            ['completed', 'delivered', 'collected', 'closed'].includes(normStatus);
        return !isTerminalPaid;
    });

    if (orderIds.length === 0) {
        el.innerHTML = `<div class="tracker-empty">${esc(window.t('noOrdersYetTracker'))}</div>`;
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

    [...orderIds].reverse().forEach((orderId, revIdx) => {
        const order = liveOrders[orderId];
        const orderNum = orderIds.length - revIdx;

        if (!order) {
            html += `<div class="order-card loading-card">
                <div class="order-card-header">
                    <span class="order-number">${esc(window.t('orderNumPrefix'))}${window.tNum(orderNum)}</span>
                    <span class="order-status-badge" style="background:#F2F2F7;color:#8E8E93;">${esc(window.t('loadingShort'))}</span>
                </div>
            </div>`;
            return;
        }

        const status = getNormalizedOrderStatus(order);
        const info = STATUS_LABELS[status] || STATUS_LABELS.pending;

        const isPaid = order.paymentStatus === 'paid';
        const items = order.items || [];
        // Exclude 'prepared' so ready food is NOT crossed out before it is served!
        const isServedOrClosed = ['served', 'completed', 'paid', 'collected', 'closed'].includes(status);

        const maxAddOnRound = Math.max(0, ...items.map(i => i.addOnRound || 0));
        const sentItems = items.filter(i =>
            i.isSent === true ||
            (maxAddOnRound > 0 && !i.isAddOn && (i.addOnRound || 0) < maxAddOnRound)
        );
        const newItems = items.filter(i => !sentItems.includes(i));
        const showSplit = sentItems.length > 0 && newItems.length > 0;

        const renderItemRows = (arr, servedFlag) => arr.map(item => {
            const itemStatus = String(item.status || item.itemStatus || '').toLowerCase().trim();
            const isItemCancelled = ['cancelled', 'canceled', 'void', 'voided', 'rejected'].includes(itemStatus) ||
                item.isVoided === true || item.isCancelled === true;

            const tot = Number(item.total ?? ((window.effectiveItemPrice(item)) * (item.quantity || 1)));
            const safeTot = Number.isFinite(tot) ? tot : 0;
            const isItemServed = servedFlag || item.kdsCompleted === true || item.completed === true || isServedOrClosed;

            let rowClass = 'tracker-item-row';
            if (isItemCancelled) rowClass += ' tracker-item-voided';
            else if (isItemServed) rowClass += ' tracker-item-served';

            const itemName = window.currentLang === 'ar' && item.name_ar ? item.name_ar : item.name;
            const safeName = esc(itemName || '');
            const cancelLabel = isItemCancelled ? ` <span class="item-cancelled-label">(${esc(window.t('cancelled'))})</span>` : '';

            return `<div class="${rowClass}">
                <span class="tracker-item-qty">${window.tNum(item.quantity)}×</span>
                <span class="tracker-item-name">${safeName}${cancelLabel}</span>
                <span class="tracker-item-price">${currency} ${window.tNum(safeTot.toFixed(2))}</span>
            </div>`;
        }).join('');

        const itemsHtml = isServedOrClosed
            ? renderItemRows(items, true)
            : showSplit
            ? `${renderItemRows(sentItems, false)}
               <div class="addon-divider">${esc(window.t('additionalItems'))}</div>
               ${renderItemRows(newItems, false)}`
            : renderItemRows(items, false);

        const paidBadge = isPaid ? `<span class="paid-badge">${esc(window.t('paidBadge'))}</span>` : '';
        const cancelReason = status === 'cancelled'
            ? esc(getCancellationReason(order))
            : '';
        const cancelReasonHtml = cancelReason
            ? `<div class="order-cancel-reason">${esc(window.t('reasonLabel'))} ${cancelReason}</div>`
            : '';

        html += `<div class="order-card${status === 'cancelled' ? ' cancelled-card' : ''}">
            <div class="order-card-header">
                <span class="order-number">${esc(window.t('orderNumPrefix'))}${window.tNum(orderNum)}${paidBadge}</span>
                <span class="order-status-badge" style="background:${info.color}20;color:${info.color};">
                    ${info.icon} ${esc(window.t(info.translationKey))}
                </span>
            </div>
            <div class="order-card-items">${itemsHtml}</div>
            <div class="order-card-footer">
                <span class="order-card-total">${currency} ${window.tNum(Number(order.totalAmount ?? 0).toFixed(2))}</span>
            </div>
            ${cancelReasonHtml}
        </div>`;
    });

    const allLoaded = orderIds.every(id => !!liveOrders[id]);
    const allCancelled = allLoaded && orderIds.length > 0 &&
        orderIds.every(id => getNormalizedOrderStatus(liveOrders[id]) === 'cancelled');

    const hasCancelledOrder = orderIds.some(id => liveOrders[id] && getNormalizedOrderStatus(liveOrders[id]) === 'cancelled');
    const sessionStatus = String((session && session.status) || '').toLowerCase();
    const canContinue = !['closed', 'completed', 'expired'].includes(sessionStatus);
    const reorderBtn = document.getElementById('reorder-btn');
    if (reorderBtn) {
        reorderBtn.style.display = (hasCancelledOrder && canContinue) ? 'flex' : 'none';
    }

    if (allCancelled) {
        html += `<div class="tracker-empty cancelled-session-note">
            <strong>${esc(window.t('allOrdersCancelled'))}</strong>
            <span>${esc(canContinue ? window.t('adjustCartNewOrder') : window.t('askStaffHelp'))}</span>
            ${canContinue ? `<button class="secondary-btn" type="button" data-action="back-to-menu">${esc(window.t('backToMenu'))}</button>` : ''}
        </div>`;
        overallStatus = 'cancelled';
    }

    const isLocalHost = window.location.hostname === 'localhost' || window.location.hostname === '127.0.0.1';
    if (isLocalHost && window.AppState.params.token === 'dev-token' && orderIds.length > 0) {
        html += `<div style="margin-top:24px; padding:16px; background:var(--bg-main); border-radius:var(--radius-md); border:1px dashed var(--border); text-align:center;">
            <p style="font-size:13px; color:var(--text-secondary); margin-bottom:12px;">🛠️ Dev Tool: Test your payment UI</p>
            <button type="button" class="primary-btn" data-action="simulate-payment">
                ✨ Simulate Payment Received
            </button>
        </div>`;
    }

    el.innerHTML = html;
    updateTrackerProgressBar(overallStatus);
}

// Delegated listener for tracker dynamic buttons (no inline onclick)
document.getElementById('tracker-items')?.addEventListener('click', (e) => {
    const actionBtn = e.target.closest('button[data-action]');
    if (!actionBtn) return;
    const action = actionBtn.getAttribute('data-action');
    if (action === 'back-to-menu') {
        showScreen('menu');
    } else if (action === 'simulate-payment') {
        showPaymentAnimation(() => showScreen('closed'));
    }
});

function updateTrackerProgressBar(status) {
    const map = {
        pending:0, accepted:1, preparing:1,
        prepared:2, served:3, completed:3, cancelled:0
    };
    const activeIdx = map[status] ?? 0;
    document.querySelectorAll('.status-step').forEach((step, i) => {
        step.classList.remove('active', 'completed');
        if (i < activeIdx) step.classList.add('completed');
        else if (i === activeIdx) step.classList.add('active');
    });
}

// ─── Bill Requested UI ────────────────────────────────────────────────────────
function updateBillRequestedUI(show) {
    const badge = document.getElementById('bill-requested-badge');
    const billBtn = document.getElementById('request-bill-btn');
    if (badge) badge.style.display = show ? 'flex' : 'none';
    if (billBtn) {
        const spanEl = billBtn.querySelector('span');
        if (show) {
            billBtn.disabled = true;
            if (spanEl) spanEl.textContent = window.t('billRequestedToast');
            billBtn.classList.add('service-btn-active');
        } else {
            billBtn.classList.remove('service-btn-active');
            const cooldownRemaining = getServiceCooldownRemaining('request_bill');
            if (cooldownRemaining <= 0) {
                billBtn.disabled = false;
                billBtn.style.opacity = '1';
                billBtn.classList.remove('service-btn-cooldown');
                if (spanEl) spanEl.textContent = window.t('requestBill');
            }
        }
    }
}

// ─── Service Request Cooldowns (localStorage persisted across reloads) ───────
const SERVICE_COOLDOWN_MS = 30000;

function _cooldownStorageKey(type) {
    const sessionId = window.AppState.session?.id || 'default';
    return `qr_svc_cooldown_${sessionId}_${type}`;
}

function getStoredServiceCooldown(type) {
    const val = window.safeGetStorage('local', _cooldownStorageKey(type));
    return val ? parseInt(val, 10) || 0 : 0;
}

function setStoredServiceCooldown(type, timestamp) {
    window.safeSetStorage('local', _cooldownStorageKey(type), String(timestamp));
}

function getServiceCooldownRemaining(type) {
    const state = serviceRequestState[type];
    const last = (state && state.lastSentAt) || getStoredServiceCooldown(type);
    if (!last) return 0;
    return Math.max(0, SERVICE_COOLDOWN_MS - (Date.now() - last));
}

const serviceRequestState = {
    call_waiter:  { lastSentAt: 0, cooldownTimer: null, inFlight: false },
    request_bill: { lastSentAt: 0, cooldownTimer: null, inFlight: false },
};

function restoreServiceCooldowns() {
    ['call_waiter', 'request_bill'].forEach(type => {
        const stored = getStoredServiceCooldown(type);
        const state = serviceRequestState[type];
        state.lastSentAt = stored;
        const remaining = stored ? SERVICE_COOLDOWN_MS - (Date.now() - stored) : 0;
        const btnId = type === 'call_waiter' ? 'call-waiter-btn' : 'request-bill-btn';
        if (remaining > 0) {
            if (type === 'request_bill' && window.AppState.session?.status === 'waiting_payment') {
                updateBillRequestedUI(true);
            } else {
                startServiceCooldown(type, btnId, SERVICE_COOLDOWN_MS);
            }
        }
    });
}
window.restoreServiceCooldowns = restoreServiceCooldowns;

function _hasPayableOrder() {
    const orderIds = window.AppState.session?.orderIds || [];
    return orderIds.some(id => {
        const order = liveOrders[id];
        if (!order) return false;
        const status = getNormalizedOrderStatus(order);
        const paymentStatus = String(order.paymentStatus || '').toLowerCase();
        if (status === 'cancelled') return false;
        if (['paid', 'collected', 'settled'].includes(paymentStatus)) return false;
        return true;
    });
}

async function requestService(type) {
    const state = serviceRequestState[type];
    if (state.inFlight) return;

    if (!window.AppState.session) {
        showToast(window.t('sessionNotFound'), 'error');
        return;
    }

    if (!navigator.onLine) {
        showToast(window.t('offlineError'), 'warning');
        return;
    }

    const remaining = getServiceCooldownRemaining(type);
    if (remaining > 0) {
        const secsLeft = Math.ceil(remaining / 1000);
        showToast(window.t('waiterCooldownWarning').replace('{secs}', window.tNum(secsLeft)), 'warning');
        return;
    }

    if (type === 'request_bill') {
        const orderIds = window.AppState.session.orderIds || [];
        if (orderIds.length === 0) {
            showToast(window.t('noOrdersWarning'), 'warning');
            return;
        }
        if ((window.AppState.cart || []).length > 0) {
            showToast(window.t('cartItemsWarning'), 'warning', 4500);
            if (typeof updateCartUIImmediate === 'function') updateCartUIImmediate();
            showScreen('cart');
            return;
        }
        if (!_hasPayableOrder()) {
            showToast(window.t('noPayableOrdersWarning'), 'warning');
            return;
        }
    }

    // Show confirmation dialog — NEVER auto-confirm on error
    let confirmed = false;
    try {
        confirmed = await showServiceConfirmation(type);
    } catch (dialogErr) {
        console.error('[QR] Confirmation dialog error:', dialogErr);
        confirmed = false;
    }
    if (!confirmed) return;

    const btnId = type === 'call_waiter' ? 'call-waiter-btn' : 'request-bill-btn';
    const btn = document.getElementById(btnId);
    const spanEl = btn?.querySelector('span');
    const originalText = type === 'call_waiter' ? window.t('callWaiter') : window.t('requestBill');

    state.inFlight = true;
    if (btn) { btn.disabled = true; btn.style.opacity = '0.8'; }
    if (spanEl) spanEl.textContent = type === 'call_waiter' ? window.t('callingWaiter') : window.t('requestingBill');

    try {
        const payload = {
            sessionId: window.AppState.session.id,
            type,
            message: '',
            deviceId: window.safeGetStorage('local', 'qr_device_id') || '',
        };
        if (type === 'request_bill') {
            const method = _selectedBillPaymentMethod === 'card' ? 'card' : 'cash';
            payload.paymentMethod = method;
            payload.preferredPaymentMethod = method;
            payload.message = method === 'card' ? 'Payment preference: Card' : 'Payment preference: Cash';
        }

        await functions.httpsCallable('createServiceRequest')(payload);

        if (type === 'request_bill') {
            window.AppState.session.status = 'waiting_payment';
            updateBillRequestedUI(true);
        }

        state.lastSentAt = Date.now();
        setStoredServiceCooldown(type, state.lastSentAt);
        showToast(
            type === 'call_waiter'
                ? window.t('waiterCalled')
                : window.t('billRequestedToast'),
            'success', 4000
        );

        if (type === 'call_waiter') {
            startServiceCooldown(type, btnId, SERVICE_COOLDOWN_MS);
        }

    } catch (err) {
        console.error('[QR] Service request failed:', err);

        const code = err?.code || '';
        let userMsg = window.t('requestFailedRetry');

        if (code === 'functions/resource-exhausted' || code === 'resource-exhausted') {
            userMsg = window.t('tooManyRequests');
        } else if (code === 'functions/not-found' || code === 'not-found') {
            userMsg = window.t('sessionNotFound');
        } else if (code === 'functions/failed-precondition' || code === 'failed-precondition') {
            userMsg = err?.message || window.t('requestNotReady');
        } else if (code === 'functions/invalid-argument' || code === 'invalid-argument') {
            userMsg = window.t('requestFailedRetry');
        } else if (code === 'functions/unavailable' || code === 'unavailable') {
            userMsg = window.t('requestSendFailed');
        } else if (code === 'functions/unauthenticated' || code === 'unauthenticated') {
            userMsg = window.t('authErrorRefresh');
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
    const originalText = type === 'call_waiter' ? window.t('callWaiter') : window.t('requestBill');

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

        btn.disabled = true;
        if (spanEl) spanEl.textContent = `${originalText} (${window.tNum(secs)}s)`;
        btn.classList.add('service-btn-cooldown');
    };

    updateCountdown();
    state.cooldownTimer = setInterval(updateCountdown, 1000);
}

function showServiceConfirmation(type) {
    return new Promise((resolve) => {
        const dialog = document.getElementById('service-confirm-dialog');
        if (!dialog) {
            console.warn('[QR] service-confirm-dialog not found');
            resolve(false);
            return;
        }

        const title = dialog.querySelector('.confirm-title');
        const msg = dialog.querySelector('.confirm-message');
        const icon = dialog.querySelector('.confirm-icon');
        const confirmBtn = dialog.querySelector('.confirm-yes');
        const cancelBtn = dialog.querySelector('.confirm-no');
        const overlay = dialog.querySelector('.confirm-overlay');
        const pmSelector = document.getElementById('bill-payment-method-selector');

        if (!confirmBtn || !cancelBtn) {
            console.warn('[QR] Confirm/cancel buttons missing');
            resolve(false);
            return;
        }

        if (type === 'call_waiter') {
            if (icon) icon.textContent = '🔔';
            if (title) title.textContent = window.t('callWaiterTitle');
            if (msg) msg.textContent = window.t('callWaiterMsg');
            if (pmSelector) pmSelector.style.display = 'none';
        } else {
            if (icon) icon.textContent = '💳';
            if (title) title.textContent = window.t('requestBillTitle');
            if (msg) msg.textContent = window.t('requestBillMsg');
            if (pmSelector) {
                pmSelector.style.display = 'block';
                _syncPaymentMethodButtons();
            }
        }

        confirmBtn.textContent = window.t('confirm');
        cancelBtn.textContent = window.t('cancel');

        dialog.style.display = 'flex';
        document.body.style.overflow = 'hidden';

        let resolved = false;

        const cleanup = (result) => {
            if (resolved) return;
            resolved = true;
            dialog.style.display = 'none';
            document.body.style.overflow = '';
            confirmBtn.removeEventListener('click', onConfirm);
            cancelBtn.removeEventListener('click', onCancel);
            if (overlay) overlay.removeEventListener('click', onCancel);
            document.removeEventListener('keydown', onKeyDown);
            resolve(result);
        };

        const onConfirm = () => cleanup(true);
        const onCancel = () => cleanup(false);
        const onKeyDown = (e) => { if (e.key === 'Escape') cleanup(false); };

        confirmBtn.addEventListener('click', onConfirm);
        cancelBtn.addEventListener('click', onCancel);
        if (overlay) overlay.addEventListener('click', onCancel);
        document.addEventListener('keydown', onKeyDown);
    });
}

function _syncPaymentMethodButtons() {
    document.querySelectorAll('#bill-payment-method-selector .payment-method-option').forEach(btn => {
        const method = btn.getAttribute('data-payment-method');
        const isSelected = method === _selectedBillPaymentMethod;
        btn.classList.toggle('selected', isSelected);
        btn.setAttribute('aria-pressed', isSelected ? 'true' : 'false');
    });
}

// Bind payment preference buttons + service request buttons
document.addEventListener('DOMContentLoaded', () => {
    document.getElementById('bill-payment-method-selector')?.addEventListener('click', (e) => {
        const btn = e.target.closest('.payment-method-option[data-payment-method]');
        if (!btn) return;
        const method = btn.getAttribute('data-payment-method');
        if (method === 'cash' || method === 'card') {
            _selectedBillPaymentMethod = method;
            _syncPaymentMethodButtons();
        }
    });

    const callWaiterBtn = document.getElementById('call-waiter-btn');
    const requestBillBtn = document.getElementById('request-bill-btn');
    if (callWaiterBtn) callWaiterBtn.addEventListener('click', () => requestService('call_waiter'));
    if (requestBillBtn) requestBillBtn.addEventListener('click', () => requestService('request_bill'));
    restoreServiceCooldowns();
});

// ─── Visibility Change Handler ────────────────────────────────────────────────
document.addEventListener('visibilitychange', () => {
    if (document.visibilityState !== 'visible') return;
    if (!window.AppState.session?.id) return;
    if (paymentAnimationTriggered) return;

    const cur = getCurrentScreen();
    if ((cur === 'menu' || cur === 'cart') && (window.AppState.cart || []).length > 0 && typeof _doSyncCart === 'function') {
        _doSyncCart();
    }

    if (typeof refreshMenuAvailability === 'function') {
        refreshMenuAvailability();
    }

    if (!sessionUnsubscribe) {
        startSessionListener(window.AppState.session.id);
    }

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

// ─── Reorder Previous Items ───────────────────────────────────────────────────
window.reorderPreviousItems = function() {
    const session = window.AppState.session;
    const orderIds = (session && session.orderIds) || [];
    if (orderIds.length === 0) return;

    const itemsToReorder = [];
    orderIds.forEach(id => {
        const order = liveOrders[id];
        if (order && Array.isArray(order.items)) {
            if (getNormalizedOrderStatus(order) !== 'cancelled') return;
            order.items.forEach(item => itemsToReorder.push(item));
        }
    });

    if (itemsToReorder.length === 0) {
        showToast(window.t('noItemsToReorder'), 'warning');
        return;
    }

    const menuItems = (window.AppState.menu && Array.isArray(window.AppState.menu.items)) ? window.AppState.menu.items : [];
    let skippedUnavailable = 0;
    const newCart = [];

    itemsToReorder.forEach(item => {
        const itemId = item.itemId || item.id;
        const menuItem = menuItems.find(m => m.id === itemId);

        // Verify item still exists and is available in current menu
        if (!menuItem || (typeof isCustomerItemUnavailable === 'function' && isCustomerItemUnavailable(menuItem))) {
            skippedUnavailable++;
            return;
        }

        const currentPrice = window.effectiveItemPrice(menuItem);
        const mods = Array.isArray(item.modifiers || item.addons)
            ? (item.modifiers || item.addons).map(m => ({
                name: m.name || '',
                name_ar: m.name_ar || '',
                price: Number(m.price || 0),
            }))
            : [];

        newCart.push({
            lineId: `line_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`,
            itemId,
            name: menuItem.name || item.name || '',
            name_ar: menuItem.name_ar || item.name_ar || '',
            price: currentPrice,
            quantity: Math.max(1, Math.min(20, Number(item.quantity || 1))),
            specialInstructions: String(item.specialInstructions || item.notes || '').trim(),
            modifiers: mods,
        });
    });

    if (newCart.length === 0) {
        showToast(window.t('skippedOosItems'), 'warning');
        return;
    }

    if (!window.AppState.cart) window.AppState.cart = [];

    let hitCartLimit = false;
    let hitMaxQty = false;

    newCart.forEach(newItem => {
        if (typeof calculateCartTotals === 'function' && calculateCartTotals().totalItems + newItem.quantity > 50) {
            hitCartLimit = true;
            return;
        }
        const newModsKey = window.canonicalizeModifiers(newItem.modifiers);
        const existingIdx = window.AppState.cart.findIndex(c =>
            (c.itemId || c.id) === newItem.itemId &&
            String(c.specialInstructions || '').trim() === newItem.specialInstructions &&
            window.canonicalizeModifiers(c.modifiers || c.addons) === newModsKey
        );
        if (existingIdx >= 0) {
            const nextQty = (window.AppState.cart[existingIdx].quantity || 0) + newItem.quantity;
            if (nextQty > 20) {
                hitMaxQty = true;
                window.AppState.cart[existingIdx].quantity = 20;
            } else {
                window.AppState.cart[existingIdx].quantity = nextQty;
            }
            if (!window.AppState.cart[existingIdx].lineId) {
                window.AppState.cart[existingIdx].lineId = newItem.lineId;
            }
        } else {
            window.AppState.cart.push(newItem);
        }
    });

    if (typeof syncCart === 'function') syncCart();
    if (skippedUnavailable > 0) showToast(window.t('skippedOosItems'), 'warning', 4000);
    if (hitCartLimit) showToast(window.t('cartFullLimit'), 'warning', 4000);
    if (hitMaxQty) showToast(window.t('maxQtyReached'), 'warning', 4000);
    showToast(window.t('itemsAddedBack'), 'success');
    showScreen('cart');
};

// ─── Pull to Refresh on Tracker ──────────────────────────────────────────────
function initPullToRefresh() {
    const trackerScreen = document.getElementById('tracker-screen');
    if (!trackerScreen) return;

    let touchStartY = 0;
    let touchMoveY = 0;
    let isDragging = false;

    let pullIndicator = document.getElementById('tracker-pull-indicator');
    if (!pullIndicator) {
        pullIndicator = document.createElement('div');
        pullIndicator.id = 'tracker-pull-indicator';
        pullIndicator.style.cssText = 'height: 0px; overflow: hidden; display: flex; align-items: center; justify-content: center; font-size: 13px; color: var(--text-secondary); transition: height 0.15s ease; font-weight: 600; background: var(--bg-main); border-bottom: 1px solid var(--border);';
        pullIndicator.innerHTML = `<span class="offline-spinner" style="margin-inline-end:8px; display:none;"></span><span class="pull-text">${window.escapeHtml(window.t('pullToRefresh'))}</span>`;
        const header = trackerScreen.querySelector('.tracker-header');
        if (header) header.after(pullIndicator);
    }

    const isAtTop = () => {
        const winY = window.scrollY || document.documentElement.scrollTop || 0;
        const elY = trackerScreen.scrollTop || 0;
        return winY <= 0 && elY <= 0;
    };

    trackerScreen.addEventListener('touchstart', (e) => {
        if (isAtTop()) {
            touchStartY = e.touches[0].clientY;
            touchMoveY = touchStartY;
            isDragging = true;
        }
    }, { passive: true });

    trackerScreen.addEventListener('touchmove', (e) => {
        if (!isDragging) return;
        touchMoveY = e.touches[0].clientY;
        const diff = touchMoveY - touchStartY;

        if (diff > 0 && isAtTop()) {
            const height = Math.min(80, diff * 0.4);
            pullIndicator.style.height = `${height}px`;
            const textEl = pullIndicator.querySelector('.pull-text');
            if (textEl) {
                textEl.textContent = height >= 50
                    ? window.t('releaseToRefresh')
                    : window.t('pullToRefresh');
            }
        }
    }, { passive: true });

    trackerScreen.addEventListener('touchend', async () => {
        if (!isDragging) return;
        isDragging = false;
        const diff = touchMoveY - touchStartY;

        if (diff > 120 && isAtTop()) {
            pullIndicator.style.height = '50px';
            const spinner = pullIndicator.querySelector('.offline-spinner');
            const textEl = pullIndicator.querySelector('.pull-text');
            if (spinner) spinner.style.display = 'inline-block';
            if (textEl) textEl.textContent = window.t('refreshing');

            if (window.AppState.session?.id) {
                try {
                    await updateQrSession('touch_activity');
                    const orderIds = window.AppState.session.orderIds || [];
                    const promises = orderIds.map(async id => {
                        const doc = await db.collection('Orders').doc(id).get();
                        if (doc.exists) liveOrders[id] = { id: doc.id, ...doc.data() };
                    });
                    await Promise.all(promises);
                    renderTrackerOrders();
                    showToast(window.t('orderStatusUpdated'), 'success', 2000);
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
