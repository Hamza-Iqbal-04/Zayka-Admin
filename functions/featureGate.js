const SERVER_FEATURE_MODULES = Object.freeze({
    pos: ['qr_ordering', 'floor_management', 'table_reservations', 'kitchen_display', 'bulk_orders', 'delivery_orders', 'split_billing', 'cash_register'],
    orders: ['order_history', 'manual_assignment'],
    delivery: ['riders', 'manual_assignment'],
    inventory: ['stock_management', 'waste_tracking', 'stocktake', 'central_kitchen', 'actual_vs_theoretical', 'global_stock_visibility'],
    supply_chain: ['purchase_orders', 'suppliers', 'ingredients', 'recipes'],
    finance: ['expenses', 'payroll', 'wallet'],
    promotions: ['coupons', 'combo_meals', 'promo_sales', 'customer_outreach'],
    reports: ['sales_report', 'finance_report', 'operations_report'],
    human_resources: ['staff_management', 'attendance', 'leave_management'],
    settings: ['aggregator_settings', 'theme_settings', 'timing_management', 'branch_management', 'menu_management', 'table_management', 'ingredients_recipes'],
    ai: ['ask_qore', 'ai_insights', 'ai_reorder', 'ai_trending'],
});

const SERVER_FEATURE_GATES = Object.freeze({
    pos: [{ module: 'pos' }],
    posCashRegister: [{ module: 'pos', subFeature: 'cash_register' }],
    posKitchenDisplay: [{ module: 'pos', subFeature: 'kitchen_display' }],
    posBulkOrders: [{ module: 'pos', subFeature: 'bulk_orders' }],
    posDeliveryOrders: [{ module: 'pos', subFeature: 'delivery_orders' }],
    posQrOrdering: [{ module: 'pos', subFeature: 'qr_ordering' }],
    posSplitBilling: [{ module: 'pos', subFeature: 'split_billing' }],
    deliveryRiders: [{ module: 'delivery', subFeature: 'riders' }],
    deliveryOps: [{ module: 'pos', subFeature: 'delivery_orders' }, { module: 'delivery', subFeature: 'riders' }],
    orders: [{ module: 'orders', subFeature: 'order_history' }],
    orderNotifications: [{ module: 'pos' }, { module: 'orders', subFeature: 'order_history' }],
    manualAssignment: [{ module: 'orders', subFeature: 'manual_assignment' }, { module: 'delivery', subFeature: 'manual_assignment' }],
    stockManagement: [{ module: 'inventory', subFeature: 'stock_management' }],
    ingredientStockTrackingAll: [
        { module: 'inventory', subFeature: 'stock_management' },
        { module: 'supply_chain', subFeature: 'ingredients' },
    ],
    expiredStockWriteOff: [{ module: 'inventory', subFeature: 'stock_management' }, { module: 'inventory', subFeature: 'waste_tracking' }],
    centralKitchen: [{ module: 'inventory', subFeature: 'central_kitchen' }],
    suppliers: [{ module: 'supply_chain', subFeature: 'suppliers' }],
    purchaseOrders: [{ module: 'supply_chain', subFeature: 'purchase_orders' }],
    attendance: [{ module: 'human_resources', subFeature: 'attendance' }],
    timingManagement: [{ module: 'settings', subFeature: 'timing_management' }],
    reportExport: [
        { module: 'reports', subFeature: 'sales_report' },
        { module: 'reports', subFeature: 'finance_report' },
        { module: 'reports', subFeature: 'operations_report' },
    ],
    payrollOperationalAll: [{ module: 'finance', subFeature: 'payroll' }, { module: 'human_resources', subFeature: 'attendance' }],
    wallet: [{ module: 'finance', subFeature: 'wallet' }],
    promotionsCoupons: [{ module: 'promotions', subFeature: 'coupons' }],
    marketingCampaigns: [{ module: 'promotions', subFeature: 'customer_outreach' }],
    recipeStockControlAll: [
        { module: 'settings', subFeature: 'menu_management' },
        { module: 'inventory', subFeature: 'stock_management' },
        { module: 'supply_chain', subFeature: 'ingredients' },
        { module: 'supply_chain', subFeature: 'recipes' },
    ],
});

const SERVER_FUNCTION_FEATURE_REQUIREMENTS = Object.freeze({
    syncMenuItemComputedAvailability: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    syncRecipeComputedAvailability: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    syncIngredientComputedAvailability: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    syncBranchReservationMenuAvailability: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    rebuildMenuAvailability: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    refreshMenuAvailabilityMaterializedView: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    posSubmitOrder: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS', reason: 'pos_disabled' },
    posFinalizePayment: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS payment', reason: 'pos_disabled' },
    myFatoorahInitiatePayment: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS payment', reason: 'pos_disabled' },
    myFatoorahExecutePayment: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS payment', reason: 'pos_disabled' },
    myFatoorahGetPaymentStatus: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS payment', reason: 'pos_disabled' },
    posKdsTransitionOrder: { mode: 'any', keys: SERVER_FEATURE_GATES.posKitchenDisplay, label: 'Kitchen Display System', reason: 'kds_disabled' },
    posUpdateKdsItemStatus: { mode: 'any', keys: SERVER_FEATURE_GATES.posKitchenDisplay, label: 'Kitchen Display System', reason: 'kds_disabled' },
    scheduleKitchenResponseTimeout: { mode: 'any', keys: SERVER_FEATURE_GATES.posKitchenDisplay, label: 'Kitchen response timeout', reason: 'kds_disabled' },
    rescheduleKitchenResponseTimeout: { mode: 'any', keys: SERVER_FEATURE_GATES.posKitchenDisplay, label: 'Kitchen response timeout', reason: 'kds_disabled' },
    posRemoveOrderItem: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS order editing', reason: 'pos_disabled' },
    posReconcileOrderInventory: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    posInventoryDiagnostics: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS inventory diagnostics', reason: 'pos_disabled' },
    posReconcileTableState: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS table cleanup', reason: 'pos_disabled' },
    posMarkTableClean: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS table cleanup', reason: 'pos_disabled' },
    posSeatTable: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS table seating', reason: 'pos_disabled' },
    posTransferTable: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS table transfer', reason: 'pos_disabled' },
    posForceClearTable: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS table actions', reason: 'pos_disabled' },
    posSetForceClearPin: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS table actions', reason: 'pos_disabled' },
    posOpenRegisterSession: { mode: 'any', keys: SERVER_FEATURE_GATES.posCashRegister, label: 'POS cash register', reason: 'cash_register_disabled' },
    posCloseRegisterSession: { mode: 'any', keys: SERVER_FEATURE_GATES.posCashRegister, label: 'POS cash register', reason: 'cash_register_disabled' },
    posRepairRegisterSession: { mode: 'any', keys: SERVER_FEATURE_GATES.posCashRegister, label: 'POS cash register', reason: 'cash_register_disabled' },
    posOperationalDiagnostics: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS operational diagnostics', reason: 'pos_disabled' },
    posRepairOperationalState: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS operational repair', reason: 'pos_disabled' },
    orderLifecycleAction: { mode: 'any', keys: SERVER_FEATURE_GATES.orderNotifications, label: 'Order management', reason: 'orders_disabled' },
    riderAssignmentAction: { mode: 'any', keys: SERVER_FEATURE_GATES.manualAssignment, label: 'Manual Assignment', reason: 'manual_assignment_disabled' },
    posFulfillBulkOrder: { mode: 'any', keys: SERVER_FEATURE_GATES.posBulkOrders, label: 'Bulk Orders', reason: 'bulk_orders_disabled' },
    inventoryWriteOffExpiredBatch: { mode: 'any', keys: SERVER_FEATURE_GATES.expiredStockWriteOff, label: 'Stock write-off', reason: 'stock_writeoff_disabled' },
    inventoryResolveExpiryReviewStock: { mode: 'any', keys: SERVER_FEATURE_GATES.expiredStockWriteOff, label: 'Stock review', reason: 'stock_writeoff_disabled' },
    ckCreateTransfer: { mode: 'any', keys: SERVER_FEATURE_GATES.centralKitchen, label: 'Central Kitchen', reason: 'central_kitchen_disabled' },
    ckApproveDispatchTransfer: { mode: 'any', keys: SERVER_FEATURE_GATES.centralKitchen, label: 'Central Kitchen', reason: 'central_kitchen_disabled' },
    ckReceiveTransfer: { mode: 'any', keys: SERVER_FEATURE_GATES.centralKitchen, label: 'Central Kitchen', reason: 'central_kitchen_disabled' },
    ckCancelTransfer: { mode: 'any', keys: SERVER_FEATURE_GATES.centralKitchen, label: 'Central Kitchen', reason: 'central_kitchen_disabled' },
    bulkSearchFulfillmentTargets: { mode: 'any', keys: SERVER_FEATURE_GATES.centralKitchen, label: 'Central Kitchen', reason: 'central_kitchen_disabled' },
    ckCreateTransferV2: { mode: 'any', keys: SERVER_FEATURE_GATES.centralKitchen, label: 'Central Kitchen', reason: 'central_kitchen_disabled' },
    ckDispatchTransferV2: { mode: 'any', keys: SERVER_FEATURE_GATES.centralKitchen, label: 'Central Kitchen', reason: 'central_kitchen_disabled' },
    ckReceiveTransferV2: { mode: 'any', keys: SERVER_FEATURE_GATES.centralKitchen, label: 'Central Kitchen', reason: 'central_kitchen_disabled' },
    ckCancelTransferV2: { mode: 'any', keys: SERVER_FEATURE_GATES.centralKitchen, label: 'Central Kitchen', reason: 'central_kitchen_disabled' },
    bulkFulfillOrderV2: { mode: 'any', keys: [...SERVER_FEATURE_GATES.posBulkOrders, ...SERVER_FEATURE_GATES.centralKitchen], label: 'Bulk Order Fulfillment', reason: 'bulk_orders_disabled' },
    bulkCancelOrderV2: { mode: 'any', keys: [...SERVER_FEATURE_GATES.posBulkOrders, ...SERVER_FEATURE_GATES.centralKitchen], label: 'Bulk Orders', reason: 'bulk_orders_disabled' },
    resolveBulkCancellationV2: { mode: 'any', keys: [...SERVER_FEATURE_GATES.posBulkOrders, ...SERVER_FEATURE_GATES.centralKitchen], label: 'Central Kitchen', reason: 'central_kitchen_disabled' },
    bulkAmendOrderV2: { mode: 'any', keys: SERVER_FEATURE_GATES.posBulkOrders, label: 'Bulk Orders', reason: 'bulk_orders_disabled' },
    supplierSendOrRequestEmail: { mode: 'any', keys: SERVER_FEATURE_GATES.suppliers, label: 'Supplier email', reason: 'suppliers_disabled' },
    supplierApproveEmailRequest: { mode: 'any', keys: SERVER_FEATURE_GATES.suppliers, label: 'Supplier email', reason: 'suppliers_disabled' },
    supplierRejectEmailRequest: { mode: 'any', keys: SERVER_FEATURE_GATES.suppliers, label: 'Supplier email', reason: 'suppliers_disabled' },
    poSendOrRequestEmail: { mode: 'any', keys: SERVER_FEATURE_GATES.purchaseOrders, label: 'Purchase Order email', reason: 'purchase_orders_disabled' },
    poApproveEmailRequest: { mode: 'any', keys: SERVER_FEATURE_GATES.purchaseOrders, label: 'Purchase Order email', reason: 'purchase_orders_disabled' },
    poRejectEmailRequest: { mode: 'any', keys: SERVER_FEATURE_GATES.purchaseOrders, label: 'Purchase Order email', reason: 'purchase_orders_disabled' },
    branchUpdateTimingConfig: { mode: 'any', keys: SERVER_FEATURE_GATES.timingManagement, label: 'Timing Management', reason: 'timing_management_disabled' },
    branchSetOpenStatus: { mode: 'any', keys: SERVER_FEATURE_GATES.timingManagement, label: 'Timing Management', reason: 'timing_management_disabled' },
    autoManageRestaurantStatus: { mode: 'any', keys: SERVER_FEATURE_GATES.timingManagement, label: 'Timing Management', reason: 'timing_management_disabled' },
    onBranchScheduleUpdate: { mode: 'any', keys: SERVER_FEATURE_GATES.timingManagement, label: 'Timing Management', reason: 'timing_management_disabled' },
    processBranchStatusTransitionTask: { mode: 'any', keys: SERVER_FEATURE_GATES.timingManagement, label: 'Timing Management', reason: 'timing_management_disabled' },
    reportStartExportJob: { mode: 'any', keys: SERVER_FEATURE_GATES.reportExport, label: 'Report Export', reason: 'reports_disabled' },
    processReportExportJob: { mode: 'any', keys: SERVER_FEATURE_GATES.reportExport, label: 'Report Export', reason: 'reports_disabled' },
    onOrderInventoryOperationQueued: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    onOrderInventoryReadyForProcessing: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    processOrderInventoryDeductionTask: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    orderInventoryDeductionRepairSweep: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    orderInventoryReservationCleanupSweep: { mode: 'all', keys: SERVER_FEATURE_GATES.recipeStockControlAll, label: 'Recipe-Based Stock Control', reason: 'recipe_stock_control_disabled' },
    processTableCleanSecondaryCleanupTask: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS table cleanup', reason: 'pos_disabled' },
    handleStalePosOrderResolution: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS stale order reminders', reason: 'pos_disabled' },
    stalePosOrderReminderSweep: { mode: 'any', keys: SERVER_FEATURE_GATES.pos, label: 'POS stale order reminders', reason: 'pos_disabled' },
    manualAssignmentReminderSweep: { mode: 'any', keys: SERVER_FEATURE_GATES.manualAssignment, label: 'Manual Assignment', reason: 'manual_assignment_disabled' },
    ingredientLowStockNotificationSweep: { mode: 'any', keys: SERVER_FEATURE_GATES.stockManagement, label: 'Low stock notifications', reason: 'stock_management_disabled' },
    rafeqIntegrationHealthCheck: { mode: 'any', keys: SERVER_FEATURE_GATES.deliveryOps, label: 'Delivery integrations', reason: 'delivery_disabled' },
    rafeeqIntegrationHealthCheck: { mode: 'any', keys: SERVER_FEATURE_GATES.deliveryOps, label: 'Delivery integrations', reason: 'delivery_disabled' },
    setRafeeqApiKeys: { mode: 'any', keys: SERVER_FEATURE_GATES.deliveryOps, label: 'Delivery integrations', reason: 'delivery_disabled' },
    getRafeeqApiKeyStatus: { mode: 'any', keys: SERVER_FEATURE_GATES.deliveryOps, label: 'Delivery integrations', reason: 'delivery_disabled' },
    rafeeqCreateDelivery: { mode: 'any', keys: SERVER_FEATURE_GATES.deliveryOps, label: 'Delivery integrations', reason: 'delivery_disabled' },
    rafeeqSyncDeliveryStatus: { mode: 'any', keys: SERVER_FEATURE_GATES.deliveryOps, label: 'Delivery integrations', reason: 'delivery_disabled' },
    rafeeqCancelDelivery: { mode: 'any', keys: SERVER_FEATURE_GATES.deliveryOps, label: 'Delivery integrations', reason: 'delivery_disabled' },
    rafeeqUpdateDelivery: { mode: 'any', keys: SERVER_FEATURE_GATES.deliveryOps, label: 'Delivery integrations', reason: 'delivery_disabled' },
    rafeeqAutoDispatchOnPrepared: { mode: 'any', keys: SERVER_FEATURE_GATES.deliveryOps, label: 'Delivery integrations', reason: 'delivery_disabled' },
    startAssignmentWorkflowV2: { mode: 'any', keys: SERVER_FEATURE_GATES.manualAssignment, label: 'Manual Assignment', reason: 'manual_assignment_disabled' },
    handleManualAssignmentReminderResolution: { mode: 'any', keys: SERVER_FEATURE_GATES.manualAssignment, label: 'Manual Assignment', reason: 'manual_assignment_disabled' },
    sendManualAssignmentNotification: { mode: 'any', keys: SERVER_FEATURE_GATES.manualAssignment, label: 'Manual Assignment', reason: 'manual_assignment_disabled' },
    sendRiderNotification: { mode: 'any', keys: SERVER_FEATURE_GATES.deliveryRiders, label: 'Rider notifications', reason: 'riders_disabled' },
    notifyAttendanceChange: { mode: 'any', keys: SERVER_FEATURE_GATES.attendance, label: 'Attendance notifications', reason: 'attendance_disabled' },
    autoManageAttendance: { mode: 'any', keys: SERVER_FEATURE_GATES.attendance, label: 'Attendance management', reason: 'attendance_disabled' },
    notifyStockTransferChange: { mode: 'any', keys: SERVER_FEATURE_GATES.centralKitchen, label: 'Central Kitchen notifications', reason: 'central_kitchen_disabled' },
    notifyQrServiceRequestChange: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering notifications', reason: 'qr_ordering_disabled' },
    notifyPurchaseRequestChange: { mode: 'any', keys: SERVER_FEATURE_GATES.purchaseOrders, label: 'Purchase Request notifications', reason: 'purchase_orders_disabled' },
    processMarketingCampaign: { mode: 'any', keys: SERVER_FEATURE_GATES.marketingCampaigns, label: 'Customer Outreach', reason: 'marketing_campaigns_disabled' },
    pushCouponToAggregator: { mode: 'any', keys: SERVER_FEATURE_GATES.promotionsCoupons, label: 'Coupons', reason: 'promotions_coupons_disabled' },
    walletUpdateSettings: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletGetSettings: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletGetBalance: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletAdminAdjustPoints: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletListTransactions: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletReverseAdjustment: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletCreateRedemptionHold: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletCaptureRedemption: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletReleaseRedemptionHold: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletRefundTransaction: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletExpirePointsSweep: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletHoldCleanupSweep: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletPendingCaptureSweep: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    onWalletPaidOrderWritten: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    walletDiagnostics: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Wallet', reason: 'wallet_feature_disabled' },
    getCompanyWalletBalance: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Company Delivery Wallet', reason: 'wallet_feature_disabled' },
    getCompanyWalletTransactions: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Company Delivery Wallet', reason: 'wallet_feature_disabled' },
    initiateWalletTopUp: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Company Delivery Wallet', reason: 'wallet_feature_disabled' },
    verifyAndCreditWallet: { mode: 'any', keys: SERVER_FEATURE_GATES.wallet, label: 'Company Delivery Wallet', reason: 'wallet_feature_disabled' },
    generateQrToken: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering', reason: 'qr_ordering_disabled' },
    validateQrScan: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering', reason: 'qr_ordering_disabled' },
    qrUpdateSession: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering', reason: 'qr_ordering_disabled' },
    submitQrOrder: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering', reason: 'qr_ordering_disabled' },
    createServiceRequest: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering', reason: 'qr_ordering_disabled' },
    qrServiceRequestAction: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering', reason: 'qr_ordering_disabled' },
    closeQrSession: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering', reason: 'qr_ordering_disabled' },
    rotateQrToken: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering', reason: 'qr_ordering_disabled' },
    qrSessionTimeoutCheck: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering', reason: 'qr_ordering_disabled' },
    batchResolveServiceRequests: { mode: 'any', keys: SERVER_FEATURE_GATES.posQrOrdering, label: 'QR Ordering', reason: 'qr_ordering_disabled' },
});

const SERVER_FUNCTION_ENFORCEMENT_EXEMPTIONS = Object.freeze({
    // POS is intentionally direct Firestore/client-led in this release. These
    // entries stay documented so future audits do not silently reintroduce a
    // half-migrated server POS flow.
    posSubmitOrder: 'pos_direct_client_flow',
    posFinalizePayment: 'pos_direct_client_flow',
    posKdsTransitionOrder: 'pos_direct_client_flow',
    posUpdateKdsItemStatus: 'pos_direct_client_flow',
    posRemoveOrderItem: 'pos_direct_client_flow',
    posReconcileTableState: 'pos_direct_client_flow',
    posMarkTableClean: 'pos_direct_client_flow',
    posSeatTable: 'pos_direct_client_flow',
    posOpenRegisterSession: 'pos_direct_client_flow',
    posCloseRegisterSession: 'pos_direct_client_flow',
    posRepairRegisterSession: 'pos_direct_client_flow',
    posOperationalDiagnostics: 'pos_direct_client_flow',
    posRepairOperationalState: 'pos_direct_client_flow',
    myFatoorahInitiatePayment: 'legacy_payment_function_not_exported',
    myFatoorahExecutePayment: 'legacy_payment_function_not_exported',
    myFatoorahGetPaymentStatus: 'legacy_payment_function_not_exported',
    posFulfillBulkOrder: 'legacy_function_not_exported',
    posReconcileOrderInventory: 'legacy_function_not_exported',
    posInventoryDiagnostics: 'legacy_function_not_exported',
    rafeqIntegrationHealthCheck: 'delivery_integration_out_of_scope',
    rafeeqIntegrationHealthCheck: 'delivery_integration_out_of_scope',
    setRafeeqApiKeys: 'delivery_integration_out_of_scope',
    getRafeeqApiKeyStatus: 'delivery_integration_out_of_scope',
    rafeeqCreateDelivery: 'delivery_integration_out_of_scope',
    rafeeqSyncDeliveryStatus: 'delivery_integration_out_of_scope',
    rafeeqCancelDelivery: 'delivery_integration_out_of_scope',
    rafeeqUpdateDelivery: 'delivery_integration_out_of_scope',
    rafeeqAutoDispatchOnPrepared: 'delivery_integration_out_of_scope',
    startAssignmentWorkflowV2: 'delivery_driver_flow_out_of_scope',
    sendManualAssignmentNotification: 'delivery_driver_flow_out_of_scope',
    sendRiderNotification: 'delivery_driver_flow_out_of_scope',
    syncSenditDispatchStatus: 'sendit_compatibility_stub_only',
    // Enforced inside companyWalletFunctions.js via assertCompanyWalletFeature;
    // remove once tailExports.js passes requireServerFunctionFeature and
    // featureGate.test.js scans companyWalletFunctions.js.
    getCompanyWalletBalance: 'enforced_in_company_wallet_module',
    getCompanyWalletTransactions: 'enforced_in_company_wallet_module',
    initiateWalletTopUp: 'enforced_in_company_wallet_module',
    verifyAndCreditWallet: 'enforced_in_company_wallet_module',
});

function serverFeatureBool(value, fallback = true) {
    return typeof value === 'boolean' ? value : fallback;
}

function serverFeatureRootMap(raw) {
    const source = raw && typeof raw === 'object' && !Array.isArray(raw) ? raw : {};
    const nested = source.features;
    return nested && typeof nested === 'object' && !Array.isArray(nested) ? nested : source;
}

function serverFeatureModuleMap(raw, module) {
    const value = raw && raw[module];
    return value && typeof value === 'object' && !Array.isArray(value) ? value : null;
}

function normalizeServerFeatureMap(raw) {
    const normalized = {};
    const source = raw && typeof raw === 'object' && !Array.isArray(raw) ? raw : {};
    const root = serverFeatureRootMap(source);
    for (const [module, subFeatures] of Object.entries(SERVER_FEATURE_MODULES)) {
        const moduleMap = serverFeatureModuleMap(root, module);
        normalized[module] = {
            enabled: moduleMap ? serverFeatureBool(moduleMap.enabled, false) : false,
        };
        for (const subFeature of subFeatures) {
            normalized[module][subFeature] =
                moduleMap && Object.prototype.hasOwnProperty.call(moduleMap, subFeature)
                    ? serverFeatureBool(moduleMap[subFeature], false)
                    : defaultServerSubFeatureValue(source, root, module, subFeature);
        }
    }
    return normalized;
}

function defaultServerSubFeatureValue(source, root, module, subFeature) {
    if (module === 'finance' && subFeature === 'wallet') {
        const moduleMap = serverFeatureModuleMap(root, module);
        if (moduleMap && !Object.prototype.hasOwnProperty.call(moduleMap, subFeature)) {
            const tier = tierValue(
                source.activeTier,
                tierValue(source.lastAppliedPreset, tierValue(source.customTierBase, '')),
            );
            if (tier && tier !== 'basic') return true;
        }
    }
    return false;
}

function tierValue(value, fallback = '') {
    const normalized = String(value || '').trim().toLowerCase().replace(/[^a-z0-9]+/g, '_');
    if (normalized === 'elite' || normalized === 'intermediate' || normalized === 'basic') return normalized;
    return fallback;
}

function serverFeatureLabel(keys) {
    return (keys || [])
        .map(({ module, subFeature }) => subFeature ? `${module}.${subFeature}` : module)
        .join(' or ');
}

function serverFeatureAllowsKey(features, module, subFeature) {
    const moduleData = features?.[module];
    if (!moduleData || typeof moduleData !== 'object' || Array.isArray(moduleData)) return false;
    if (moduleData.enabled !== true) return false;
    if (!subFeature) return true;
    return moduleData[subFeature] === true;
}

function serverFeatureAllowsAny(features, keys) {
    return (keys || []).some((key) => serverFeatureAllowsKey(features, key.module, key.subFeature));
}

function serverFeatureAllowsAll(features, keys) {
    return (keys || []).every((key) => serverFeatureAllowsKey(features, key.module, key.subFeature));
}

function serverFunctionRequirement(functionName) {
    return SERVER_FUNCTION_FEATURE_REQUIREMENTS[functionName] || null;
}

function serverFunctionAllows(features, functionName) {
    const requirement = serverFunctionRequirement(functionName);
    if (!requirement) return true;
    return requirement.mode === 'all'
        ? serverFeatureAllowsAll(features, requirement.keys)
        : serverFeatureAllowsAny(features, requirement.keys);
}

module.exports = {
    SERVER_FEATURE_MODULES,
    SERVER_FEATURE_GATES,
    SERVER_FUNCTION_FEATURE_REQUIREMENTS,
    SERVER_FUNCTION_ENFORCEMENT_EXEMPTIONS,
    normalizeServerFeatureMap,
    serverFeatureAllowsAny,
    serverFeatureAllowsAll,
    serverFeatureAllowsKey,
    serverFeatureLabel,
    serverFunctionAllows,
    serverFunctionRequirement,
};
