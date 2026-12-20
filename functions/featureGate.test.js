const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const {
    SERVER_FUNCTION_ENFORCEMENT_EXEMPTIONS,
    SERVER_FEATURE_GATES,
    SERVER_FUNCTION_FEATURE_REQUIREMENTS,
    normalizeServerFeatureMap,
    serverFeatureAllowsAny,
    serverFeatureAllowsAll,
    serverFeatureAllowsKey,
    serverFunctionAllows,
} = require("./featureGate");

function enabledConfig(overrides = {}) {
    const all = {};
    for (const [module, subFeatures] of Object.entries(require("./featureGate").SERVER_FEATURE_MODULES)) {
        all[module] = { enabled: true };
        for (const sub of subFeatures) all[module][sub] = true;
    }
    return normalizeServerFeatureMap({ ...all, ...overrides });
}

test("server feature normalization fails closed for missing and malformed config", () => {
    const missing = normalizeServerFeatureMap(null);
    assert.equal(serverFeatureAllowsKey(missing, "pos"), false);
    assert.equal(serverFeatureAllowsKey(missing, "pos", "kitchen_display"), false);
    assert.equal(serverFunctionAllows(missing, "posSubmitOrder"), false);

    const malformed = normalizeServerFeatureMap({
        pos: true,
        inventory: { enabled: "yes", stock_management: "true" },
    });
    assert.equal(serverFeatureAllowsKey(malformed, "pos"), false);
    assert.equal(serverFeatureAllowsKey(malformed, "inventory", "stock_management"), false);
});

test("legacy elite app feature docs default wallet on while basic stays off", () => {
    const elite = normalizeServerFeatureMap({
        activeTier: "elite",
        finance: { enabled: true, expenses: true, payroll: true },
    });
    const basic = normalizeServerFeatureMap({
        activeTier: "basic",
        finance: { enabled: true, expenses: true, payroll: false },
    });

    assert.equal(serverFunctionAllows(elite, "walletGetBalance"), true);
    assert.equal(serverFunctionAllows(basic, "walletGetBalance"), false);
});

test("basic POS can submit orders while floor-plan and KDS actions remain gated", () => {
    const features = enabledConfig({
        pos: {
            enabled: true,
            qr_ordering: false,
            floor_management: false,
            table_reservations: false,
            kitchen_display: false,
            bulk_orders: false,
            delivery_orders: false,
            split_billing: false,
            cash_register: false,
        },
    });

    assert.equal(serverFunctionAllows(features, "posSubmitOrder"), true);
    assert.equal(serverFunctionAllows(features, "posFinalizePayment"), true);
    assert.equal(serverFunctionAllows(features, "posKdsTransitionOrder"), false);
    assert.equal(serverFeatureAllowsAny(features, SERVER_FEATURE_GATES.pos), true);
    assert.equal(serverFeatureAllowsAny(features, SERVER_FEATURE_GATES.posKitchenDisplay), false);
    assert.equal(serverFeatureAllowsAny(features, SERVER_FEATURE_GATES.posSplitBilling), false);
});

test("composite server gates require every dependency when mode is all", () => {
    const full = enabledConfig();
    assert.equal(serverFeatureAllowsAll(full, SERVER_FEATURE_GATES.recipeStockControlAll), true);

    const recipesOnly = enabledConfig({
        inventory: { enabled: true, stock_management: false },
        supply_chain: { enabled: true, ingredients: true, recipes: true },
        settings: { enabled: true, menu_management: true },
    });
    assert.equal(serverFeatureAllowsAll(recipesOnly, SERVER_FEATURE_GATES.recipeStockControlAll), false);
});

test("server function requirements reference known feature gates", () => {
    for (const [name, requirement] of Object.entries(SERVER_FUNCTION_FEATURE_REQUIREMENTS)) {
        assert.ok(requirement.keys.length > 0, `${name} has no feature keys`);
        assert.ok(["any", "all"].includes(requirement.mode), `${name} has invalid mode`);
        const full = enabledConfig();
        assert.equal(serverFunctionAllows(full, name), true, `${name} should be allowed when all features are on`);
    }
});

test("server function requirements are enforced or explicitly exempted", () => {
    const indexSource = [
        fs.readFileSync(path.join(__dirname, "index.js"), "utf8"),
        fs.readFileSync(path.join(__dirname, "tailExports.js"), "utf8"),
        fs.readFileSync(path.join(__dirname, "recoveredFunctions.js"), "utf8"),
        fs.readFileSync(path.join(__dirname, "walletFunctions.js"), "utf8"),
        fs.readFileSync(path.join(__dirname, "centralKitchenV2.js"), "utf8"),
        fs.readFileSync(path.join(__dirname, "posForceClearPin.js"), "utf8"),
    ].join("\n");
    for (const name of Object.keys(SERVER_FUNCTION_FEATURE_REQUIREMENTS)) {
        const requirePattern = new RegExp(`requireServerFunctionFeature\\(['"]${name}['"]\\)`);
        const walletRequirePattern = new RegExp(`requireWalletFeature\\(['"]${name}['"]\\)`);
        const walletSkipPattern = new RegExp(`safeFeatureEnabled\\(['"]${name}['"]\\)`);
        const skipPattern = new RegExp(`serverFunctionFeatureEnabled\\(['"]${name}['"]\\)`);
        const recoveredCallablePattern = new RegExp(`callable\\(ctx, exports, ['"]${name}['"]`);
        const enforced = requirePattern.test(indexSource) ||
            walletRequirePattern.test(indexSource) ||
            walletSkipPattern.test(indexSource) ||
            skipPattern.test(indexSource) ||
            recoveredCallablePattern.test(indexSource);
        const exemption = SERVER_FUNCTION_ENFORCEMENT_EXEMPTIONS[name];
        assert.ok(
            enforced || exemption,
            `${name} must call a server feature gate or be explicitly exempted`,
        );
    }
});

test("disabled tiered server actions fail closed independently", () => {
    const basic = normalizeServerFeatureMap({
        pos: { enabled: true },
        inventory: { enabled: true, stock_management: true },
        supply_chain: { enabled: false },
        human_resources: { enabled: false },
        finance: { enabled: false },
    });

    assert.equal(serverFunctionAllows(basic, "inventoryWriteOffExpiredBatch"), true);
    assert.equal(serverFunctionAllows(basic, "supplierSendOrRequestEmail"), false);
    assert.equal(serverFunctionAllows(basic, "poSendOrRequestEmail"), false);
    assert.equal(serverFunctionAllows(basic, "notifyAttendanceChange"), false);
    assert.equal(serverFunctionAllows(basic, "ckCreateTransfer"), false);
});

test("order lifecycle and rider assignment gates are independent", () => {
    const posOnly = normalizeServerFeatureMap({
        pos: { enabled: true },
        orders: { enabled: false, order_history: false, manual_assignment: false },
        delivery: { enabled: false, riders: false, manual_assignment: false },
    });
    assert.equal(serverFunctionAllows(posOnly, "orderLifecycleAction"), true);
    assert.equal(serverFunctionAllows(posOnly, "riderAssignmentAction"), false);

    const manualAssignmentOnly = normalizeServerFeatureMap({
        pos: { enabled: false },
        orders: { enabled: true, order_history: false, manual_assignment: true },
        delivery: { enabled: true, riders: true, manual_assignment: false },
    });
    assert.equal(serverFunctionAllows(manualAssignmentOnly, "orderLifecycleAction"), false);
    assert.equal(serverFunctionAllows(manualAssignmentOnly, "riderAssignmentAction"), true);
});

test("report export functions require at least one report toggle", () => {
    const noReports = enabledConfig({
        reports: {
            enabled: true,
            sales_report: false,
            finance_report: false,
            operations_report: false,
        },
    });
    assert.equal(serverFunctionAllows(noReports, "reportStartExportJob"), false);
    assert.equal(serverFunctionAllows(noReports, "processReportExportJob"), false);

    const salesOnly = enabledConfig({
        reports: {
            enabled: true,
            sales_report: true,
            finance_report: false,
            operations_report: false,
        },
    });
    assert.equal(serverFunctionAllows(salesOnly, "reportStartExportJob"), true);
    assert.equal(serverFunctionAllows(salesOnly, "processReportExportJob"), true);
});

test("POS register callables require cash register while diagnostics require POS", () => {
    const posWithoutCashRegister = normalizeServerFeatureMap({
        pos: {
            enabled: true,
            cash_register: false,
        },
    });
    assert.equal(serverFunctionAllows(posWithoutCashRegister, "posOperationalDiagnostics"), true);
    assert.equal(serverFunctionAllows(posWithoutCashRegister, "posRepairOperationalState"), true);
    assert.equal(serverFunctionAllows(posWithoutCashRegister, "posOpenRegisterSession"), false);
    assert.equal(serverFunctionAllows(posWithoutCashRegister, "posCloseRegisterSession"), false);
    assert.equal(serverFunctionAllows(posWithoutCashRegister, "posRepairRegisterSession"), false);

    const cashRegisterEnabled = normalizeServerFeatureMap({
        pos: {
            enabled: true,
            cash_register: true,
        },
    });
    assert.equal(serverFunctionAllows(cashRegisterEnabled, "posOpenRegisterSession"), true);
    assert.equal(serverFunctionAllows(cashRegisterEnabled, "posCloseRegisterSession"), true);
    assert.equal(serverFunctionAllows(cashRegisterEnabled, "posRepairRegisterSession"), true);
});

test("POS bulk order V2 callables work when pos.bulk_orders is enabled even without central_kitchen", () => {
    const posBulkOnly = normalizeServerFeatureMap({
        pos: {
            enabled: true,
            bulk_orders: true,
        },
        inventory: {
            enabled: true,
            central_kitchen: false,
        },
    });
    assert.equal(serverFunctionAllows(posBulkOnly, "bulkFulfillOrderV2"), true);
    assert.equal(serverFunctionAllows(posBulkOnly, "bulkCancelOrderV2"), true);
    assert.equal(serverFunctionAllows(posBulkOnly, "resolveBulkCancellationV2"), true);
});
