// js/menu.js
// Handles menu rendering, category filtering, and item modals

let activeCategory = 'all';

function isSessionClosed() {
    const session = window.AppState.session;
    if (!session) return false;
    const status = String(session.status || '').toLowerCase();
    if (status === 'closed') {
        if (typeof showToast === 'function') {
            showToast(window.t('sessionClosed'), 'error');
        }
        if (typeof showScreen === 'function') showScreen('closed');
        return true;
    }
    return false;
}

let currentModalItem = null;
let activeTags = new Set();
let lastRenderedCacheKey = '';

function _menuRenderCacheKey(items) {
    return JSON.stringify(items) + '|' + (window.currentLang || 'en');
}

window.resetMenuCache = function() {
    lastRenderedCacheKey = '';
};

// ─── Language-Only Text Patch (no DOM wipe, no image reload) ──────────────────
window.patchMenuLanguage = function() {
    const container = document.getElementById('menu-items');
    if (!container) return;
    const items = window.AppState.menu ? (window.AppState.menu.items || []) : [];
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');

    container.querySelectorAll('.menu-item-card').forEach(card => {
        const itemId = card.getAttribute('data-item-id');
        const item = items.find(i => i.id === itemId);
        if (!item) return;

        // Patch item name
        const nameEl = card.querySelector('.item-name');
        if (nameEl) {
            nameEl.textContent = (window.currentLang === 'ar' && item.name_ar) ? item.name_ar : item.name;
        }

        // Patch item description
        const descEl = card.querySelector('.item-desc');
        if (descEl) {
            descEl.textContent = (window.currentLang === 'ar' && item.description_ar) ? item.description_ar : (item.description || '');
        }

        // Patch badges
        const oosBadge = card.querySelector('.oos-badge');
        if (oosBadge) oosBadge.textContent = window.t('outOfStock');
        const oosText = card.querySelector('.item-oos-text');
        if (oosText) oosText.textContent = window.t('outOfStock');
        const popBadge = card.querySelector('.popular-badge');
        if (popBadge) popBadge.textContent = window.t('popularBadge');

        // Patch price using shared effectiveItemPrice
        const basePrice = Number(item.price ?? item.basePrice ?? 0) || 0;
        const effPrice = window.effectiveItemPrice(item);
        const hasDiscount = effPrice < basePrice;
        const priceRowEl = card.querySelector('.item-price-row');
        if (priceRowEl && !card.classList.contains('oos-card')) {
            if (hasDiscount) {
                priceRowEl.innerHTML = `<span class="item-price">${currency} ${window.tNum(effPrice.toFixed(2))}</span>
                   <span class="item-price-original">${currency} ${window.tNum(basePrice.toFixed(2))}</span>`;
            } else {
                priceRowEl.innerHTML = `<span class="item-price">${currency} ${window.tNum(basePrice.toFixed(2))}</span>`;
            }
        }

        // Patch calories badge
        const calBadge = card.querySelector('.calories-badge');
        if (calBadge && item.calories) {
            calBadge.textContent = `🔥 ${window.tNum(item.calories)} ${window.t('kcal')}`;
        }

        // Patch add button label (only when showing the simple "Add" button)
        const addBtn = card.querySelector('.card-add-btn');
        if (addBtn) {
            addBtn.innerHTML = `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg> ${window.escapeHtml(window.t('add'))}`;
        }

        // Patch qty value (if qty control is showing)
        const qtyVal = card.querySelector('.card-qty-value');
        if (qtyVal) {
            const totalQty = (window.AppState.cart || [])
                .filter(c => (c.itemId || c.id) === itemId)
                .reduce((sum, c) => sum + c.quantity, 0);
            if (totalQty > 0) qtyVal.textContent = window.tNum(totalQty);
        }
    });

    lastRenderedCacheKey = _menuRenderCacheKey(items);
};

// ─── Helper: Get Item Tags ───────────────────────────────────────────────────
function getItemTags(item) {
    if (!item) return [];
    let itemTags = [];

    if (Array.isArray(item.tags)) {
        itemTags = item.tags.map(t => String(t).toLowerCase().replace(/[\s-]/g, ''));
    } else if (item.tags && typeof item.tags === 'object') {
        for (const key in item.tags) {
            if (item.tags[key] === true) {
                itemTags.push(key.toLowerCase().replace(/[\s-]/g, ''));
            }
        }
    } else if (typeof item.tags === 'string') {
        itemTags = item.tags.split(',').map(t => t.trim().toLowerCase().replace(/[\s-]/g, ''));
    }

    if (item.isVeg === true) {
        itemTags.push('veg');
    } else if (item.isVeg === false || item.isNonVeg === true) {
        itemTags.push('nonveg');
    }

    const caloriesVal = parseInt(item.calories, 10);
    const hasHealthyCalories = !isNaN(caloriesVal) && caloriesVal > 0 && caloriesVal < 500;
    if (item.isHealthy === true || itemTags.includes('healthy') || hasHealthyCalories) {
        if (!itemTags.includes('healthy')) {
            itemTags.push('healthy');
        }
    }

    if (item.isSpicy === true || itemTags.includes('spicy')) {
        if (!itemTags.includes('spicy')) {
            itemTags.push('spicy');
        }
    }

    return itemTags;
}

// ─── Category Tabs ─────────────────────────────────────────────────────────────
function renderCategories() {
    if (!window.AppState?.menu) return;
    const container = document.getElementById('category-tabs');
    if (!container) return;
    const categories = window.AppState.menu.categories || [];
    const items = window.AppState.menu.items || [];

    if (typeof window.updateDisplayedTableName === 'function') {
        window.updateDisplayedTableName();
    }

    const categoriesWithItems = categories.filter(cat => {
        if (cat.isActive === false) return false;
        return items.some(item => item.categoryId === cat.id);
    });
    categoriesWithItems.sort((a, b) => (a.sortOrder || a.index || 0) - (b.sortOrder || b.index || 0));

    const esc = window.escapeHtml;
    let html = `<button type="button" class="tab-btn${activeCategory === 'all' ? ' active' : ''}" data-id="all">${esc(window.t('allCategories'))}</button>`;
    categoriesWithItems.forEach(cat => {
        const catName = window.currentLang === 'ar' && cat.name_ar ? cat.name_ar : cat.name;
        html += `<button type="button" class="tab-btn${activeCategory === cat.id ? ' active' : ''}" data-id="${esc(cat.id)}">${esc(catName || 'Category')}</button>`;
    });
    container.innerHTML = html;
    container.querySelectorAll('.tab-btn').forEach(btn => {
        btn.addEventListener('click', e => {
            container.querySelectorAll('.tab-btn').forEach(b => b.classList.remove('active'));
            e.currentTarget.classList.add('active');
            activeCategory = e.currentTarget.getAttribute('data-id');
            renderMenu(document.getElementById('menu-search')?.value || '');
        });
    });
}

// ─── Helper: Build Add / Qty Control HTML (no inline onclick) ────────────────
function _buildCardActionHtml(itemId, totalQty) {
    const safeId = window.escapeHtml(itemId);
    if (totalQty > 0) {
        return `
            <div class="card-qty-control" data-stop-card="true">
                <button type="button" class="card-qty-btn" data-action="qty" data-item-id="${safeId}" data-delta="-1" aria-label="Decrease">
                    <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="5" y1="12" x2="19" y2="12"></line></svg>
                </button>
                <span class="card-qty-value">${window.tNum(totalQty)}</span>
                <button type="button" class="card-qty-btn" data-action="qty" data-item-id="${safeId}" data-delta="1" aria-label="Increase">
                    <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg>
                </button>
            </div>
        `;
    }
    return `
        <button type="button" class="card-add-btn" data-action="qty" data-item-id="${safeId}" data-delta="1">
            <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg> ${window.escapeHtml(window.t('add'))}
        </button>
    `;
}

// ─── Helper: Update Card Quantity UI ─────────────────────────────────────────
function updateCardQtyUI(itemId) {
    if (!window.AppState?.menu) return;
    const cards = document.querySelectorAll('.menu-item-card');
    let card = null;
    for (const c of cards) {
        if (c.getAttribute('data-item-id') === itemId) { card = c; break; }
    }
    if (!card) return;

    const item = (window.AppState.menu.items || []).find(i => i.id === itemId);
    if (!item || isCustomerItemUnavailable(item)) return;

    const bottomRow = card.querySelector('.item-bottom-row');
    if (!bottomRow) return;

    const totalQty = (window.AppState.cart || [])
        .filter(c => (c.itemId || c.id) === itemId)
        .reduce((sum, c) => sum + c.quantity, 0);

    const existingControl = bottomRow.querySelector('.card-qty-control') || bottomRow.querySelector('.card-add-btn');
    if (existingControl) existingControl.remove();
    bottomRow.insertAdjacentHTML('beforeend', _buildCardActionHtml(item.id, totalQty));
}

// ─── Menu Grid ─────────────────────────────────────────────────────────────────
function renderMenu(searchQuery = '', updateQty = false) {
    if (!window.AppState?.menu) return;
    const container = document.getElementById('menu-items');
    if (!container) return;
    const items = window.AppState.menu.items || [];
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');

    const cacheKey = _menuRenderCacheKey(items);
    if (cacheKey !== lastRenderedCacheKey || !document.getElementById('menu-empty-placeholder')) {
        const html = items.map(item => buildMenuCard(item, currency)).join('');
        container.innerHTML = html + `
            <div id="menu-empty-placeholder" class="empty-search" style="display:none; width: 100%; grid-column: 1/-1;">
                <div style="font-size:48px; margin-bottom:12px;">🍽️</div>
                <div id="menu-empty-text" style="font-size:16px; font-weight:600; color:var(--text-muted);"></div>
            </div>`;
        lastRenderedCacheKey = cacheKey;
    }

    const lowerQ = searchQuery ? searchQuery.toLowerCase().trim() : '';
    let visibleCount = 0;

    container.querySelectorAll('.menu-item-card').forEach(card => {
        const itemId = card.getAttribute('data-item-id');
        const item = items.find(i => i.id === itemId);
        if (!item) {
            card.style.display = 'none';
            return;
        }

        if (activeCategory !== 'all' && item.categoryId !== activeCategory) {
            card.style.display = 'none';
            return;
        }

        if (lowerQ) {
            const nameMatch = (item.name && item.name.toLowerCase().includes(lowerQ)) || (item.name_ar && item.name_ar.toLowerCase().includes(lowerQ));
            const descMatch = (item.description && item.description.toLowerCase().includes(lowerQ)) || (item.description_ar && item.description_ar.toLowerCase().includes(lowerQ));
            if (!nameMatch && !descMatch) {
                card.style.display = 'none';
                return;
            }
        }

        if (activeTags.size > 0) {
            const itemTags = getItemTags(item);
            let tagMatch = true;
            for (const tag of activeTags) {
                if (!itemTags.includes(tag)) {
                    tagMatch = false;
                    break;
                }
            }
            if (!tagMatch) {
                card.style.display = 'none';
                return;
            }
        }

        card.style.display = '';
        if (updateQty) updateCardQtyUI(itemId);
        visibleCount++;
    });

    const emptyPlaceholder = document.getElementById('menu-empty-placeholder');
    if (emptyPlaceholder) {
        if (visibleCount === 0) {
            const emptyTextEl = document.getElementById('menu-empty-text');
            if (emptyTextEl) {
                emptyTextEl.textContent = lowerQ
                    ? window.t('noItemsMatchSearch')
                    : window.t('noItemsInCategory');
            }
            emptyPlaceholder.style.display = 'flex';
        } else {
            emptyPlaceholder.style.display = 'none';
        }
    }
}

function isCustomerItemUnavailable(item) {
    if (!item) return true;
    if (item.isActive === false || item.isAvailable === false) return true;
    if (item.channelAvailability && item.channelAvailability.web === false) return true;
    const branchId = String(window.AppState?.branchId || '').trim();
    if (branchId && item.channelAvailabilityByBranch && typeof item.channelAvailabilityByBranch === 'object') {
        const branchAvail = item.channelAvailabilityByBranch[branchId];
        if (branchAvail && branchAvail.web === false) return true;
    }
    if (item.isOutOfStock === true) return true;
    if (item.availability && item.availability.isAvailable === false) return true;
    return false;
}

function itemUnavailableReason(item) {
    return item?.availability?.reason || window.t('outOfStock');
}

function buildMenuCard(item, currency) {
    const esc = window.escapeHtml;
    const basePrice = Number(item.price ?? item.basePrice ?? 0) || 0;
    const effPrice = window.effectiveItemPrice(item);
    const hasDiscount = effPrice < basePrice;
    const isPopular = item.isPopular === true;
    const isOOS = isCustomerItemUnavailable(item);

    const priceHtml = hasDiscount
        ? `<span class="item-price">${currency} ${window.tNum(effPrice.toFixed(2))}</span>
           <span class="item-price-original">${currency} ${window.tNum(basePrice.toFixed(2))}</span>`
        : `<span class="item-price">${currency} ${window.tNum(basePrice.toFixed(2))}</span>`;

    const badges = [
        isOOS ? `<span class="oos-badge">${esc(window.t('outOfStock'))}</span>` : '',
        isPopular && !isOOS ? `<span class="popular-badge">${esc(window.t('popularBadge'))}</span>` : '',
    ].filter(Boolean).join('');

    const itemTags = getItemTags(item);

    let dietaryHtml = '';
    if (itemTags.includes('veg')) dietaryHtml += `<span class="dietary-icon veg" title="${esc(window.t('tagVeg'))}"><svg width="14" height="14" viewBox="0 0 16 16" fill="none"><rect x="1.5" y="1.5" width="13" height="13" stroke="#10b981" stroke-width="1.5" rx="2"/><circle cx="8" cy="8" r="3.5" fill="#10b981"/></svg></span>`;
    if (itemTags.includes('nonveg')) dietaryHtml += `<span class="dietary-icon non-veg" title="${esc(window.t('tagNonVeg'))}"><svg width="14" height="14" viewBox="0 0 16 16" fill="none"><rect x="1.5" y="1.5" width="13" height="13" stroke="#ef4444" stroke-width="1.5" rx="2"/><circle cx="8" cy="8" r="3.5" fill="#ef4444"/></svg></span>`;
    if (itemTags.includes('healthy')) dietaryHtml += `<span class="dietary-icon healthy" title="${esc(window.t('tagHealthy'))}">🥗</span>`;
    if (itemTags.includes('spicy')) dietaryHtml += `<span class="dietary-icon spicy" title="${esc(window.t('tagSpicy'))}">🌶️</span>`;

    if (item.calories) {
        dietaryHtml += `<span class="calories-badge">🔥 ${window.tNum(item.calories)} ${esc(window.t('kcal'))}</span>`;
    }

    let addBtnHtml = '';
    if (!isOOS) {
        const totalQty = (window.AppState.cart || [])
            .filter(c => (c.itemId || c.id) === item.id)
            .reduce((sum, c) => sum + c.quantity, 0);
        addBtnHtml = _buildCardActionHtml(item.id, totalQty);
    }

    const safeImgUrl = window.isSafeImageUrl(item.imageUrl) ? item.imageUrl.trim() : '';
    const imageHtml = safeImgUrl
        ? `<div class="item-image-wrap" ${isOOS ? 'style="opacity:0.45;"' : ''}>
               <img class="item-image" src="${esc(safeImgUrl)}"
                    alt="${esc(item.name)}" loading="lazy" decoding="async">
           </div>`
        : '';

    const itemName = window.currentLang === 'ar' && item.name_ar ? item.name_ar : item.name;
    const itemDesc = window.currentLang === 'ar' && item.description_ar ? item.description_ar : item.description;

    return `
        <div class="menu-item-card${isOOS ? ' oos-card' : ''}" data-id="${esc(item.id)}" data-item-id="${esc(item.id)}">
            <div class="item-info">
                ${badges}
                <div class="item-name">${esc(itemName)}</div>
                ${itemDesc ? `<div class="item-desc">${esc(itemDesc)}</div>` : ''}
                ${dietaryHtml ? `<div class="dietary-row">${dietaryHtml}</div>` : ''}
                <div class="item-bottom-row">
                    <div class="item-price-row">${isOOS ? `<span class="item-oos-text">${esc(window.t('outOfStock'))}</span>` : priceHtml}</div>
                    ${addBtnHtml}
                </div>
            </div>
            ${imageHtml}
        </div>`;
}

// ─── Delegated Menu Click & Image Error Listeners (No inline onclick/onerror) ─
const menuItemsContainer = document.getElementById('menu-items');
menuItemsContainer?.addEventListener('click', (e) => {
    const qtyBtn = e.target.closest('[data-action="qty"][data-item-id]');
    if (qtyBtn) {
        e.stopPropagation();
        const itemId = qtyBtn.getAttribute('data-item-id');
        const delta = parseInt(qtyBtn.getAttribute('data-delta'), 10) || 0;
        if (itemId && delta !== 0) {
            window.updateItemQty(itemId, delta, e);
        }
        return;
    }
    if (e.target.closest('[data-stop-card="true"]')) {
        e.stopPropagation();
        return;
    }
    const card = e.target.closest('.menu-item-card[data-item-id]');
    if (card) {
        const itemId = card.getAttribute('data-item-id');
        if (itemId) openItemModal(itemId);
    }
});

menuItemsContainer?.addEventListener('error', (e) => {
    if (e.target && e.target.tagName === 'IMG' && e.target.parentElement) {
        e.target.parentElement.style.display = 'none';
    }
}, true);

document.getElementById('modal-image')?.addEventListener('error', (e) => {
    if (e.target && e.target.tagName === 'IMG' && e.target.parentElement) {
        e.target.parentElement.style.display = 'none';
    }
}, true);

// ─── Search & Tags ──────────────────────────────────────────────────────────────
document.getElementById('menu-search')?.addEventListener('input', (e) => {
    renderMenu(e.target.value.trim());
});

document.querySelectorAll('.tag-btn').forEach(btn => {
    btn.addEventListener('click', (e) => {
        const target = e.currentTarget;
        const tag = target.getAttribute('data-tag');
        if (activeTags.has(tag)) {
            activeTags.clear();
            document.querySelectorAll('.tag-btn').forEach(b => b.classList.remove('active'));
        } else {
            activeTags.clear();
            document.querySelectorAll('.tag-btn').forEach(b => b.classList.remove('active'));
            activeTags.add(tag);
            target.classList.add('active');
        }
        renderMenu(document.getElementById('menu-search')?.value.trim() || '');
    });
});

window.updateItemQty = function(itemId, delta, event) {
    if (event) event.stopPropagation();
    if (!window.AppState?.menu) return;
    if (isSessionClosed()) return;

    const item = (window.AppState.menu.items || []).find(i => i.id === itemId);
    if (!item) return;

    if (delta > 0) {
        if (item.addons && item.addons.length > 0) {
            openItemModal(itemId);
            return;
        }

        if (typeof calculateCartTotals === 'function' && calculateCartTotals().totalItems + delta > 50) {
            showToast(window.t('cartFullLimit'), 'warning');
            return;
        }

        const displayPrice = window.effectiveItemPrice(item);

        const existingIdx = (window.AppState.cart || []).findIndex(
            c => (c.itemId || c.id) === item.id &&
                 (!c.modifiers || c.modifiers.length === 0) &&
                 !c.specialInstructions
        );
        if (existingIdx >= 0) {
            const newQty = (window.AppState.cart[existingIdx].quantity || 0) + delta;
            if (newQty > 20) {
                showToast(window.t('maxQtyReached'), 'warning');
                return;
            }
            window.AppState.cart[existingIdx].quantity = newQty;
            if (!window.AppState.cart[existingIdx].lineId) {
                window.AppState.cart[existingIdx].lineId = `line_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
            }
        } else {
            window.AppState.cart.push({
                lineId: `line_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`,
                itemId: item.id,
                name: item.name,
                name_ar: item.name_ar || '',
                price: displayPrice,
                quantity: delta,
                modifiers: [],
                specialInstructions: '',
            });
        }

        if (navigator.vibrate) {
            try { navigator.vibrate(50); } catch (_) {}
        }
    } else {
        // Decrement ONLY plain lines (no modifiers, no specialInstructions)
        const cart = window.AppState.cart || [];
        let plainIdx = -1;
        for (let i = cart.length - 1; i >= 0; i--) {
            const c = cart[i];
            if ((c.itemId || c.id) === item.id &&
                (!c.modifiers || c.modifiers.length === 0) &&
                !String(c.specialInstructions || '').trim()) {
                plainIdx = i;
                break;
            }
        }
        if (plainIdx >= 0) {
            cart[plainIdx].quantity += delta;
            if (cart[plainIdx].quantity <= 0) {
                cart.splice(plainIdx, 1);
            }
        } else {
            // Only customized lines exist for this item — send user to cart to edit safely
            const hasCustomized = cart.some(c => (c.itemId || c.id) === item.id);
            if (hasCustomized && typeof showScreen === 'function') {
                showScreen('cart');
            }
            return;
        }
    }

    if (typeof updateCardQtyUI === 'function') {
        updateCardQtyUI(itemId);
    }
    if (typeof syncCart === 'function') syncCart();
};

// ─── Item Detail Modal ─────────────────────────────────────────────────────────
function openItemModal(itemId) {
    if (isSessionClosed()) return;

    const item = (window.AppState.menu?.items || []).find(i => i.id === itemId);
    if (!item) return;

    if (isCustomerItemUnavailable(item)) {
        showToast(itemUnavailableReason(item), 'warning');
        return;
    }

    currentModalItem = item;
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');
    const basePrice = Number(item.price ?? item.basePrice ?? 0) || 0;
    const effPrice = window.effectiveItemPrice(item);
    const hasDiscount = effPrice < basePrice;

    const itemName = window.currentLang === 'ar' && item.name_ar ? item.name_ar : item.name;
    const itemDesc = window.currentLang === 'ar' && item.description_ar ? item.description_ar : item.description;

    document.getElementById('modal-item-name').textContent = itemName;
    document.getElementById('modal-item-desc').textContent = itemDesc || '';

    const modalPriceEl = document.getElementById('modal-item-price');
    if (hasDiscount) {
        modalPriceEl.innerHTML = `
            <span style="color:var(--primary); font-size:20px; font-weight:700;">${currency} ${window.tNum(effPrice.toFixed(2))}</span>
            <span style="color:var(--text-muted); text-decoration:line-through; font-size:15px; margin-inline-start:8px;">${currency} ${window.tNum(basePrice.toFixed(2))}</span>`;
    } else {
        modalPriceEl.innerHTML = `<span style="color:var(--primary); font-size:20px; font-weight:700;">${currency} ${window.tNum(effPrice.toFixed(2))}</span>`;
    }

    const imgEl = document.getElementById('modal-image');
    const safeImgUrl = window.isSafeImageUrl(item.imageUrl) ? item.imageUrl.trim() : '';
    if (safeImgUrl) {
        imgEl.style.display = 'block';
        imgEl.innerHTML = `<img src="${window.escapeHtml(safeImgUrl)}" alt="${window.escapeHtml(item.name)}" loading="lazy" decoding="async"
            style="width:100%; height:100%; object-fit:cover; border-radius:inherit;">`;
    } else {
        imgEl.style.display = 'none';
        imgEl.innerHTML = '';
    }

    const modalQtyEl = document.getElementById('modal-qty');
    modalQtyEl.textContent = window.tNum(1);
    modalQtyEl.setAttribute('data-qty', '1');
    document.getElementById('modal-notes').value = '';

    const modContainer = document.getElementById('modal-modifiers');
    const addons = item.addons || [];
    const esc = window.escapeHtml;

    if (addons.length > 0) {
        let modHtml = `<h4 class="modifiers-title">${esc(window.t('addExtras'))}</h4>`;
        addons.forEach((addon, idx) => {
            const addonName = window.currentLang === 'ar' && addon.name_ar ? addon.name_ar : addon.name;
            modHtml += `
                <label class="modifier-row" for="mod-${idx}">
                    <div class="modifier-info">
                        <div class="modifier-name">${esc(addonName)}</div>
                        <div class="modifier-price">+${currency} ${window.tNum(Number(addon.price || 0).toFixed(2))}</div>
                    </div>
                    <input type="checkbox" id="mod-${idx}" value="${idx}" class="modifier-checkbox">
                </label>`;
        });
        modContainer.innerHTML = modHtml;
    } else {
        modContainer.innerHTML = '';
    }

    updateModalPrice();
    document.getElementById('item-modal').style.display = 'flex';
    document.body.style.overflow = 'hidden';
}

function closeModal() {
    document.getElementById('item-modal').style.display = 'none';
    document.body.style.overflow = '';
    currentModalItem = null;
}

function updateModalPrice() {
    if (!currentModalItem) return;
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');
    const basePrice = window.effectiveItemPrice(currentModalItem);
    let modPrice = 0;

    document.querySelectorAll('#modal-modifiers input[type="checkbox"]:checked').forEach(cb => {
        const idx = parseInt(cb.value, 10);
        if (currentModalItem.addons && currentModalItem.addons[idx]) {
            modPrice += Number(currentModalItem.addons[idx].price || 0);
        }
    });

    const qty = parseInt(document.getElementById('modal-qty').getAttribute('data-qty'), 10) || 1;
    const total = (basePrice + modPrice) * qty;
    document.getElementById('modal-add-btn').textContent = `${window.t('add')} — ${currency} ${window.tNum(total.toFixed(2))}`;
}

// ─── Modal Bindings ────────────────────────────────────────────────────────────
document.getElementById('modal-close')?.addEventListener('click', closeModal);
document.getElementById('modal-overlay')?.addEventListener('click', closeModal);
document.addEventListener('keydown', e => { if (e.key === 'Escape') closeModal(); });

document.getElementById('modal-qty-plus')?.addEventListener('click', () => {
    const el = document.getElementById('modal-qty');
    const currentVal = parseInt(el.getAttribute('data-qty'), 10) || 1;
    if (currentVal >= 20) {
        showToast(window.t('maxQtyReached'), 'warning');
        return;
    }
    const newVal = currentVal + 1;
    el.setAttribute('data-qty', newVal);
    el.textContent = window.tNum(newVal);
    updateModalPrice();
});

document.getElementById('modal-qty-minus')?.addEventListener('click', () => {
    const el = document.getElementById('modal-qty');
    const currentVal = parseInt(el.getAttribute('data-qty'), 10) || 1;
    const newVal = Math.max(1, currentVal - 1);
    el.setAttribute('data-qty', newVal);
    el.textContent = window.tNum(newVal);
    updateModalPrice();
});

document.getElementById('modal-modifiers')?.addEventListener('change', updateModalPrice);

let isAddingToCart = false;
document.getElementById('modal-add-btn')?.addEventListener('click', () => {
    if (isAddingToCart) return;
    if (!currentModalItem) return;
    if (isSessionClosed()) return;
    isAddingToCart = true;

    const targetItem = currentModalItem;
    const qty = parseInt(document.getElementById('modal-qty').getAttribute('data-qty'), 10) || 1;
    const notes = (document.getElementById('modal-notes')?.value || '').trim();
    const selectedMods = [];

    document.querySelectorAll('#modal-modifiers input[type="checkbox"]:checked').forEach(cb => {
        const idx = parseInt(cb.value, 10);
        if (targetItem.addons && targetItem.addons[idx]) {
            selectedMods.push({
                name: targetItem.addons[idx].name,
                name_ar: targetItem.addons[idx].name_ar || '',
                price: Number(targetItem.addons[idx].price || 0),
            });
        }
    });

    const displayPrice = window.effectiveItemPrice(targetItem);

    if (typeof calculateCartTotals === 'function' && calculateCartTotals().totalItems + qty > 50) {
        showToast(window.t('cartFullLimit'), 'warning');
        isAddingToCart = false;
        return;
    }

    const selectedModsKey = window.canonicalizeModifiers(selectedMods);
    const existingIdx = (window.AppState.cart || []).findIndex(c =>
        (c.itemId || c.id) === targetItem.id &&
        String(c.specialInstructions || '').trim() === notes &&
        window.canonicalizeModifiers(c.modifiers || c.addons) === selectedModsKey
    );

    if (existingIdx >= 0) {
        const prevQty = window.AppState.cart[existingIdx].quantity || 0;
        const nextQty = prevQty + qty;
        if (nextQty > 20) {
            showToast(window.t('maxQtyReached'), 'warning');
            window.AppState.cart[existingIdx].quantity = 20;
        } else {
            window.AppState.cart[existingIdx].quantity = nextQty;
        }
        if (!window.AppState.cart[existingIdx].lineId) {
            window.AppState.cart[existingIdx].lineId = `line_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
        }
    } else {
        window.AppState.cart.push({
            lineId: `line_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`,
            itemId: targetItem.id,
            name: targetItem.name,
            name_ar: targetItem.name_ar || '',
            price: displayPrice,
            quantity: qty,
            modifiers: selectedMods,
            specialInstructions: notes,
        });
    }

    if (navigator.vibrate) {
        try { navigator.vibrate(50); } catch (_) {}
    }

    const itemName = window.currentLang === 'ar' && targetItem.name_ar ? targetItem.name_ar : targetItem.name;
    closeModal();
    if (typeof syncCart === 'function') syncCart();
    if (typeof updateCardQtyUI === 'function') updateCardQtyUI(targetItem.id);
    showToast(`${itemName} ${window.t('addedToCart')}`, 'success', 2000);
    setTimeout(() => { isAddingToCart = false; }, 300);
});

window.refreshMenuAvailability = async function() {
    const branchIds = Array.isArray(window.AppState.params?.branchIds) ? window.AppState.params.branchIds : [];
    const branchId = branchIds[0] || '';
    if (!branchId) return;

    try {
        console.log('[QR] Refreshing menu item availability...');
        const menuQuery = db.collection('menu_items')
            .where('branchIds', 'array-contains', branchId)
            .where('isAvailable', '==', true);
        const itemsSnap = await menuQuery.get();

        if (!window.AppState.menu) window.AppState.menu = { items: [], categories: [] };

        const cleanBranchId = branchId.trim();
        const updatedItems = itemsSnap.docs.map(d => {
            const data = d.data();
            let isManual = false;
            if (data.manualOutOfStockBranches && Array.isArray(data.manualOutOfStockBranches)) {
                isManual = data.manualOutOfStockBranches.map(id => String(id).trim()).includes(cleanBranchId);
            } else if (String(data.outOfStockOverrideSource || '').trim() === 'manual') {
                const legacy = Array.isArray(data.outOfStockBranches)
                    ? data.outOfStockBranches.map(id => String(id).trim())
                    : [];
                isManual = legacy.includes(cleanBranchId);
            }
            let isIngredient = false;
            if (window.AppState.recipeStockControlEnabled) {
                const computed = Array.isArray(data.computedIngredientOutOfStockBranches)
                    ? data.computedIngredientOutOfStockBranches.map(id => String(id).trim())
                    : [];
                const dynamic = Array.isArray(data.dynamicOutOfStockBranches)
                    ? data.dynamicOutOfStockBranches.map(id => String(id).trim())
                    : [];
                isIngredient = computed.includes(cleanBranchId) || dynamic.includes(cleanBranchId);
            }
            const isOOS = isManual || isIngredient;
            return {
                id: d.id,
                ...data,
                isOutOfStock: isOOS,
                availability: {
                    isAvailable: !isOOS,
                    isIngredientOutOfStock: isIngredient,
                    severity: isOOS ? 'out' : 'ok',
                    reason: isOOS ? (isManual ? 'Manually marked out of stock' : 'Required ingredients are out of stock') : 'Available'
                }
            };
        }).filter(item => {
            if (typeof customerVisibleMenuItem === 'function') {
                return customerVisibleMenuItem(item);
            }
            return true;
        });

        window.AppState.menu.items = updatedItems;
        if (typeof renderMenu === 'function') {
            renderMenu(document.getElementById('menu-search')?.value || '', true);
        }
        console.log('[QR] Menu availability refreshed.');
    } catch (err) {
        console.warn('[QR] Failed to refresh menu items availability:', err);
    }
};
