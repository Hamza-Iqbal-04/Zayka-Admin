// js/i18n.js — Arabic & English Localization + Shared Safe Helpers

// ─── Safe Storage Wrappers (Safari Private Mode / Quota Safe) ────────────────
function _getStorageObj(kind) {
    try {
        if (kind === 'session') return window.sessionStorage;
        return window.localStorage;
    } catch (_) {
        return null;
    }
}

window.safeGetStorage = function(kind, key) {
    try {
        const s = _getStorageObj(kind);
        return s ? s.getItem(key) : null;
    } catch (_) {
        return null;
    }
};

window.safeSetStorage = function(kind, key, value) {
    try {
        const s = _getStorageObj(kind);
        if (s) s.setItem(key, value);
        return true;
    } catch (_) {
        return false;
    }
};

window.safeRemoveStorage = function(kind, key) {
    try {
        const s = _getStorageObj(kind);
        if (s) s.removeItem(key);
        return true;
    } catch (_) {
        return false;
    }
};

// ─── Safe URL Decoding ───────────────────────────────────────────────────────
window.safeDecode = function(value) {
    if (value === null || value === undefined) return '';
    try {
        return decodeURIComponent(String(value));
    } catch (_) {
        return String(value);
    }
};

// ─── Shared HTML Escaping Helper ─────────────────────────────────────────────
window.escapeHtml = function(str) {
    if (str === null || str === undefined) return '';
    return String(str)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
};

// ─── Shared Image URL Validator ──────────────────────────────────────────────
window.isSafeImageUrl = function(url) {
    if (!url || typeof url !== 'string') return false;
    const trimmed = url.trim();
    if (!trimmed) return false;
    if (trimmed.startsWith('/')) return !trimmed.startsWith('//');
    try {
        const parsed = new URL(trimmed, window.location.origin);
        if (parsed.protocol === 'https:') return true;
        if (parsed.protocol === 'http:' &&
            (parsed.hostname === 'localhost' || parsed.hostname === '127.0.0.1')) {
            return true;
        }
        return false;
    } catch (_) {
        return false;
    }
};

// ─── Shared Effective Item Price Helper ──────────────────────────────────────
// Enforces: discountedPrice > 0 && discountedPrice < price ? discountedPrice : price
window.effectiveItemPrice = function(item) {
    if (!item || typeof item !== 'object') return 0;
    const rawBase = Number(item.price ?? item.basePrice ?? 0);
    const webOverride = Number(item.channelPrices?.web);
    const base = (Number.isFinite(webOverride) && webOverride > 0)
        ? webOverride
        : (Number.isFinite(rawBase) && rawBase >= 0 ? rawBase : 0);
    const disc = Number(item.discountedPrice);
    if (Number.isFinite(disc) && disc > 0 && disc < base) {
        const expRaw = item.discountExpiryDate;
        const expDate = expRaw
            ? (typeof expRaw.toDate === 'function' ? expRaw.toDate() : new Date(expRaw))
            : null;
        if (!expDate || Number.isNaN(expDate.getTime()) || expDate.getTime() >= new Date().setHours(0, 0, 0, 0)) {
            return disc;
        }
    }
    return base;
};

// ─── Canonical Modifier Serialization for Safe Comparisons ───────────────────
window.canonicalizeModifiers = function(mods) {
    if (!Array.isArray(mods) || mods.length === 0) return '';
    return mods
        .map(m => `${String(m?.name || m?.name_ar || '').trim().toLowerCase()}:${Number(m?.price || 0).toFixed(2)}`)
        .sort()
        .join('|');
};

// ─── Optional Tax / Service Charge Breakdown ─────────────────────────────────
function _normalizeRateFraction(rawValue, isExplicitPercent) {
    const n = Number(rawValue);
    if (!Number.isFinite(n) || n <= 0) return 0;
    if (isExplicitPercent) return n / 100;
    return n > 1 ? n / 100 : n;
}

window.calculateTaxAndService = function(subtotal, branchInfo) {
    const safeSubtotal = Number.isFinite(Number(subtotal)) ? Number(subtotal) : 0;
    const info = branchInfo && typeof branchInfo === 'object' ? branchInfo : {};

    let taxRate = 0;
    if (info.taxPercent !== undefined && info.taxPercent !== null) {
        taxRate = _normalizeRateFraction(info.taxPercent, true);
    } else if (info.vatPercent !== undefined && info.vatPercent !== null) {
        taxRate = _normalizeRateFraction(info.vatPercent, true);
    } else if (info.taxRate !== undefined && info.taxRate !== null) {
        taxRate = _normalizeRateFraction(info.taxRate, false);
    } else if (info.vatRate !== undefined && info.vatRate !== null) {
        taxRate = _normalizeRateFraction(info.vatRate, false);
    }

    let serviceRate = 0;
    if (info.serviceChargePercent !== undefined && info.serviceChargePercent !== null) {
        serviceRate = _normalizeRateFraction(info.serviceChargePercent, true);
    } else if (info.serviceChargeRate !== undefined && info.serviceChargeRate !== null) {
        serviceRate = _normalizeRateFraction(info.serviceChargeRate, false);
    } else if (info.serviceCharge !== undefined && info.serviceCharge !== null) {
        serviceRate = _normalizeRateFraction(info.serviceCharge, false);
    }

    const round2 = (v) => Math.round((v + Number.EPSILON) * 100) / 100;
    const serviceAmount = serviceRate > 0 ? round2(safeSubtotal * serviceRate) : 0;
    const taxAmount = taxRate > 0 ? round2(safeSubtotal * taxRate) : 0;
    const grandTotal = round2(safeSubtotal + serviceAmount + taxAmount);

    return {
        subtotal: round2(safeSubtotal),
        taxRate,
        taxAmount,
        serviceRate,
        serviceAmount,
        grandTotal,
    };
};

// ─── Unified Table Name Display Updater ──────────────────────────────────────
window.updateDisplayedTableName = function(fallbackName) {
    const branchInfo = window.AppState?.branchInfo || {};
    const session = window.AppState?.session || {};
    const params = window.AppState?.params || {};

    let rawName = fallbackName || session.tableName || branchInfo.tableName || params.tableId || '';
    if (window.currentLang === 'ar') {
        if (session.tableName_ar) rawName = session.tableName_ar;
        else if (branchInfo.tableName_ar) rawName = branchInfo.tableName_ar;
    }

    const formatted = rawName ? window.formatTableName(rawName) : '';
    ['table-badge', 'menu-table-name', 'checkout-table-name', 'tracker-table-badge'].forEach(id => {
        const el = document.getElementById(id);
        if (el) el.textContent = formatted;
    });
};

// ─── Translation Dictionary ──────────────────────────────────────────────────
window.i18n = {
    en: {
        loadingTitle: "Welcome",
        settingUpTable: "Setting up your table...",
        authenticating: "Authenticating…",
        loadingMenu: "Loading your menu…",
        connectionTakingLong: "Connection is taking too long…",
        tryAgain: "Try Again",
        loadingTimeoutNote: "Taking longer than usual. Check your connection.",
        cannotLoadMenu: "Cannot Load Menu",
        errorDefaultMsg: "This QR code is invalid or has expired. Please ask your server for assistance.",
        accessSuspendedTitle: "Access Suspended",
        accessSuspendedMsg: "This restaurant's ordering system is temporarily unavailable. Please ask your server for assistance.",
        sessionClosedTitle: "Session Closed",
        sessionClosedMsg: "Thank you for dining with us! We hope to see you again soon.",
        branchNotFound: "This restaurant location could not be found. Please ask staff for assistance.",
        paymentReceived: "Payment Received",
        thankYouDining: "Thank you for dining with us.",
        seeYouSoon: "We hope to see you again soon.",
        orderPlaced: "Order Placed!",
        orderUpdatedTitle: "Order Updated!",
        kitchenPreparing: "The kitchen is preparing your food.",
        callWaiterTitle: "Call a Waiter?",
        callWaiterMsg: "A waiter will be notified and will come to your table shortly.",
        cancel: "Cancel",
        confirm: "Confirm",
        pleaseWait: "Please wait",
        connecting: "Connecting to your table...",
        connectingToTable: "Connecting to table…",
        welcomeTo: "Welcome to",
        scanBrowseOrder: "Scan, browse & order directly from your phone.",
        selectGuests: "How many guests?",
        startOrdering: "Start Ordering",
        menu: "Menu",
        browseMenu: "Browse Menu",
        viewCart: "View Cart",
        allCategories: "All",
        tagVeg: "Veg",
        tagNonVeg: "Non-Veg",
        tagHealthy: "Healthy",
        tagSpicy: "Spicy",
        yourCart: "Your Cart",
        subtotal: "Subtotal",
        total: "Total",
        taxLabel: "Tax",
        serviceChargeLabel: "Service Charge",
        checkout: "Checkout",
        continueLabel: "Continue",
        orderLabel: "Order",
        confirmDetails: "Confirm Details",
        checkoutSubtitle: "We only use this to identify your table order.",
        tableLabel: "Table",
        itemsLabel: "Items",
        yourDetails: "Your details",
        detailsRequiredHint: "Required before sending the order to the kitchen.",
        nameLabel: "Name",
        namePlaceholder: "Your name",
        phoneLabel: "Phone number",
        emailLabel: "Email",
        optionalLabel: "optional",
        marketingConsent: "Send me updates and offers",
        orderSummary: "Order summary",
        placeOrder: "Place Order",
        orderNotes: "Order notes",
        orderNotesPlaceholder: "Any special requests for the kitchen…",
        specialInstructions: "Special instructions",
        specialInstructionsHint: "e.g. No onions, extra spicy…",
        submitOrder: "Submit Order",
        yourOrder: "Your Order",
        yourOrders: "Your Orders",
        realtimeUpdates: "Real-time updates from the kitchen",
        statusPlaced: "Order Placed",
        statusPreparing: "Preparing",
        statusReady: "Ready",
        statusServed: "Served",
        billRequested: "Bill has been requested — a waiter will bring it shortly",
        orderMore: "Order More Items",
        callWaiter: "Call Waiter",
        requestBill: "Request Bill",
        callingWaiter: "Calling…",
        requestingBill: "Requesting…",
        paymentPreferenceLabel: "Preferred payment method",
        payCash: "Cash",
        payCard: "Card",
        tableClosed: "Table Closed",
        emptyCartTitle: "Empty Cart",
        emptyCartMsg: "Add some items from the menu to get started",
        add: "Add",
        addExtras: "Add Extras",
        popularBadge: "⭐ Popular",
        remove: "Remove",
        update: "Update",
        outOfStock: "Out of Stock",
        invalidQr: "Invalid QR Code. Please scan the code on your table again.",
        expiredQr: "This QR code has expired or been revoked. Please ask your server for a new one.",
        deactivatedQr: "This QR code is no longer active. Please ask your server for assistance.",
        restaurantClosed: "The restaurant is currently closed.",
        couldNotConnect: "Could not connect to the restaurant. Please check your connection and try again.",
        connectionTimedOut: "Connection timed out. Please check your network and tap Try Again.",
        connectionIssuePullRetry: "⚠️ Connection issue. Pull down to retry.",
        couldNotStartSession: "Could not start this QR session. Please ask staff for help.",
        addedToCart: "Added to cart",
        removedFromCart: "Removed from cart",
        waiterCalled: "Waiter has been called to table",
        billRequestedToast: "Bill requested for table",
        emptyCartWarning: "Your cart is empty.",
        noItemsInOrder: "No items in your order.",
        noItemsMatchSearch: "No items match your search",
        noItemsInCategory: "No items in this category",
        orderError: "Could not submit order. Please try again.",
        couldNotConnectTable: "Could not connect to table. Please try again.",
        connectionLostOrder: "Connection lost. Your order was not placed. Please try again.",
        cartFullLimit: "Cart cannot exceed 50 items.",
        maxQtyReached: "Maximum 20 per item.",
        someItemsOutOfStock: "Some items in your cart are no longer available. Please review.",
        cancelled: "Cancelled",
        statusConfirmed: "Confirmed",
        statusCancelled: "Cancelled",
        QAR: "QAR",
        AED: "AED",
        SAR: "SAR",
        OMR: "OMR",
        BHD: "BHD",
        KWD: "KWD",
        USD: "USD",
        searchDishes: "Search dishes…",
        item: "item",
        items: "items",
        orderNumPrefix: "Order #",
        kcal: "kcal",
        additionalItems: "➕ Additional items",
        cartUpdatedTitle: "Cart Updated",
        cartUpdatedText: "Another guest updated the table cart.",
        mergeRefresh: "Merge & Refresh",
        keepMine: "Keep Mine",
        cartSyncedGuests: "🛒 Cart merged with other table guests.",
        cartKeptChanges: "🛒 Kept your cart changes.",
        cartAutoMerged: "🛒 Cart automatically merged with other table guests.",
        cartUpdatedOtherGuest: "🛒 Table cart updated by another guest.",
        cartNotSavedWarning: "⚠️ Cart not saved yet — please stay connected.",
        offlineReconnecting: "Reconnecting to kitchen...",
        offlineSyncWarning: "⚠️ You are offline — changes sync when reconnected",
        connectionRestored: "✅ Connection restored",
        reorderPrevious: "Reorder Cancelled Items",
        enterNameWarning: "Please enter your name before placing the order.",
        enterPhoneWarning: "Please enter a valid phone number.",
        enterEmailWarning: "Please enter a valid email address or leave it blank.",
        oosItemWarning: "Some items in your cart are currently out of stock:",
        orderSubmitting: "Order is already being submitted...",
        offlineError: "You are offline. Please check your connection and try again.",
        sessionClosed: "This session has been closed. Please scan the QR code again.",
        sessionClosedRescan: "Session closed. Please scan QR again.",
        billRequestCancelled: "📋 Bill request cancelled — new items added to your order.",
        billRequestCancelledMoreItems: "📋 Bill request cancelled. You can now add more items.",
        updatingOrder: "⏳ Updating order...",
        placingOrder: "⏳ Placing order...",
        itemsAddedToast: "🎉 Items added to your order!",
        itemsAddedOrderNum: "✅ {count} {label} added to Order #{orderNum}",
        orderPlacedToast: "🎉 Order placed! The kitchen is on it.",
        requestBillTitle: "Request Bill?",
        requestBillMsg: "Your bill will be prepared and a waiter will bring it to your table.",
        waiterCooldownWarning: "Please wait {secs}s before sending another request.",
        noOrdersWarning: "You haven't placed any orders yet.",
        noPayableOrdersWarning: "There are no unpaid orders to request a bill for.",
        cartItemsWarning: "Please place or remove the items in your cart before requesting the bill.",
        sessionNotFound: "Session not found. Please refresh the page.",
        tooManyRequests: "Too many requests. Please wait a moment.",
        requestNotReady: "This request cannot be sent yet.",
        requestSendFailed: "Could not send the request right now. Please try again.",
        authErrorRefresh: "Authentication error. Please refresh the page.",
        requestFailedRetry: "Request failed. Please try again.",
        actionRetryToast: "Something went wrong. Please try again.",
        pullToRefresh: "Pull down to refresh",
        releaseToRefresh: "Release to refresh",
        refreshing: "Refreshing...",
        orderStatusUpdated: "🔄 Order status updated",
        loadingLabel: "Loading…",
        reasonLabel: "Reason:",
        paidBadge: "PAID ✓",
        noOrdersYetTracker: "Your orders will appear here once placed.",
        allOrdersCancelled: "All current orders were cancelled.",
        adjustCartNewOrder: "You can adjust your cart and place a new order.",
        askStaffHelp: "Please ask staff if you need help.",
        backToMenu: "Back to menu",
        orderCancelledToast: "❌ Your order has been cancelled.",
        orderCancelledReasonToast: "❌ Order cancelled: {reason}",
        orderConfirmedKitchen: "✅ Order confirmed by the kitchen!",
        foodPreparing: "👨‍🍳 Your food is being prepared!",
        foodReady: "🔔 Your food is ready!",
        foodServed: "🍽️ Your food has been served! Enjoy!",
        paymentReceivedTracking: "✅ Payment received. We will keep tracking your order until it is served.",
        tableTransferredToast: "ℹ️ Your table has been updated to {table}.",
        itemsAddedBack: "🛒 Items added back to your cart!",
        noItemsToReorder: "No items to reorder.",
        skippedOosItems: "Some unavailable items could not be reordered.",
        loadingShort: "Loading…"
    },
    ar: {
        loadingTitle: "مرحباً",
        settingUpTable: "جاري تجهيز طاولتك...",
        authenticating: "جاري التحقق…",
        loadingMenu: "جاري تحميل القائمة…",
        connectionTakingLong: "الاتصال يستغرق وقتاً أطول…",
        tryAgain: "حاول مرة أخرى",
        loadingTimeoutNote: "يستغرق وقتاً أطول من المعتاد. تحقق من اتصالك.",
        cannotLoadMenu: "تعذر تحميل القائمة",
        errorDefaultMsg: "رمز QR غير صالح أو منتهي الصلاحية. يرجى طلب المساعدة من النادل.",
        accessSuspendedTitle: "الوصول معلق",
        accessSuspendedMsg: "نظام الطلبات لهذا المطعم غير متاح مؤقتاً. يرجى طلب المساعدة من النادل.",
        sessionClosedTitle: "انتهت الجلسة",
        sessionClosedMsg: "شكراً لزيارتكم! نأمل رؤيتكم قريباً.",
        branchNotFound: "تعذر العثور على فرع المطعم هذا. يرجى طلب المساعدة من الموظفين.",
        paymentReceived: "تم استلام الدفع",
        thankYouDining: "شكراً لزيارتكم",
        seeYouSoon: "نأمل رؤيتكم قريباً",
        orderPlaced: "تم تأكيد الطلب!",
        orderUpdatedTitle: "تم تحديث الطلب!",
        kitchenPreparing: "المطبخ يقوم بتحضير طلبك",
        callWaiterTitle: "طلب النادل؟",
        callWaiterMsg: "سيتم إبلاغ النادل وسيأتي إلى طاولتك قريباً.",
        cancel: "إلغاء",
        confirm: "تأكيد",
        pleaseWait: "يرجى الانتظار",
        connecting: "جاري الاتصال بالطاولة...",
        connectingToTable: "جاري الاتصال بالطاولة…",
        welcomeTo: "مرحباً بكم في",
        scanBrowseOrder: "امسح الرمز وتصفح القائمة واطلب مباشرة من هاتفك.",
        selectGuests: "كم عدد الضيوف؟",
        startOrdering: "ابدأ الطلب",
        menu: "القائمة",
        browseMenu: "تصفح القائمة",
        viewCart: "عرض السلة",
        allCategories: "الكل",
        tagVeg: "نباتي",
        tagNonVeg: "غير نباتي",
        tagHealthy: "صحي",
        tagSpicy: "حار",
        yourCart: "عربة التسوق",
        subtotal: "المجموع الفرعي",
        total: "الإجمالي",
        taxLabel: "الضريبة",
        serviceChargeLabel: "رسوم الخدمة",
        checkout: "الدفع",
        continueLabel: "متابعة",
        orderLabel: "الطلب",
        confirmDetails: "تأكيد البيانات",
        checkoutSubtitle: "نستخدم هذه البيانات فقط لتحديد طلب طاولتك.",
        tableLabel: "الطاولة",
        itemsLabel: "العناصر",
        yourDetails: "بياناتك",
        detailsRequiredHint: "مطلوب قبل إرسال الطلب إلى المطبخ.",
        nameLabel: "الاسم",
        namePlaceholder: "اسمك",
        phoneLabel: "رقم الهاتف",
        emailLabel: "البريد الإلكتروني",
        optionalLabel: "اختياري",
        marketingConsent: "أرسل لي التحديثات والعروض",
        orderSummary: "ملخص الطلب",
        placeOrder: "تأكيد الطلب",
        orderNotes: "ملاحظات الطلب (اختياري)",
        orderNotesPlaceholder: "أي طلبات خاصة للمطبخ…",
        specialInstructions: "تعليمات خاصة",
        specialInstructionsHint: "مثال: بدون بصل، حار جداً...",
        submitOrder: "إرسال الطلب",
        yourOrder: "طلبك",
        yourOrders: "طلباتك",
        realtimeUpdates: "تحديثات مباشرة من المطبخ",
        statusPlaced: "تم الطلب",
        statusPreparing: "قيد التحضير",
        statusReady: "جاهز",
        statusServed: "تم التقديم",
        billRequested: "تم طلب الفاتورة - سيحضرها النادل قريباً",
        orderMore: "طلب المزيد من العناصر",
        callWaiter: "طلب النادل",
        requestBill: "طلب الفاتورة",
        callingWaiter: "جاري الطلب…",
        requestingBill: "جاري الطلب…",
        paymentPreferenceLabel: "طريقة الدفع المفضلة",
        payCash: "نقداً",
        payCard: "بطاقة",
        tableClosed: "الطاولة مغلقة",
        emptyCartTitle: "عربة التسوق فارغة",
        emptyCartMsg: "أضف بعض العناصر من القائمة للبدء",
        add: "إضافة",
        addExtras: "إضافات",
        popularBadge: "⭐ الأكثر طلباً",
        remove: "إزالة",
        update: "تحديث",
        outOfStock: "غير متوفر",
        invalidQr: "رمز QR غير صالح. يرجى مسح الرمز الموجود على طاولتك مرة أخرى.",
        expiredQr: "انتهت صلاحية رمز QR هذا. يرجى طلب رمز جديد من النادل.",
        deactivatedQr: "رمز QR هذا لم يعد نشطاً. يرجى طلب المساعدة من النادل.",
        restaurantClosed: "المطعم مغلق حالياً.",
        couldNotConnect: "تعذر الاتصال بالمطعم. يرجى التحقق من اتصالك بالإنترنت والمحاولة مرة أخرى.",
        connectionTimedOut: "انتهت مهلة الاتصال. يرجى التحقق من الشبكة والمحاولة مرة أخرى.",
        connectionIssuePullRetry: "⚠️ مشكلة في الاتصال. اسحب للأسفل للمحاولة.",
        couldNotStartSession: "تعذر بدء جلسة QR. يرجى طلب المساعدة من الموظفين.",
        addedToCart: "تمت الإضافة لعربة التسوق",
        removedFromCart: "تمت الإزالة من عربة التسوق",
        waiterCalled: "تم استدعاء النادل إلى الطاولة",
        billRequestedToast: "تم طلب الفاتورة للطاولة",
        emptyCartWarning: "عربة التسوق فارغة.",
        noItemsInOrder: "لا توجد عناصر في طلبك.",
        noItemsMatchSearch: "لا توجد عناصر تطابق بحثك",
        noItemsInCategory: "لا توجد عناصر في هذا القسم",
        orderError: "تعذر إرسال الطلب. يرجى المحاولة مرة أخرى.",
        couldNotConnectTable: "تعذر الاتصال بالطاولة. يرجى المحاولة مرة أخرى.",
        connectionLostOrder: "انقطع الاتصال. لم يتم إرسال طلبك. يرجى المحاولة مرة أخرى.",
        cartFullLimit: "لا يمكن أن تتجاوز السلة 50 عنصراً.",
        maxQtyReached: "الحد الأقصى 20 لكل عنصر.",
        someItemsOutOfStock: "بعض العناصر في سلتك لم تعد متوفرة. يرجى المراجعة.",
        cancelled: "ملغي",
        statusConfirmed: "تم التأكيد",
        statusCancelled: "ملغي",
        QAR: "ر.ق",
        AED: "د.إ",
        SAR: "ر.س",
        OMR: "ر.ع.",
        BHD: "د.ب",
        KWD: "د.ك",
        USD: "دولار",
        searchDishes: "البحث عن أطباق...",
        item: "عنصر",
        items: "عناصر",
        orderNumPrefix: "طلب #",
        kcal: "سعرة حرارية",
        additionalItems: "➕ عناصر إضافية",
        cartUpdatedTitle: "تم تحديث السلة",
        cartUpdatedText: "قام ضيف آخر بتحديث سلة الطاولة.",
        mergeRefresh: "دمج وتحديث",
        keepMine: "الاحتفاظ بطلبي",
        cartSyncedGuests: "🛒 تم دمج السلة مع ضيوف الطاولة الآخرين.",
        cartKeptChanges: "🛒 تم الاحتفاظ بتعديلاتك على السلة.",
        cartAutoMerged: "🛒 تم دمج السلة تلقائياً مع ضيوف الطاولة الآخرين.",
        cartUpdatedOtherGuest: "🛒 تم تحديث سلة الطاولة بواسطة ضيف آخر.",
        cartNotSavedWarning: "⚠️ لم يتم حفظ السلة بعد — يرجى البقاء متصلاً.",
        offlineReconnecting: "إعادة الاتصال بالمطبخ...",
        offlineSyncWarning: "⚠️ أنت غير متصل بالإنترنت — ستتم المزامنة عند عودة الاتصال",
        connectionRestored: "✅ تمت استعادة الاتصال",
        reorderPrevious: "إعادة طلب العناصر الملغاة",
        enterNameWarning: "يرجى إدخال اسمك قبل تقديم الطلب.",
        enterPhoneWarning: "يرجى إدخال رقم هاتف صالح.",
        enterEmailWarning: "يرجى إدخال عنوان بريد إلكتروني صالح أو تركه فارغاً.",
        oosItemWarning: "بعض العناصر في عربة التسوق الخاصة بك غير متوفرة حالياً:",
        orderSubmitting: "جاري تقديم الطلب بالفعل...",
        offlineError: "أنت غير متصل بالإنترنت. يرجى التحقق من اتصالك والمحاولة مرة أخرى.",
        sessionClosed: "تم إغلاق هذه الجلسة. يرجى مسح رمز QR مرة أخرى.",
        sessionClosedRescan: "انتهت الجلسة. يرجى مسح رمز QR مرة أخرى.",
        billRequestCancelled: "📋 تم إلغاء طلب الفاتورة - تمت إضافة عناصر جديدة إلى طلبك.",
        billRequestCancelledMoreItems: "📋 تم إلغاء طلب الفاتورة. يمكنك الآن إضافة المزيد من العناصر.",
        updatingOrder: "⏳ جاري تحديث الطلب...",
        placingOrder: "⏳ جاري تقديم الطلب...",
        itemsAddedToast: "🎉 تمت إضافة العناصر إلى طلبك!",
        itemsAddedOrderNum: "✅ تمت إضافة {count} {label} إلى الطلب #{orderNum}",
        orderPlacedToast: "🎉 تم تقديم الطلب! المطبخ يعمل عليه.",
        requestBillTitle: "طلب الفاتورة؟",
        requestBillMsg: "سيتم تحضير فاتورتك وسيحضرها النادل إلى طاولتك.",
        waiterCooldownWarning: "يرجى الانتظار {secs} ثانية قبل إرسال طلب آخر.",
        noOrdersWarning: "لم تقم بتقديم أي طلبات بعد.",
        noPayableOrdersWarning: "لا توجد طلبات غير مدفوعة لطلب فاتورة لها.",
        cartItemsWarning: "يرجى تقديم أو إزالة العناصر الموجودة في عربة التسوق الخاصة بك قبل طلب الفاتورة.",
        sessionNotFound: "الجلسة غير موجودة. يرجى تحديث الصفحة.",
        tooManyRequests: "طلبات كثيرة جداً. يرجى الانتظار لحظة.",
        requestNotReady: "لا يمكن إرسال هذا الطلب حالياً.",
        requestSendFailed: "تعذر إرسال الطلب الآن. يرجى المحاولة مرة أخرى.",
        authErrorRefresh: "خطأ في المصادقة. يرجى تحديث الصفحة.",
        requestFailedRetry: "فشل الطلب. يرجى المحاولة مرة أخرى.",
        actionRetryToast: "حدث خطأ ما. يرجى المحاولة مرة أخرى.",
        pullToRefresh: "اسحب للأسفل للتحديث",
        releaseToRefresh: "أفلت للتحديث",
        refreshing: "جاري التحديث...",
        orderStatusUpdated: "🔄 تم تحديث حالة الطلب",
        loadingLabel: "جاري التحميل…",
        reasonLabel: "السبب:",
        paidBadge: "مدفوع ✓",
        noOrdersYetTracker: "ستظهر طلباتك هنا بمجرد إرسالها.",
        allOrdersCancelled: "تم إلغاء جميع الطلبات الحالية.",
        adjustCartNewOrder: "يمكنك تعديل سلتك وتقديم طلب جديد.",
        askStaffHelp: "يرجى طلب المساعدة من الموظفين.",
        backToMenu: "العودة إلى القائمة",
        orderCancelledToast: "❌ تم إلغاء طلبك.",
        orderCancelledReasonToast: "❌ تم إلغاء الطلب: {reason}",
        orderConfirmedKitchen: "✅ تم تأكيد الطلب من المطبخ!",
        foodPreparing: "👨‍🍳 يتم تحضير طعامك الآن!",
        foodReady: "🔔 طعامك جاهز!",
        foodServed: "🍽️ تم تقديم طعامك! بالعافية!",
        paymentReceivedTracking: "✅ تم استلام الدفع. سنستمر في متابعة طلبك حتى تقديمه.",
        tableTransferredToast: "ℹ️ تم تحديث طاولتك إلى {table}.",
        itemsAddedBack: "🛒 تمت إعادة العناصر إلى سلتك!",
        noItemsToReorder: "لا توجد عناصر لإعادة طلبها.",
        skippedOosItems: "تعذر إعادة طلب بعض العناصر غير المتوفرة.",
        loadingShort: "جاري التحميل…"
    }
};

window.currentLang = window.safeGetStorage('local', 'qr_lang') || 'en';

window.setLanguage = function(lang) {
    window.currentLang = lang === 'ar' ? 'ar' : 'en';
    window.safeSetStorage('local', 'qr_lang', window.currentLang);

    // Apply RTL/LTR styles to HTML root
    const root = document.documentElement;
    root.setAttribute('dir', window.currentLang === 'ar' ? 'rtl' : 'ltr');
    root.setAttribute('lang', window.currentLang);

    // Auto-update all tags with data-i18n
    window.updateUIStrings();

    // Update active state of all language toggle buttons
    const toggleButtons = document.querySelectorAll('[id^="lang-toggle-btn"]');
    toggleButtons.forEach(btn => {
        const span = btn.querySelector('span');
        const label = window.currentLang === 'en' ? 'عربي' : 'English';
        if (span) span.textContent = label;
        else btn.textContent = label;
    });

    // Update displayed table names with localized wording/digits
    if (typeof window.updateDisplayedTableName === 'function') {
        window.updateDisplayedTableName();
    }

    // Patch menu text in-place (NO DOM wipe → NO image flashing)
    if (typeof window.patchMenuLanguage === 'function') {
        window.patchMenuLanguage();
    }

    // Re-render dynamic components if they exist
    if (typeof renderCategories === 'function') renderCategories();
    if (typeof updateCartUI === 'function') updateCartUI();
    if (typeof renderTrackerOrders === 'function') renderTrackerOrders();
};

window.updateUIStrings = function() {
    document.querySelectorAll('[data-i18n]').forEach(el => {
        const key = el.getAttribute('data-i18n');
        if (!window.i18n[window.currentLang] || !window.i18n[window.currentLang][key]) return;

        // If the element contains an SVG or child element tags (not just text),
        // only update the first non-empty text node so icons/children are preserved.
        if (el.children.length > 0) {
            for (const node of el.childNodes) {
                if (node.nodeType === Node.TEXT_NODE && node.nodeValue.trim() !== '') {
                    node.nodeValue = window.t(key);
                    break;
                }
            }
        } else {
            el.textContent = window.t(key);
        }
    });

    // Placeholders
    const searchInput = document.getElementById('menu-search');
    if (searchInput) searchInput.placeholder = window.t('searchDishes');

    const notesInput = document.getElementById('order-notes');
    if (notesInput) notesInput.placeholder = window.t('orderNotesPlaceholder');

    const modalNotesInput = document.getElementById('modal-notes');
    if (modalNotesInput) modalNotesInput.placeholder = window.t('specialInstructionsHint');

    const nameInput = document.getElementById('customer-name');
    if (nameInput) nameInput.placeholder = window.t('namePlaceholder');
};

window.t = function(key) {
    const lang = window.currentLang || 'en';
    return (window.i18n[lang] && window.i18n[lang][key]) || (window.i18n.en && window.i18n.en[key]) || key;
};

// Translates English digits (0-9) to Arabic digits (٠-٩) if lang === 'ar'
window.tNum = function(num) {
    if (num === null || num === undefined) return '';
    const str = String(num);
    if (window.currentLang !== 'ar') return str;
    const arabicDigits = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];
    return str.replace(/[0-9]/g, w => arabicDigits[+w]);
};

window.formatTableName = function(name) {
    if (!name) return '';
    const nameStr = String(name).trim();
    if (window.currentLang === 'ar') {
        const arabicDigits = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];
        let formatted = nameStr.replace(/[0-9]/g, w => arabicDigits[+w]);
        if (formatted.toLowerCase().startsWith('table')) {
            formatted = formatted.replace(/table/i, 'طاولة');
        }
        return formatted;
    }
    return nameStr;
};
