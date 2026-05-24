// js/menu.js
// Handles menu rendering, category filtering, and item modals

let activeCategory = 'all';
let currentModalItem = null;
let activeTags = new Set();

// ─── Category Tabs ─────────────────────────────────────────────────────────────
function renderCategories() {
    const container = document.getElementById('category-tabs');
    const categories = window.AppState.menu.categories || [];
    const items = window.AppState.menu.items || [];
    const branchInfo = window.AppState.branchInfo || {};

    // Update table name in menu header
    const tableNameEl = document.getElementById('menu-table-name');
    if (tableNameEl) tableNameEl.textContent = branchInfo.tableName || window.AppState.params.tableId || '';

    // Only show categories that have at least one available item
    const categoriesWithItems = categories.filter(cat => {
        if (cat.isActive === false) return false;
        return items.some(item => item.categoryId === cat.id);
    });
    categoriesWithItems.sort((a, b) => (a.sortOrder || a.index || 0) - (b.sortOrder || b.index || 0));

    let html = `<button class="tab-btn active" data-id="all">${window.currentLang === 'ar' ? 'الكل' : 'All'}</button>`;
    categoriesWithItems.forEach(cat => {
        const catName = window.currentLang === 'ar' && cat.name_ar ? cat.name_ar : cat.name;
        html += `<button class="tab-btn" data-id="${cat.id}">${escapeHtml(catName || 'Category')}</button>`;
    });
    container.innerHTML = html;
    container.querySelectorAll('.tab-btn').forEach(btn => {
        btn.addEventListener('click', e => {
            container.querySelectorAll('.tab-btn').forEach(b => b.classList.remove('active'));
            e.target.classList.add('active');
            activeCategory = e.target.getAttribute('data-id');
            renderMenu(document.getElementById('menu-search').value);
        });
    });
}

// ─── Menu Grid ─────────────────────────────────────────────────────────────────
function renderMenu(searchQuery = '') {
    const container = document.getElementById('menu-items');
    let items = window.AppState.menu.items || [];
    const currency = (window.AppState.branchInfo || {}).currency || 'QAR';

    // Filter by category
    if (activeCategory !== 'all') {
        items = items.filter(item => item.categoryId === activeCategory);
    }

    // Filter by search
    if (searchQuery) {
        const lowerQ = searchQuery.toLowerCase();
        items = items.filter(item => {
            const nameMatch = (item.name && item.name.toLowerCase().includes(lowerQ)) || (item.name_ar && item.name_ar.toLowerCase().includes(lowerQ));
            const descMatch = (item.description && item.description.toLowerCase().includes(lowerQ)) || (item.description_ar && item.description_ar.toLowerCase().includes(lowerQ));
            return nameMatch || descMatch;
        });
    }

    // Filter by tags
    if (activeTags.size > 0) {
        items = items.filter(item => {
            let itemTags = [];
            if (Array.isArray(item.tags)) itemTags = item.tags.map(t => String(t).toLowerCase().replace(/[\s-]/g, ''));
            else if (typeof item.tags === 'string') itemTags = item.tags.split(',').map(t => t.trim().toLowerCase().replace(/[\s-]/g, ''));
            
            if (item.isVeg === true) itemTags.push('veg');
            if (item.isNonVeg === true) itemTags.push('nonveg');
            if (item.isHealthy === true) itemTags.push('healthy');
            if (item.isSpicy === true) itemTags.push('spicy');
            
            for (let tag of activeTags) {
                if (!itemTags.includes(tag)) return false;
            }
            return true;
        });
    }

    if (items.length === 0) {
        container.innerHTML = `
            <div class="empty-search">
                <div style="font-size:48px; margin-bottom:12px;">🍽️</div>
                <div style="font-size:16px; font-weight:600; color:var(--text-muted);">
                    ${searchQuery ? (window.currentLang === 'ar' ? 'لا توجد عناصر تطابق بحثك' : 'No items match your search') : (window.currentLang === 'ar' ? 'لا توجد عناصر في هذا القسم' : 'No items in this category')}
                </div>
            </div>`;
        return;
    }

    // Group by category for visual separation
    const html = items.map(item => buildMenuCard(item, currency)).join('');
    container.innerHTML = html;
}

function isCustomerItemUnavailable(item) {
    if (!item) return true;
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
        ? `<span class="item-price">${currency} ${displayPrice.toFixed(2)}</span>
           <span class="item-price-original">${currency} ${price.toFixed(2)}</span>`
        : `<span class="item-price">${currency} ${price.toFixed(2)}</span>`;

    const badges = [
        isOOS ? `<span class="oos-badge">Out of Stock</span>` : '',
        isPopular && !isOOS ? `<span class="popular-badge">⭐ Popular</span>` : '',
    ].filter(Boolean).join('');

    let itemTags = [];
    if (Array.isArray(item.tags)) itemTags = item.tags.map(t => String(t).toLowerCase().replace(/[\s-]/g, ''));
    else if (typeof item.tags === 'string') itemTags = item.tags.split(',').map(t => t.trim().toLowerCase().replace(/[\s-]/g, ''));
    
    if (item.isVeg === true) itemTags.push('veg');
    if (item.isNonVeg === true) itemTags.push('nonveg');
    if (item.isHealthy === true) itemTags.push('healthy');
    if (item.isSpicy === true) itemTags.push('spicy');

    let dietaryHtml = '';
    if (itemTags.includes('veg')) dietaryHtml += `<span class="dietary-icon veg" title="Vegetarian"><svg width="14" height="14" viewBox="0 0 16 16" fill="none"><rect x="1.5" y="1.5" width="13" height="13" stroke="#10b981" stroke-width="1.5" rx="2"/><circle cx="8" cy="8" r="3.5" fill="#10b981"/></svg></span>`;
    if (itemTags.includes('nonveg')) dietaryHtml += `<span class="dietary-icon non-veg" title="Non-Vegetarian"><svg width="14" height="14" viewBox="0 0 16 16" fill="none"><rect x="1.5" y="1.5" width="13" height="13" stroke="#ef4444" stroke-width="1.5" rx="2"/><circle cx="8" cy="8" r="3.5" fill="#ef4444"/></svg></span>`;
    if (itemTags.includes('healthy')) dietaryHtml += `<span class="dietary-icon healthy" title="Healthy">🥗</span>`;
    if (itemTags.includes('spicy')) dietaryHtml += `<span class="dietary-icon spicy" title="Spicy">🌶️</span>`;
    
    if (item.calories) {
        dietaryHtml += `<span class="calories-badge">🔥 ${item.calories} kcal</span>`;
    }

    let addBtnHtml = '';
    if (!isOOS) {
        const totalQty = (window.AppState.cart || []).filter(c => c.itemId === item.id).reduce((sum, c) => sum + c.quantity, 0);
        if (totalQty > 0) {
            addBtnHtml = `
                <div class="card-qty-control" onclick="event.stopPropagation();">
                    <button class="card-qty-btn" onclick="updateItemQty('${item.id}', -1, event)">
                        <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="5" y1="12" x2="19" y2="12"></line></svg>
                    </button>
                    <span class="card-qty-value">${totalQty}</span>
                    <button class="card-qty-btn" onclick="updateItemQty('${item.id}', 1, event)">
                        <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg>
                    </button>
                </div>
            `;
        } else {
            addBtnHtml = `<div class="card-add-btn" onclick="updateItemQty('${item.id}', 1, event)"><svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg> ${window.t('add')}</div>`;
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
        <div class="menu-item-card${isOOS ? ' oos-card' : ''}" data-id="${item.id}" onclick="openItemModal('${item.id}')">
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
document.getElementById('menu-search').addEventListener('input', (e) => {
    renderMenu(e.target.value.trim());
});

document.querySelectorAll('.tag-btn').forEach(btn => {
    btn.addEventListener('click', (e) => {
        const target = e.currentTarget;
        const tag = target.getAttribute('data-tag');
        if (activeTags.has(tag)) {
            activeTags.delete(tag);
            target.classList.remove('active');
        } else {
            activeTags.add(tag);
            target.classList.add('active');
        }
        renderMenu(document.getElementById('menu-search').value.trim());
    });
});

window.updateItemQty = function(itemId, delta, event) {
    if (event) event.stopPropagation();
    const item = (window.AppState.menu.items || []).find(i => i.id === itemId);
    if (!item) return;

    if (delta > 0) {
        // If the item has addons, open the modal instead of instantly adding without options
        if (item.addons && item.addons.length > 0) {
            openItemModal(itemId);
            return;
        }

        const displayPrice = item.discountedPrice || item.price || item.basePrice || 0;
        
        // Find if this exact item (no addons/notes) is in cart
        const existingIdx = window.AppState.cart.findIndex(c => c.itemId === item.id && (!c.modifiers || c.modifiers.length === 0) && !c.specialInstructions);
        if (existingIdx >= 0) {
            window.AppState.cart[existingIdx].quantity += delta;
        } else {
            window.AppState.cart.push({
                itemId: item.id,
                name: item.name,
                price: displayPrice,
                quantity: delta,
                modifiers: [],
                specialInstructions: '',
            });
        }
    } else {
        // Find the item in cart and decrement (last added)
        const existingIdx = window.AppState.cart.findLastIndex(c => c.itemId === item.id);
        if (existingIdx >= 0) {
            window.AppState.cart[existingIdx].quantity += delta;
            if (window.AppState.cart[existingIdx].quantity <= 0) {
                window.AppState.cart.splice(existingIdx, 1);
            }
        }
    }
    
    // Rerender menu and sync cart
    renderMenu(document.getElementById('menu-search').value);
    if (typeof syncCart === 'function') syncCart();
};

// ─── Item Detail Modal ─────────────────────────────────────────────────────────
function openItemModal(itemId) {
    const item = (window.AppState.menu.items || []).find(i => i.id === itemId);
    if (!item) return;

    // Block out-of-stock items
    if (isCustomerItemUnavailable(item)) {
        showToast(itemUnavailableReason(item), 'warning');
        return;
    }

    currentModalItem = item;
    const currency = (window.AppState.branchInfo || {}).currency || 'QAR';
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
            <span style="color:var(--primary); font-size:20px; font-weight:700;">${currency} ${displayPrice.toFixed(2)}</span>
            <span style="color:var(--text-muted); text-decoration:line-through; font-size:15px; margin-left:8px;">${currency} ${price.toFixed(2)}</span>`;
    } else {
        modalPriceEl.innerHTML = `<span style="color:var(--primary); font-size:20px; font-weight:700;">${currency} ${displayPrice.toFixed(2)}</span>`;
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
    document.getElementById('modal-qty').textContent = '1';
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
                        <div class="modifier-price">+${currency} ${(addon.price || 0).toFixed(2)}</div>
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
    const currency = (window.AppState.branchInfo || {}).currency || 'QAR';
    const basePrice = (currentModalItem.discountedPrice || currentModalItem.price || currentModalItem.basePrice || 0);
    let modPrice = 0;

    document.querySelectorAll('#modal-modifiers input[type="checkbox"]:checked').forEach(cb => {
        const idx = parseInt(cb.value);
        if (currentModalItem.addons && currentModalItem.addons[idx]) {
            modPrice += (currentModalItem.addons[idx].price || 0);
        }
    });

    const qty = parseInt(document.getElementById('modal-qty').textContent) || 1;
    const total = (basePrice + modPrice) * qty;
    document.getElementById('modal-add-btn').textContent = `${window.t('add')} — ${currency} ${total.toFixed(2)}`;
}

// ─── Modal Bindings ────────────────────────────────────────────────────────────
document.getElementById('modal-close').addEventListener('click', closeModal);
document.getElementById('modal-overlay').addEventListener('click', closeModal);
document.addEventListener('keydown', e => { if (e.key === 'Escape') closeModal(); });

document.getElementById('modal-qty-plus').addEventListener('click', () => {
    const el = document.getElementById('modal-qty');
    el.textContent = Math.min(20, parseInt(el.textContent) + 1);
    updateModalPrice();
});
document.getElementById('modal-qty-minus').addEventListener('click', () => {
    const el = document.getElementById('modal-qty');
    el.textContent = Math.max(1, parseInt(el.textContent) - 1);
    updateModalPrice();
});

document.getElementById('modal-modifiers').addEventListener('change', updateModalPrice);

document.getElementById('modal-add-btn').addEventListener('click', () => {
    if (!currentModalItem) return;

    const qty = parseInt(document.getElementById('modal-qty').textContent) || 1;
    const notes = document.getElementById('modal-notes').value.trim();
    const selectedMods = [];

    document.querySelectorAll('#modal-modifiers input[type="checkbox"]:checked').forEach(cb => {
        const idx = parseInt(cb.value);
        if (currentModalItem.addons && currentModalItem.addons[idx]) {
            selectedMods.push({
                name: currentModalItem.addons[idx].name,
                price: currentModalItem.addons[idx].price || 0,
            });
        }
    });

    const displayPrice = currentModalItem.discountedPrice || currentModalItem.price || currentModalItem.basePrice || 0;

    // Check if identical item+mods already in cart — merge quantities
    const existingIdx = window.AppState.cart.findIndex(c =>
        c.itemId === currentModalItem.id &&
        c.specialInstructions === notes &&
        JSON.stringify(c.modifiers) === JSON.stringify(selectedMods)
    );

    if (existingIdx >= 0) {
        window.AppState.cart[existingIdx].quantity = Math.min(
            20, window.AppState.cart[existingIdx].quantity + qty
        );
    } else {
        window.AppState.cart.push({
            itemId: currentModalItem.id,
            name: currentModalItem.name,
            price: displayPrice,
            quantity: qty,
            modifiers: selectedMods,
            specialInstructions: notes,
        });
    }

    closeModal();
    if (typeof syncCart === 'function') syncCart();
    // Also re-render menu so the inline quantity updates!
    renderMenu(document.getElementById('menu-search').value.trim());
    const itemName = window.currentLang === 'ar' && currentModalItem.name_ar ? currentModalItem.name_ar : currentModalItem.name;
    showToast(`${itemName} ${window.t('addedToCart')}`, 'success', 2000);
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
