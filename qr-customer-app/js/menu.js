// js/menu.js
// Handles menu rendering, category filtering, and item modals

let activeCategory = 'all';

function isSessionClosed() {
    const session = window.AppState.session;
    if (!session) return false;
    const status = String(session.status || '').toLowerCase();
    if (status === 'closed') {
        if (typeof showToast === 'function') {
            showToast(window.t('sessionClosed') || 'This session has been closed. Please scan the QR code again.', 'error');
        }
        if (typeof showScreen === 'function') showScreen('closed');
        return true;
    }
    return false;
}
let currentModalItem = null;
let activeTags = new Set();
let lastRenderedCacheKey = '';

// Build a cache key from items + language so we only wipe DOM when data changes,
// NOT when the user switches language (which would cause image flashing).
function _menuRenderCacheKey(items) {
    return JSON.stringify(items) + '|' + (window.currentLang || 'en');
}

window.resetMenuCache = function() {
    lastRenderedCacheKey = '';
};

// ─── Language-Only Text Patch (no DOM wipe, no image reload) ──────────────────
// Called by setLanguage() instead of resetMenuCache() + renderMenu().
// Only updates text nodes inside already-rendered cards.
window.patchMenuLanguage = function() {
    const container = document.getElementById('menu-items');
    if (!container) return;
    const items = window.AppState.menu ? (window.AppState.menu.items || []) : [];
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');

    container.querySelectorAll('.menu-item-card').forEach(card => {
        const itemId = card.getAttribute('data-id');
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

        // Patch price
        const price = item.price || item.basePrice || 0;
        const discountedPrice = item.discountedPrice;
        const hasDiscount = discountedPrice && discountedPrice > 0 && discountedPrice < price;
        const displayPrice = hasDiscount ? discountedPrice : price;
        const priceRowEl = card.querySelector('.item-price-row');
        if (priceRowEl && !card.classList.contains('oos-card')) {
            if (hasDiscount) {
                priceRowEl.innerHTML = `<span class="item-price">${currency} ${window.tNum(displayPrice.toFixed(2))}</span>
                   <span class="item-price-original">${currency} ${window.tNum(price.toFixed(2))}</span>`;
            } else {
                priceRowEl.innerHTML = `<span class="item-price">${currency} ${window.tNum(price.toFixed(2))}</span>`;
            }
        }

        // Patch calories badge
        const calBadge = card.querySelector('.calories-badge');
        if (calBadge && item.calories) {
            calBadge.textContent = `🔥 ${window.tNum(item.calories)} ${window.t('kcal')}`;
        }

        // Patch add button label (only when showing the simple "Add" button, not qty control)
        const addBtn = card.querySelector('.card-add-btn');
        if (addBtn) {
            // Rebuild inner html preserving SVG
            addBtn.innerHTML = `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg> ${window.t('add')}`;
        }

        // Patch qty value (if qty control is showing) — read from cart, not text content
        const qtyVal = card.querySelector('.card-qty-value');
        if (qtyVal) {
            const totalQty = (window.AppState.cart || [])
                .filter(c => (c.itemId || c.id) === itemId)
                .reduce((sum, c) => sum + c.quantity, 0);
            if (totalQty > 0) qtyVal.textContent = window.tNum(totalQty);
        }
    });

    // Update cache key so next renderMenu() call knows language is now baked in
    const items2 = window.AppState.menu ? (window.AppState.menu.items || []) : [];
    lastRenderedCacheKey = _menuRenderCacheKey(items2);
};

// ─── Helper: Get Item Tags ───────────────────────────────────────────────────
function getItemTags(item) {
    if (!item) return [];
    let itemTags = [];
    
    // Parse tags (handles arrays, string lists, and Firestore maps)
    if (Array.isArray(item.tags)) {
        itemTags = item.tags.map(t => String(t).toLowerCase().replace(/[\s-]/g, ''));
    } else if (item.tags && typeof item.tags === 'object') {
        for (let key in item.tags) {
            if (item.tags[key] === true) {
                itemTags.push(key.toLowerCase().replace(/[\s-]/g, ''));
            }
        }
    } else if (typeof item.tags === 'string') {
        itemTags = item.tags.split(',').map(t => t.trim().toLowerCase().replace(/[\s-]/g, ''));
    }
    
    // Vegetarian / Non-Vegetarian mapping
    if (item.isVeg === true) {
        itemTags.push('veg');
    } else if (item.isVeg === false || item.isNonVeg === true) {
        itemTags.push('nonveg');
    }
    
    // Healthy mapping (calories < 500 is healthy)
    const caloriesVal = parseInt(item.calories);
    const hasHealthyCalories = !isNaN(caloriesVal) && caloriesVal > 0 && caloriesVal < 500;
    if (item.isHealthy === true || itemTags.includes('healthy') || hasHealthyCalories) {
        if (!itemTags.includes('healthy')) {
            itemTags.push('healthy');
        }
    }
    
    // Spicy mapping
    if (item.isSpicy === true || itemTags.includes('spicy')) {
        if (!itemTags.includes('spicy')) {
            itemTags.push('spicy');
        }
    }
    
    return itemTags;
}

// ─── Category Tabs ─────────────────────────────────────────────────────────────
function renderCategories() {
    if (!window.AppState?.menu) return; // C1: guard against null menu during init
    const container = document.getElementById('category-tabs');
    if (!container) return;
    const categories = window.AppState.menu.categories || [];
    const items = window.AppState.menu.items || [];
    const branchInfo = window.AppState.branchInfo || {};

    // Update table name in menu header
    const tableNameEl = document.getElementById('menu-table-name');
    if (tableNameEl) {
        let tName = branchInfo.tableName || window.AppState.params.tableId || '';
        if (window.currentLang === 'ar' && branchInfo.tableName_ar) {
            tName = branchInfo.tableName_ar;
        }
        tableNameEl.textContent = tName;
    }

    // Only show categories that have at least one available item
    const categoriesWithItems = categories.filter(cat => {
        if (cat.isActive === false) return false;
        return items.some(item => item.categoryId === cat.id);
    });
    categoriesWithItems.sort((a, b) => (a.sortOrder || a.index || 0) - (b.sortOrder || b.index || 0));

    let html = `<button class="tab-btn${activeCategory === 'all' ? ' active' : ''}" data-id="all">${window.currentLang === 'ar' ? 'الكل' : 'All'}</button>`;
    categoriesWithItems.forEach(cat => {
        const catName = window.currentLang === 'ar' && cat.name_ar ? cat.name_ar : cat.name;
        html += `<button class="tab-btn${activeCategory === cat.id ? ' active' : ''}" data-id="${escapeHtml(cat.id)}">${escapeHtml(catName || 'Category')}</button>`;
    });
    container.innerHTML = html;
    container.querySelectorAll('.tab-btn').forEach(btn => {
        btn.addEventListener('click', e => {
            container.querySelectorAll('.tab-btn').forEach(b => b.classList.remove('active'));
            e.currentTarget.classList.add('active');
            activeCategory = e.currentTarget.getAttribute('data-id');
            renderMenu(document.getElementById('menu-search').value);
        });
    });
}

// ─── Helper: Update Card Quantity UI ─────────────────────────────────────────
function updateCardQtyUI(itemId) {
    if (!window.AppState?.menu) return; // C3: guard against null menu
    const card = document.querySelector(`.menu-item-card[data-id="${itemId}"]`);
    if (!card) return;
    
    const item = (window.AppState.menu.items || []).find(i => i.id === itemId);
    if (!item) return;
    
    const bottomRow = card.querySelector('.item-bottom-row');
    if (!bottomRow) return;
    
    const totalQty = (window.AppState.cart || []).filter(c => (c.itemId || c.id) === itemId).reduce((sum, c) => sum + c.quantity, 0);
    
    // Generate new button HTML
    let addBtnHtml = '';
    const isOOS = isCustomerItemUnavailable(item);
    if (isOOS) return;

    if (totalQty > 0) {
        addBtnHtml = `
            <div class="card-qty-control" onclick="event.stopPropagation();">
                <button class="card-qty-btn" onclick="updateItemQty('${escapeHtml(item.id)}', -1, event)">
                    <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="5" y1="12" x2="19" y2="12"></line></svg>
                </button>
                <span class="card-qty-value">${window.tNum(totalQty)}</span>
                <button class="card-qty-btn" onclick="updateItemQty('${escapeHtml(item.id)}', 1, event)">
                    <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg>
                </button>
            </div>
        `;
    } else {
        addBtnHtml = `
            <div class="card-add-btn" onclick="updateItemQty('${escapeHtml(item.id)}', 1, event)">
                <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg> ${window.t('add')}
            </div>
        `;
    }
    
    // Remove existing card-qty-control or card-add-btn
    const existingControl = bottomRow.querySelector('.card-qty-control') || bottomRow.querySelector('.card-add-btn');
    if (existingControl) {
        existingControl.remove();
    }
    
    // Insert new control
    bottomRow.insertAdjacentHTML('beforeend', addBtnHtml);
}

// ─── Menu Grid ─────────────────────────────────────────────────────────────────
function renderMenu(searchQuery = '', updateQty = false) {
    if (!window.AppState?.menu) return; // C2: guard against null menu during init
    const container = document.getElementById('menu-items');
    if (!container) return;
    const items = window.AppState.menu.items || [];
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');

    // 1. If items structure changed, do a full render of all items in DOM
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

    // Normalize search query
    const lowerQ = searchQuery ? searchQuery.toLowerCase().trim() : '';

    // 2. Loop through DOM elements and toggle visibility / update quantities
    let visibleCount = 0;
    
    container.querySelectorAll('.menu-item-card').forEach(card => {
        const itemId = card.getAttribute('data-id');
        const item = items.find(i => i.id === itemId);
        if (!item) {
            card.style.display = 'none';
            return;
        }

        // Category filter
        if (activeCategory !== 'all' && item.categoryId !== activeCategory) {
            card.style.display = 'none';
            return;
        }

        // Search query filter
        if (lowerQ) {
            const nameMatch = (item.name && item.name.toLowerCase().includes(lowerQ)) || (item.name_ar && item.name_ar.toLowerCase().includes(lowerQ));
            const descMatch = (item.description && item.description.toLowerCase().includes(lowerQ)) || (item.description_ar && item.description_ar.toLowerCase().includes(lowerQ));
            if (!nameMatch && !descMatch) {
                card.style.display = 'none';
                return;
            }
        }

        // Tags filter
        if (activeTags.size > 0) {
            const itemTags = getItemTags(item);
            let tagMatch = true;
            for (let tag of activeTags) {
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

        // If it passed all filters, show it and (optionally) sync quantity control
        card.style.display = '';
        if (updateQty) updateCardQtyUI(itemId);
        visibleCount++;
    });

    // 3. Update the empty placeholder visibility and content
    const emptyPlaceholder = document.getElementById('menu-empty-placeholder');
    if (emptyPlaceholder) {
        if (visibleCount === 0) {
            const emptyTextEl = document.getElementById('menu-empty-text');
            if (emptyTextEl) {
                emptyTextEl.textContent = lowerQ
                    ? (window.currentLang === 'ar' ? 'لا توجد عناصر تطابق بحثك' : 'No items match your search')
                    : (window.currentLang === 'ar' ? 'لا توجد عناصر في هذا القسم' : 'No items in this category');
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
    // Manual out-of-stock is always respected across all tiers.
    // Ingredient-based out-of-stock is pre-gated by the backend / optimistic load,
    // so we can trust item.isOutOfStock directly.
    if (item.isOutOfStock === true) return true;
    if (item.availability && item.availability.isAvailable === false) return true;
    return false;
}

function itemUnavailableReason(item) {
    return item?.availability?.reason || 'This item is currently unavailable.';
}

function buildMenuCard(item, currency) {
    const price = item.price || item.basePrice || 0;
    const discountedPrice = item.discountedPrice;
    const hasDiscount = discountedPrice && discountedPrice > 0 && discountedPrice < price;
    const displayPrice = hasDiscount ? discountedPrice : price;
    const isPopular = item.isPopular === true;
    const isOOS = isCustomerItemUnavailable(item);

    const priceHtml = hasDiscount
        ? `<span class="item-price">${currency} ${window.tNum(displayPrice.toFixed(2))}</span>
           <span class="item-price-original">${currency} ${window.tNum(price.toFixed(2))}</span>`
        : `<span class="item-price">${currency} ${window.tNum(price.toFixed(2))}</span>`;

    const badges = [
        isOOS ? `<span class="oos-badge">Out of Stock</span>` : '',
        isPopular && !isOOS ? `<span class="popular-badge">⭐ Popular</span>` : '',
    ].filter(Boolean).join('');

    const itemTags = getItemTags(item);

    let dietaryHtml = '';
    if (itemTags.includes('veg')) dietaryHtml += `<span class="dietary-icon veg" title="Vegetarian"><svg width="14" height="14" viewBox="0 0 16 16" fill="none"><rect x="1.5" y="1.5" width="13" height="13" stroke="#10b981" stroke-width="1.5" rx="2"/><circle cx="8" cy="8" r="3.5" fill="#10b981"/></svg></span>`;
    if (itemTags.includes('nonveg')) dietaryHtml += `<span class="dietary-icon non-veg" title="Non-Vegetarian"><svg width="14" height="14" viewBox="0 0 16 16" fill="none"><rect x="1.5" y="1.5" width="13" height="13" stroke="#ef4444" stroke-width="1.5" rx="2"/><circle cx="8" cy="8" r="3.5" fill="#ef4444"/></svg></span>`;
    if (itemTags.includes('healthy')) dietaryHtml += `<span class="dietary-icon healthy" title="Healthy">🥗</span>`;
    if (itemTags.includes('spicy')) dietaryHtml += `<span class="dietary-icon spicy" title="Spicy">🌶️</span>`;
    
    if (item.calories) {
        dietaryHtml += `<span class="calories-badge">🔥 ${window.tNum(item.calories)} ${window.t('kcal')}</span>`;
    }

    let addBtnHtml = '';
    if (!isOOS) {
        const totalQty = (window.AppState.cart || []).filter(c => (c.itemId || c.id) === item.id).reduce((sum, c) => sum + c.quantity, 0);
        if (totalQty > 0) {
            addBtnHtml = `
                <div class="card-qty-control" onclick="event.stopPropagation();">
                    <button class="card-qty-btn" onclick="updateItemQty('${escapeHtml(item.id)}', -1, event)">
                        <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="5" y1="12" x2="19" y2="12"></line></svg>
                    </button>
                    <span class="card-qty-value">${window.tNum(totalQty)}</span>
                    <button class="card-qty-btn" onclick="updateItemQty('${escapeHtml(item.id)}', 1, event)">
                        <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg>
                    </button>
                </div>
            `;
        } else {
            addBtnHtml = `<div class="card-add-btn" onclick="updateItemQty('${escapeHtml(item.id)}', 1, event)"><svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg> ${window.t('add')}</div>`;
        }
    }

    const imageHtml = item.imageUrl
        ? `<div class="item-image-wrap" ${isOOS ? 'style="opacity:0.45;"' : ''}>
               <img class="item-image" src="${escapeHtml(item.imageUrl)}"
                    alt="${escapeHtml(item.name)}" loading="lazy" decoding="async"
                    onerror="this.parentElement.style.display='none'">
           </div>`
        : '';

    const itemName = window.currentLang === 'ar' && item.name_ar ? item.name_ar : item.name;
    const itemDesc = window.currentLang === 'ar' && item.description_ar ? item.description_ar : item.description;

    return `
        <div class="menu-item-card${isOOS ? ' oos-card' : ''}" data-id="${escapeHtml(item.id)}" onclick="openItemModal('${escapeHtml(item.id)}')">
            <div class="item-info">
                ${badges}
                <div class="item-name">${escapeHtml(itemName)}</div>
                ${itemDesc ? `<div class="item-desc">${escapeHtml(itemDesc)}</div>` : ''}
                ${dietaryHtml ? `<div class="dietary-row">${dietaryHtml}</div>` : ''}
                <div class="item-bottom-row">
                    <div class="item-price-row">${isOOS ? `<span class="item-oos-text">${window.t('outOfStock')}</span>` : priceHtml}</div>
                    ${addBtnHtml}
                </div>
            </div>
            ${imageHtml}
        </div>`;
}

// ─── Search & Tags ──────────────────────────────────────────────────────────────
document.getElementById('menu-search')?.addEventListener('input', (e) => { // C8: optional chaining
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
        renderMenu(document.getElementById('menu-search').value.trim());
    });
});

window.updateItemQty = function(itemId, delta, event) {
    if (event) event.stopPropagation();
    if (!window.AppState?.menu) return; // C4: guard against null menu
    if (isSessionClosed()) return;

    const item = (window.AppState.menu.items || []).find(i => i.id === itemId);
    if (!item) return;

    if (delta > 0) {
        // If the item has addons, open the modal instead of instantly adding without options
        if (item.addons && item.addons.length > 0) {
            openItemModal(itemId);
            return;
        }

        if (delta > 0 && typeof calculateCartTotals === 'function') {
            if (calculateCartTotals().totalItems + delta > 50) {
                showToast(window.t('cartFullLimit') || 'Cart cannot exceed 50 items.', 'warning');
                return;
            }
        }

        const displayPrice = item.discountedPrice || item.price || item.basePrice || 0;
        
        // Find if this exact item (no addons/notes) is in cart
        const existingIdx = window.AppState.cart.findIndex(c => (c.itemId || c.id) === item.id && (!c.modifiers || c.modifiers.length === 0) && !c.specialInstructions);
        if (existingIdx >= 0) {
            const newQty = (window.AppState.cart[existingIdx].quantity || 0) + delta;
            if (newQty > 20) {
                showToast(window.t('maxQtyReached') || 'Maximum 20 per item.', 'warning');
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
        
        // Haptic feedback
        if (navigator.vibrate) {
            try { navigator.vibrate(50); } catch (_) {}
        }
    } else {
        // Find the item in cart and decrement (last added)
        let existingIdx = -1;
        for (let i = window.AppState.cart.length - 1; i >= 0; i--) {
            if ((window.AppState.cart[i].itemId || window.AppState.cart[i].id) === item.id) { existingIdx = i; break; }
        }
        if (existingIdx >= 0) {
            window.AppState.cart[existingIdx].quantity += delta;
            if (window.AppState.cart[existingIdx].quantity <= 0) {
                window.AppState.cart.splice(existingIdx, 1);
            }
        }
    }
    
    // Immediate local card update for instant response!
    if (typeof updateCardQtyUI === 'function') {
        updateCardQtyUI(itemId);
    }

    // Sync cart (which triggers updateCartUI and handles menu card rendering)
    if (typeof syncCart === 'function') syncCart();
};

// ─── Item Detail Modal ─────────────────────────────────────────────────────────
function openItemModal(itemId) {
    if (isSessionClosed()) return;

    const item = (window.AppState.menu.items || []).find(i => i.id === itemId);
    if (!item) return;

    // Block out-of-stock items
    if (isCustomerItemUnavailable(item)) {
        showToast(itemUnavailableReason(item), 'warning');
        return;
    }

    currentModalItem = item;
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');
    const price = item.price || item.basePrice || 0;
    const discountedPrice = item.discountedPrice;
    const hasDiscount = discountedPrice && discountedPrice > 0 && discountedPrice < price;
    const displayPrice = hasDiscount ? discountedPrice : price;

    const itemName = window.currentLang === 'ar' && item.name_ar ? item.name_ar : item.name;
    const itemDesc = window.currentLang === 'ar' && item.description_ar ? item.description_ar : item.description;

    document.getElementById('modal-item-name').textContent = itemName;
    document.getElementById('modal-item-desc').textContent = itemDesc || '';

    // Price display
    const modalPriceEl = document.getElementById('modal-item-price');
    if (hasDiscount) {
        modalPriceEl.innerHTML = `
            <span style="color:var(--primary); font-size:20px; font-weight:700;">${currency} ${window.tNum(displayPrice.toFixed(2))}</span>
            <span style="color:var(--text-muted); text-decoration:line-through; font-size:15px; margin-left:8px;">${currency} ${window.tNum(price.toFixed(2))}</span>`;
    } else {
        modalPriceEl.innerHTML = `<span style="color:var(--primary); font-size:20px; font-weight:700;">${currency} ${window.tNum(displayPrice.toFixed(2))}</span>`;
    }

    // Image
    const imgEl = document.getElementById('modal-image');
    if (item.imageUrl) {
        imgEl.style.display = 'block';
        imgEl.innerHTML = `<img src="${escapeHtml(item.imageUrl)}" alt="${escapeHtml(item.name)}" loading="lazy" decoding="async"
            style="width:100%; height:100%; object-fit:cover; border-radius:inherit;"
            onerror="this.parentElement.style.display='none'">`;
    } else {
        imgEl.style.display = 'none';
    }

    // Reset qty & notes
    const modalQtyEl = document.getElementById('modal-qty');
    modalQtyEl.textContent = window.tNum(1);
    modalQtyEl.setAttribute('data-qty', '1');
    document.getElementById('modal-notes').value = '';

    // Addons / Modifiers
    const modContainer = document.getElementById('modal-modifiers');
    const addons = item.addons || [];

    if (addons.length > 0) {
        let modHtml = `<h4 class="modifiers-title">${window.currentLang === 'ar' ? 'إضافات' : 'Add Extras'}</h4>`;
        addons.forEach((addon, idx) => {
            const addonName = window.currentLang === 'ar' && addon.name_ar ? addon.name_ar : addon.name;
            modHtml += `
                <label class="modifier-row" for="mod-${idx}">
                    <div class="modifier-info">
                        <div class="modifier-name">${escapeHtml(addonName)}</div>
                        <div class="modifier-price">+${currency} ${window.tNum((addon.price || 0).toFixed(2))}</div>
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
    document.body.style.overflow = 'hidden'; // Prevent background scroll
}

function closeModal() {
    document.getElementById('item-modal').style.display = 'none';
    document.body.style.overflow = '';
    currentModalItem = null;
}

function updateModalPrice() {
    if (!currentModalItem) return;
    const currency = window.t((window.AppState.branchInfo || {}).currency || 'QAR');
    const basePrice = (currentModalItem.discountedPrice || currentModalItem.price || currentModalItem.basePrice || 0);
    let modPrice = 0;

    document.querySelectorAll('#modal-modifiers input[type="checkbox"]:checked').forEach(cb => {
        const idx = parseInt(cb.value);
        if (currentModalItem.addons && currentModalItem.addons[idx]) {
            modPrice += (currentModalItem.addons[idx].price || 0);
        }
    });

    const qty = parseInt(document.getElementById('modal-qty').getAttribute('data-qty')) || 1;
    const total = (basePrice + modPrice) * qty;
    document.getElementById('modal-add-btn').textContent = `${window.t('add')} — ${currency} ${window.tNum(total.toFixed(2))}`;
}

// ─── Modal Bindings ────────────────────────────────────────────────────────────
document.getElementById('modal-close').addEventListener('click', closeModal);
document.getElementById('modal-overlay').addEventListener('click', closeModal);
document.addEventListener('keydown', e => { if (e.key === 'Escape') closeModal(); });

document.getElementById('modal-qty-plus').addEventListener('click', () => {
    const el = document.getElementById('modal-qty');
    const currentVal = parseInt(el.getAttribute('data-qty')) || 1;
    const newVal = Math.min(20, currentVal + 1);
    el.setAttribute('data-qty', newVal);
    el.textContent = window.tNum(newVal);
    updateModalPrice();
});
document.getElementById('modal-qty-minus').addEventListener('click', () => {
    const el = document.getElementById('modal-qty');
    const currentVal = parseInt(el.getAttribute('data-qty')) || 1;
    const newVal = Math.max(1, currentVal - 1);
    el.setAttribute('data-qty', newVal);
    el.textContent = window.tNum(newVal);
    updateModalPrice();
});

document.getElementById('modal-modifiers').addEventListener('change', updateModalPrice);

let isAddingToCart = false;
document.getElementById('modal-add-btn').addEventListener('click', () => {
    if (isAddingToCart) return;
    if (!currentModalItem) return;
    if (isSessionClosed()) return;
    isAddingToCart = true;

    const targetItem = currentModalItem; // Safe local copy before modal closure
    const qty = parseInt(document.getElementById('modal-qty').getAttribute('data-qty')) || 1;
    const notes = (document.getElementById('modal-notes')?.value || '').trim();
    const selectedMods = [];

    document.querySelectorAll('#modal-modifiers input[type="checkbox"]:checked').forEach(cb => {
        const idx = parseInt(cb.value);
        if (targetItem.addons && targetItem.addons[idx]) {
            selectedMods.push({
                name: targetItem.addons[idx].name,
                name_ar: targetItem.addons[idx].name_ar || '',
                price: targetItem.addons[idx].price || 0,
            });
        }
    });

    const displayPrice = targetItem.discountedPrice || targetItem.price || targetItem.basePrice || 0;

    if (typeof calculateCartTotals === 'function' && calculateCartTotals().totalItems + qty > 50) {
        showToast(window.t('cartFullLimit') || 'Cart cannot exceed 50 items.', 'warning');
        isAddingToCart = false;
        return;
    }

    // Check if identical item+mods already in cart — merge quantities
    const existingIdx = window.AppState.cart.findIndex(c =>
        (c.itemId || c.id) === targetItem.id &&
        (c.specialInstructions || '') === notes &&
        JSON.stringify(c.modifiers || []) === JSON.stringify(selectedMods)
    );

    if (existingIdx >= 0) {
        window.AppState.cart[existingIdx].quantity = Math.min(
            20, (window.AppState.cart[existingIdx].quantity || 0) + qty
        );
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

    // Haptic feedback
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

// ─── Utility ───────────────────────────────────────────────────────────────────
function escapeHtml(str) {
    if (!str) return '';
    return String(str)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
}

window.refreshMenuAvailability = async function() {
    const branchIds = Array.isArray(window.AppState.params?.branchIds) ? window.AppState.params.branchIds : [];
    const branchId = branchIds[0] || '';
    if (!branchId) return;

    try {
        console.log('[QR] Refreshing menu item availability...');
        const menuQuery = db.collection('menu_items')
            .where('branchIds', 'array-contains', branchId);
        const itemsSnap = await menuQuery.get();
        
        if (!window.AppState.menu) window.AppState.menu = { items: [], categories: [] };
        
        const updatedItems = itemsSnap.docs.map(d => {
            const data = d.data();
            const cleanBranchId = branchId.trim();
            // Manual out-of-stock check
            let isManual = false;
            if (data.manualOutOfStockBranches && Array.isArray(data.manualOutOfStockBranches)) {
                isManual = data.manualOutOfStockBranches.map(id => String(id).trim()).includes(cleanBranchId);
            } else if ((data.outOfStockOverrideSource || '').toString().trim() === 'manual') {
                const legacy = data.outOfStockBranches && Array.isArray(data.outOfStockBranches)
                    ? data.outOfStockBranches.map(id => String(id).trim())
                    : [];
                isManual = legacy.includes(cleanBranchId);
            }
            // Ingredient-based out-of-stock check (only if tier allows it)
            let isIngredient = false;
            if (window.AppState.recipeStockControlEnabled) {
                const computed = data.computedIngredientOutOfStockBranches && Array.isArray(data.computedIngredientOutOfStockBranches)
                    ? data.computedIngredientOutOfStockBranches.map(id => String(id).trim())
                    : [];
                const dynamic = data.dynamicOutOfStockBranches && Array.isArray(data.dynamicOutOfStockBranches)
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
