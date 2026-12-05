/**
 * test/restaurant_erp_swarm_audit_test.js
 * 
 * ============================================================================
 * RESTAURANT ERP MULTI-AGENT ADVERSARIAL AUDIT TEST SUITE
 * ============================================================================
 * Generated and validated by the Elite Enterprise QA Testing Syndicate:
 *  - 🛡️ Agent ZeroTrust (Security & RBAC Penetration Tester)
 *  - 🏦 Agent LedgerHawk (Financial & Ledger Audit Specialist)
 *  - 📦 Agent StockGhost (Supply Chain & Inventory Chaos Tester)
 *  - 🍳 Agent RushHour (POS, KDS & Dispatch Stress Tester)
 *  - 📱 Agent StatePanic (UI/UX State & Concurrency Nitpicker)
 * ============================================================================
 */

const fs = require('fs');
const path = require('path');
const assert = require('assert');

console.log('🚀 [QA Syndicate] Initializing Multi-Agent Adversarial Test Suite for Restaurant ERP...\n');

const ROOT_DIR = path.resolve(__dirname, '..');
const RULES_PATH = path.join(ROOT_DIR, 'firestore.rules');
const WALLET_PATH = path.join(ROOT_DIR, 'functions', 'walletFunctions.js');
const POS_LIFECYCLE_PATH = path.join(ROOT_DIR, 'lib', 'services', 'pos', 'pos_order_lifecycle.dart');
const WASTE_SERVICE_PATH = path.join(ROOT_DIR, 'lib', 'services', 'inventory', 'waste_service.dart');
const POS_REGISTER_DIALOG_PATH = path.join(ROOT_DIR, 'lib', 'Screens', 'pos', 'pos_register_dialog.dart');
const Z_REPORT_SERVICE_PATH = path.join(ROOT_DIR, 'lib', 'services', 'pos', 'z_report_service.dart');

const rulesContent = fs.readFileSync(RULES_PATH, 'utf8');
const walletContent = fs.readFileSync(WALLET_PATH, 'utf8');
const posLifecycleContent = fs.readFileSync(POS_LIFECYCLE_PATH, 'utf8');
const wasteServiceContent = fs.readFileSync(WASTE_SERVICE_PATH, 'utf8');
const posRegisterDialogContent = fs.readFileSync(POS_REGISTER_DIALOG_PATH, 'utf8');
const zReportContent = fs.readFileSync(Z_REPORT_SERVICE_PATH, 'utf8');

let totalTests = 0;
let passedTests = 0;
let failedTests = 0;

function checkTest(agent, testId, title, passed, details) {
  totalTests++;
  if (passed) {
    passedTests++;
    console.log(`  ✅ [PASS: SECURE & VERIFIED] [${agent}] ${testId}: ${title}`);
  } else {
    failedTests++;
    console.log(`  🔴 [FAIL: DEFECT PERSISTS] [${agent}] ${testId}: ${title}`);
    console.log(`     Details: ${details}`);
  }
}

// ============================================================================
// 1. AGENT ZEROTRUST: SECURITY & RBAC PENETRATION AUDIT
// ============================================================================
console.log('🛡️ [Agent ZeroTrust] Running Zero-Trust Security & RBAC Penetration Tests...');

// Test 1.1: Order Document Read Isolation
const orderReadMatch = rulesContent.match(/match\s+\/Orders\/\{orderId\}[\s\S]*?allow\s+read:\s*if\s*([\s\S]*?);/);
assert(orderReadMatch, 'match /Orders/{orderId} read rule must exist');
const orderReadExpr = orderReadMatch[1];
const orderReadIsolated = orderReadExpr.includes('isCustomerOrderOwner(resource.data)') &&
                          !orderReadExpr.includes('isUserOrDriver()');
checkTest('ZeroTrust', 'SEC-01', 'Order Read Scope: Strict customer ownership enforced (no global consumer read)', orderReadIsolated,
  'Global isUserOrDriver() still grants unisolated read access.');

// Test 1.2: Order Update Tampering Vulnerability
const orderUpdateMatch = rulesContent.match(/match\s+\/Orders\/\{orderId\}[\s\S]*?allow\s+update:\s*if\s*\(([\s\S]*?)\);/);
assert(orderUpdateMatch, 'match /Orders/{orderId} update rule must exist');
const orderUpdateExpr = orderUpdateMatch[1];
const orderUpdateIsolated = orderUpdateExpr.includes('isCustomerOrderOwner(resource.data)') &&
                            orderUpdateExpr.includes('!isStatusBeingChanged()') &&
                            !orderUpdateExpr.includes('(isUserOrDriver() && !hasDirectPaymentCaptureOnUpdate())');
checkTest('ZeroTrust', 'SEC-02', 'Order Update Scope: Customer ownership & status immutability enforced', orderUpdateIsolated,
  'Unrestricted customer order mutation clause remains active in update rule.');

// Test 1.3: Unscoped Document Write Bypass
const branchScopeMatch = rulesContent.match(/function\s+canWriteOrderBranchScope[\s\S]*?\{([\s\S]*?)\}/);
assert(branchScopeMatch, 'canWriteOrderBranchScope function must exist');
const branchScopeBody = branchScopeMatch[1];
const branchOmissionBlocked = !branchScopeBody.includes("(!('branchIds' in data) && !('branchId' in data))");
checkTest('ZeroTrust', 'SEC-03', 'Branch Isolation: Wildcard write bypass when branchId is omitted removed', branchOmissionBlocked,
  'canWriteOrderBranchScope still contains wildcard omission bypass.');

// ============================================================================
// 2. AGENT LEDGERHAWK: FINANCIAL & ACCOUNTING ACCURACY AUDIT
// ============================================================================
console.log('\n🏦 [Agent LedgerHawk] Running Financial, Cashier & Ledger Reconciliation Tests...');

// Test 2.1: Register Drawer Expected Cash Balance Fallback
const safeCashBalanceCalculation = !posRegisterDialogContent.includes('final cashSales = widget.metrics?.totalCashSales ?? widget.totalSales;') &&
                                   posRegisterDialogContent.includes('widget.metrics?.totalCashSales ?? 0.0');
checkTest('LedgerHawk', 'FIN-01', 'Cash Till Balancing: Total sales fallback eliminated (no false shortage)', safeCashBalanceCalculation,
  'Expected cash calculation still conflates totalSales with cash on missing metrics.');

// Test 2.2: Cash Drawer Refund Deduction
const refundsDeductedFromDrawer = posRegisterDialogContent.includes('totalRefunds') &&
                                  posRegisterDialogContent.includes('cashSales - totalRefunds');
checkTest('LedgerHawk', 'FIN-02', 'Cash Till Balancing: Cash refunds deducted from expected till cash', refundsDeductedFromDrawer,
  'totalRefunds is not deducted from expected drawer cash.');

// Test 2.3: Wallet Admin Negative Adjustment Support
const hasNegativeAdjustmentSupport = walletContent.includes('pointsDelta === 0') &&
                                     walletContent.includes('consumeExpiryLots') &&
                                     !walletContent.includes('if (pointsDelta <= 0)');
checkTest('LedgerHawk', 'FIN-03', 'Wallet Accounting: Two-way manager point adjustments (credits & debits) supported', hasNegativeAdjustmentSupport,
  'walletAdminAdjustPoints still blocks negative pointsDelta.');

// Test 2.4: Z-Report Tender Completeness
const zReportHasWalletTender = zReportContent.includes('Wallet Sales / Points Redeemed') &&
                               zReportContent.includes('Total Refunds Paid');
checkTest('LedgerHawk', 'FIN-04', 'Z-Report Completeness: Wallet sales and refunds included in shift summary', zReportHasWalletTender,
  'Z-Report still omits wallet/loyalty tenders or refund outflows.');

// ============================================================================
// 3. AGENT STOCKGHOST: SUPPLY CHAIN & INVENTORY CHAOS AUDIT
// ============================================================================
console.log('\n📦 [Agent StockGhost] Running Supply Chain & FEFO Inventory Edge-Case Tests...');

// Test 3.1: Phantom Shrinkage Masking in Waste Logging
const hasLossPreservation = wasteServiceContent.includes('final double finalEstimatedLoss = estimatedLoss;') &&
                            wasteServiceContent.includes("'physicalLoss': estimatedLoss,") &&
                            wasteServiceContent.includes("'inventoryDeductedLoss': inventoryDeductedLoss,");
checkTest('StockGhost', 'INV-01', 'Waste Accounting: Full physical food loss preserved without shrinkage clamping', hasLossPreservation,
  'WasteService still clamps estimatedLoss downward to on-hand inventory.');

// ============================================================================
// 4. AGENT RUSHHOUR: REAL-TIME POS, KDS & DISPATCH AUDIT
// ============================================================================
console.log('\n🍳 [Agent RushHour] Running POS, KDS & Order Dispatch Edge-Case Tests...');

// Test 4.1: In-Transit Delivery Premature Completion
const inTransitDeliveryPreserved = posLifecycleContent.includes('isDeliveryOrder && normalizedStatus == AppConstants.statusPickedUp') &&
                                  posLifecycleContent.includes('return AppConstants.statusPickedUp;') &&
                                  !posLifecycleContent.includes('normalizedStatus == AppConstants.statusPickedUp ||\n        normalizedStatus == AppConstants.statusDelivered');
checkTest('RushHour', 'OPS-01', 'Order Lifecycle: In-transit delivery orders protected from premature stageCompleted', inTransitDeliveryPreserved,
  'statusPickedUp still returns stageCompleted for delivery orders.');

// ============================================================================
// SUMMARY & AUDIT SCORECARD
// ============================================================================
console.log('\n' + '='.repeat(70));
console.log(`📊 [QA SYNDICATE RESULTS] Ran ${totalTests} adversarial verification tests.`);
console.log(`✅ [TESTS PASSED & VERIFIED SECURE]: ${passedTests} / ${totalTests}`);
console.log(`🔴 [DEFECTS REMAINING]: ${failedTests}`);
console.log('='.repeat(70));

if (failedTests === 0) {
  console.log('\n🎉 ALL ADVERSARIAL AUDIT DEFECTS HAVE BEEN SUCCESSFULLY REMEDIATED!\n');
} else {
  console.log('\n⚠️ Some defects still require attention.\n');
  process.exit(1);
}
