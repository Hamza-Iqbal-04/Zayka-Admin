// js/menu.js
// Handles menu rendering, category filtering, and item modals

let activeCategory = 'all';
let currentModalItem = null;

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
                <div class="item-bottom-row">
                    <div class="item-price-row">${isOOS ? `<span class="item-oos-text">${window.t('outOfStock')}</span>` : priceHtml}</div>
                    ${!isOOS ? `<div class="card-add-btn"><svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><line x1="12" y1="5" x2="12" y2="19"></line><line x1="5" y1="12" x2="19" y2="12"></line></svg> ${window.t('add')}</div>` : ''}
                </div>
            </div>
            ${imageHtml}
        </div>`;
}

// ─── Search ─────────────────────────────────────────────────────────────────────
document.getElementById('menu-search').addEventListener('input', (e) => {
    renderMenu(e.target.value.trim());
});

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
    syncCart();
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
