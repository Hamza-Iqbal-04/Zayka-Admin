import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:universal_html/html.dart' as html;

import '../../../main.dart';
import '../../../services/aggregators/aggregator_service.dart';
import '../wallet/WalletTopUpScreen.dart';
import '../../../services/wallet/company_wallet_service.dart';
import '../../../utils/currency_formatter.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/Permissions.dart';
import '../../../Widgets/TimeUtils.dart';

// =============================================================================
// ServiceWalletPanel — entry-point widget embedded in the Rafeeq settings tab
// =============================================================================

class ServiceWalletPanel extends StatefulWidget {
  final String? branchId;
  const ServiceWalletPanel({super.key, required this.branchId});

  @override
  State<ServiceWalletPanel> createState() => _ServiceWalletPanelState();
}

class _ServiceWalletPanelState extends State<ServiceWalletPanel> {
  final CompanyWalletService _walletService = CompanyWalletService();
  final AggregatorService _aggregatorService = AggregatorService();

  // Balance is driven by a real-time Firestore stream — any server-side credit
  // (callback, sweep) immediately updates the UI without polling.
  StreamSubscription<CompanyWalletBalance>? _balanceSubscription;
  CompanyWalletBalance? _balance;
  List<CompanyWalletTransaction>? _transactions;
  bool _loading = true;
  bool _txLoading = false;
  String? _balanceError;
  String? _txError;
  String? _pendingInvoiceId;
  bool _isVerifyingPending = false;

  /// Prevents double-tap initiating two separate invoices.
  bool _isInitiating = false;

  String? get _activeBranchId {
    final raw = widget.branchId?.trim();
    return (raw == null || raw.isEmpty) ? null : raw;
  }

  String get _currencyCode {
    final fromBalance = _balance?.currency.trim();
    if (fromBalance != null && fromBalance.isNotEmpty) return fromBalance;
    final fromFormatter = CurrencyFormatter.defaultSymbol.trim();
    return fromFormatter.isNotEmpty ? fromFormatter : 'QAR';
  }

  bool _canManageWalletActions(UserScopeService? scope) {
    if (scope == null) return false;
    return scope.isSuperAdmin ||
        scope.isDevAdmin ||
        scope.can(Permissions.canManageWallet) ||
        scope.can(Permissions.canManageSettings);
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  @override
  void initState() {
    super.initState();
    final bId = _activeBranchId;
    if (bId != null) {
      _subscribeToBalance(bId);
      _refreshBalance(); // immediate fetch — don't wait for stream
      _loadTransactions();
      _checkPendingInvoice();
    } else {
      _loading = false;
    }
  }

  @override
  void didUpdateWidget(ServiceWalletPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.branchId?.trim() != oldWidget.branchId?.trim()) {
      _balanceSubscription?.cancel();
      _balanceSubscription = null;
      _balance = null;
      _transactions = null;
      _balanceError = null;
      _txError = null;
      _pendingInvoiceId = null;
      _isVerifyingPending = false;
      final bId = _activeBranchId;
      if (bId != null) {
        _subscribeToBalance(bId);
        _refreshBalance(); // immediate fetch on branch switch
        _loadTransactions();
        _checkPendingInvoice();
      } else {
        _loading = false;
      }
    }
  }

  @override
  void dispose() {
    _balanceSubscription?.cancel();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Real-time balance stream
  // ---------------------------------------------------------------------------

  void _subscribeToBalance(String branchId) {
    if (mounted) {
      setState(() {
        _loading = true;
        _balanceError = null;
      });
    }
    _balanceSubscription?.cancel();
    _balanceSubscription = _walletService
        .walletBalanceStream(branchId)
        .listen(
      (balance) {
        if (!mounted || _activeBranchId != branchId) return;
        setState(() {
          _balance = balance;
          _balanceError = null;
          _loading = false;
        });
      },
      onError: (e) {
        debugPrint('[Wallet] Balance stream error: $e');
        if (!mounted || _activeBranchId != branchId) return;
        setState(() {
          if (_balance == null) {
            _balanceError = 'Unable to load wallet balance.';
          }
          _loading = false;
        });
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Transaction history (one-time fetch, refreshed after top-up)
  // ---------------------------------------------------------------------------

  Future<List<CompanyWalletTransaction>?> _loadTransactions() async {
    final bId = _activeBranchId;
    if (bId == null) return null;
    if (mounted) {
      setState(() {
        _txLoading = true;
        _txError = null;
      });
    }
    try {
      final txs = await _walletService.getTransactions(branchId: bId, limit: 100);
      if (!mounted || _activeBranchId != bId) return null;
      setState(() {
        _transactions = txs;
        _txError = null;
        _txLoading = false;
      });
      return txs;
    } catch (e) {
      debugPrint('[Wallet] Failed to load transactions: $e');
      if (!mounted || _activeBranchId != bId) return null;
      setState(() {
        _txError = 'Failed to load transaction history.';
        _txLoading = false;
      });
      return null;
    }
  }

  /// Refresh balance from the cloud function (authoritative) AND reload transactions.
  /// Called after any top-up event to ensure balance is always up-to-date even if
  /// the Firestore stream was temporarily blocked or missed the update.
  Future<void> _loadBalance() async {
    await Future.wait([_refreshBalance(), _loadTransactions()]);
  }

  /// Directly fetches balance from the cloud function — bypasses Firestore rules,
  /// always returns the server's authoritative balance.
  Future<void> _refreshBalance() async {
    final bId = _activeBranchId;
    if (bId == null) return;
    try {
      final b = await _walletService.getBalance(bId);
      if (!mounted || _activeBranchId != bId) return;
      setState(() {
        _balance = b;
        _balanceError = null;
        _loading = false;
      });
    } catch (e) {
      debugPrint('[Wallet] _refreshBalance failed: $e');
      if (!mounted || _activeBranchId != bId) return;
      setState(() {
        if (_balance == null) {
          _balanceError = 'Unable to load wallet balance.';
        }
        _loading = false;
      });
    }
  }

  Widget _buildStatsChips(List<CompanyWalletTransaction> txs, Color onPrimary) {
    final now = TimeUtils.nowQatar();
    double todaySpend = 0;
    double monthSpend = 0;
    double monthTopup = 0;

    for (final tx in txs) {
      if (tx.timestamp == null) continue;
      final localTs = TimeUtils.getRestaurantTime(tx.timestamp!);
      if (localTs.year == now.year && localTs.month == now.month) {
        if (tx.type == 'debit') {
          monthSpend += tx.amount;
          if (localTs.day == now.day) todaySpend += tx.amount;
        } else {
          monthTopup += tx.amount;
        }
      }
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _statChip('Today', '−${CurrencyFormatter.format(todaySpend)}', Colors.white),
        _statChip('This Month', '−${CurrencyFormatter.format(monthSpend)}', Colors.white),
        _statChip('Topped Up', '+${CurrencyFormatter.format(monthTopup)}', const Color(0xFFB9F6CA)),
      ],
    );
  }

  Widget _statChip(String label, String amount, Color textColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.24),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label: ',
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
          Text(
            amount,
            style: TextStyle(color: textColor, fontSize: 11, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }

  Future<void> _checkPendingInvoice() async {
    final bId = _activeBranchId;
    if (bId == null) return;
    final pending = await _walletService.getPendingInvoice();
    final id = pending['invoiceId']?.trim();
    final pendingBranchId = pending['branchId']?.trim();
    if (!mounted || _activeBranchId != bId) return;
    if (id != null && id.isNotEmpty && pendingBranchId == bId) {
      setState(() => _pendingInvoiceId = id);
    } else {
      setState(() => _pendingInvoiceId = null);
    }
  }

  // ---------------------------------------------------------------------------
  // Pending invoice recovery — triggered by the recovery banner
  // ---------------------------------------------------------------------------

  Future<void> _resumePendingInvoice(String invoiceId) async {
    if (_isVerifyingPending) return;
    final bId = _activeBranchId;
    if (mounted) {
      setState(() {
        _isVerifyingPending = true;
      });
    }
    try {
      final result = await _walletService.verifyTopUp(invoiceId);
      if (!mounted || _activeBranchId != bId) return;
      if (result['success'] == true) {
        await _walletService.clearPendingInvoice();
        if (mounted && _activeBranchId == bId) {
          setState(() => _pendingInvoiceId = null);
          _showSuccessSnackbar();
          _loadBalance();
        }
      } else {
        AppErrorDialog.show(
          context,
          result['message']?.toString() ?? 'Payment not yet confirmed. Please try again later.',
        );
      }
    } catch (e) {
      if (mounted) AppErrorDialog.show(context, e.toString());
    } finally {
      if (mounted) {
        setState(() {
          _isVerifyingPending = false;
        });
      }
    }
  }

  Future<void> _dismissPendingInvoice() async {
    if (_isVerifyingPending) return;
    await _walletService.clearPendingInvoice();
    if (mounted) setState(() => _pendingInvoiceId = null);
  }

  // ---------------------------------------------------------------------------
  // Top-up flow entry point
  // ---------------------------------------------------------------------------

  void _showTopUpBottomSheet() {
    final userScope = Provider.of<UserScopeService?>(context, listen: false);
    if (!_canManageWalletActions(userScope)) return;
    if (_activeBranchId == null) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _TopUpAmountSheet(
        currentBalance: _balance?.balance ?? 0,
        currencyCode: _currencyCode,
        onInitiate: (amount, preOpenedWindow) =>
            _handlePaymentInitiation(ctx, amount, preOpenedWindow),
      ),
    );
  }

  /// Called from [_TopUpAmountSheet] after the user confirms an amount.
  ///
  /// [preOpenedWindow] is a synchronously-opened blank browser tab (web only),
  /// which we redirect to the real payment URL after getting it from the server.
  /// Opening the tab synchronously (before any await) is the only reliable way
  /// to bypass browser popup blockers.
  Future<void> _handlePaymentInitiation(
    BuildContext sheetCtx,
    double amount,
    dynamic preOpenedWindow,
  ) async {
    if (_isInitiating) return;
    _isInitiating = true;

    // Capture navigators before any await to satisfy use_build_context_synchronously.
    final sheetNavigator = Navigator.of(sheetCtx);
    final rootNavigator = Navigator.of(context);

    try {
      final bId = _activeBranchId;
      if (bId == null) throw Exception('No branch selected.');
      
      final result = await _walletService.initiateTopUp(bId, amount);
      final invoiceId = result['invoiceId'] ?? '';
      final paymentUrl = result['paymentUrl'] ?? '';

      if (invoiceId.isEmpty || paymentUrl.isEmpty) {
        throw Exception(
          'The payment gateway returned an invalid response. Please try again.',
        );
      }

      await _walletService.savePendingInvoice(invoiceId, bId);

      if (kIsWeb) {
        // Redirect the pre-opened blank tab to the real payment URL
        if (preOpenedWindow != null) {
          try {
            final win = preOpenedWindow as html.Window;
            win.location.href = paymentUrl;
          } catch (e) {
            debugPrint('[Wallet] Could not redirect pre-opened tab via location.href: $e');
            try {
              html.window.open(paymentUrl, 'paymentWindow');
            } catch (e2) {
              html.window.open(paymentUrl, '_blank');
            }
          }
        } else {
          // preOpenedWindow was null (shouldn't happen) — try directly
          html.window.open(paymentUrl, '_blank');
        }

        // Close the amount sheet, then show the web payment monitor
        if (mounted) {
          sheetNavigator.pop();
          _showPaymentMonitorBottomSheet(invoiceId, paymentUrl);
        }
      } else {
        // Mobile: open the WebView screen
        if (mounted) {
          sheetNavigator.pop();
          final success = await rootNavigator.push<bool>(
            MaterialPageRoute(
              builder: (_) => WalletTopUpScreen(
                invoiceId: invoiceId,
                paymentUrl: paymentUrl,
              ),
            ),
          );
          if (success == true && mounted) {
            _loadBalance();
            setState(() => _pendingInvoiceId = null);
            _showSuccessSnackbar();
          }
        }
      }
    } catch (e) {
      // If initiation fails, the browser might block window.close() due to the async gap.
      // We try to close it, and if it stays open, we write a friendly error message into the tab.
      if (preOpenedWindow != null && kIsWeb) {
        try {
          final win = preOpenedWindow as html.Window;
          win.close();
          // If the window is still not closed (blocked by browser), write an error message to it.
          if (win.closed != true) {
            (win.document as html.HtmlDocument).body?.innerHtml = '''
              <div style="font-family: sans-serif; display: flex; flex-direction: column; align-items: center; justify-content: center; height: 100vh; background-color: #fef2f2; margin: 0; text-align: center;">
                <h2 style="color: #dc2626;">Payment Failed to Start</h2>
                <p style="color: #4b5563;">You can safely close this tab and return to the app.</p>
              </div>
            ''';
          }
        } catch (_) {}
      }
      rethrow; // Propagate to _TopUpAmountSheet for inline error display
    } finally {
      _isInitiating = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Web payment monitor sheet
  // ---------------------------------------------------------------------------

  void _showPaymentMonitorBottomSheet(String invoiceId, String paymentUrl) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (_) => _PaymentMonitorSheet(
        invoiceId: invoiceId,
        paymentUrl: paymentUrl,
        onPaymentSuccess: () {
          _loadBalance();
          if (mounted) setState(() => _pendingInvoiceId = null);
          _showSuccessSnackbar();
        },
        onCancelled: () {
          _walletService.clearPendingInvoice().ignore();
          if (mounted) setState(() => _pendingInvoiceId = null);
          _loadBalance();
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Transaction history modal
  // ---------------------------------------------------------------------------

  void _showTransactionsModal() {
    final userScope = Provider.of<UserScopeService?>(context, listen: false);
    if (!_canManageWalletActions(userScope)) return;
    if (_txLoading) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Loading transaction history…'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    if (_transactions == null) {
      _loadTransactions();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _txError ?? 'Fetching transaction history…',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _TransactionsModal(
        transactions: _transactions!,
        onRefresh: _loadTransactions,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  void _showSuccessSnackbar() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Row(
          children: [
            Icon(Icons.check_circle_rounded, color: Colors.white),
            SizedBox(width: 10),
            Text('Wallet topped up successfully!', style: TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
        backgroundColor: Colors.green.shade600,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final userScope = Provider.of<UserScopeService?>(context);
    final canManage = _canManageWalletActions(userScope);
    final activeBranchId = _activeBranchId;

    if (activeBranchId == null) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: isDark ? Colors.blueGrey.shade900 : Colors.blueGrey.shade50,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.blueGrey.withValues(alpha: 0.2)),
        ),
        child: Column(
          children: [
            Icon(Icons.storefront_outlined, size: 48, color: Colors.blueGrey.shade400),
            const SizedBox(height: 16),
            Text(
              'Select a Branch',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.blueGrey.shade700),
            ),
            const SizedBox(height: 8),
            Text(
              'Please select a specific branch from the top menu to view and manage its Qore Delivery Wallet.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.blueGrey.shade600),
            ),
          ],
        ),
      );
    }

    final primaryColor = theme.colorScheme.primary;
    final onPrimary = theme.colorScheme.onPrimary;

    return StreamBuilder<List<AggregatorConfig>>(
      stream: _aggregatorService.streamConfigs(),
      builder: (context, snapshot) {
        final configs = snapshot.data ?? [];
        final rafeeqConfig = configs.where((c) => c.sourceKey == 'rafeeq').firstOrNull;
        final apiIntegration = rafeeqConfig?.apiIntegration;
        final billingEnabled =
            apiIntegration?.branchWalletBillingEnabled[activeBranchId] ??
                apiIntegration?.walletBillingEnabled ??
                true;
        final lowThreshold = apiIntegration?.lowBalanceThreshold ?? 50.0;
        final isLowBalance = _balance != null && _balance!.balance < lowThreshold;

        return Container(
          margin: const EdgeInsets.symmetric(vertical: 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            gradient: LinearGradient(
              colors: isDark
                  ? [const Color(0xFF2C323E), const Color(0xFF1E2128)]
                  : [primaryColor.withValues(alpha: 0.9), primaryColor],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            boxShadow: [
              BoxShadow(
                color: (isDark ? Colors.black : primaryColor).withValues(alpha: 0.3),
                blurRadius: 24,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Stack(
            children: [
              // Decorative circles
              Positioned(
                right: -60,
                top: -60,
                child: Container(
                  width: 200,
                  height: 200,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.05),
                  ),
                ),
              ),
              Positioned(
                left: -30,
                bottom: -30,
                child: Container(
                  width: 100,
                  height: 100,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.05),
                  ),
                ),
              ),

              // Content
              Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Header row
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(
                                  Icons.account_balance_wallet_rounded,
                                  color: onPrimary,
                                  size: 24,
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Qore Delivery Wallet',
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.bold,
                                        color: onPrimary,
                                        letterSpacing: 0.5,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Prepaid balance for Qore Delivery last-mile',
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: onPrimary.withValues(alpha: 0.78),
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (canManage) ...[
                          const SizedBox(width: 12),
                          Material(
                            color: Colors.black.withValues(alpha: 0.22),
                            borderRadius: BorderRadius.circular(12),
                            child: InkWell(
                              onTap: _showTransactionsModal,
                              borderRadius: BorderRadius.circular(12),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.history_rounded, size: 18, color: onPrimary),
                                    const SizedBox(width: 8),
                                    Text(
                                      'History',
                                      style: TextStyle(
                                        color: onPrimary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),

                    const SizedBox(height: 36),

                    // Balance row + CTA
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Available Balance',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: onPrimary.withValues(alpha: 0.85),
                                ),
                              ),
                              const SizedBox(height: 8),
                              if (_loading)
                                SizedBox(
                                  height: 40,
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: SizedBox(
                                      height: 24,
                                      width: 24,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        valueColor:
                                            AlwaysStoppedAnimation<Color>(onPrimary),
                                      ),
                                    ),
                                  ),
                                )
                              else if (_balanceError != null && _balance == null)
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.red.shade900.withValues(alpha: 0.85),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        _balanceError!,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    TextButton.icon(
                                      onPressed: () {
                                        _subscribeToBalance(activeBranchId);
                                        _refreshBalance();
                                      },
                                      style: TextButton.styleFrom(
                                        backgroundColor: Colors.white.withValues(alpha: 0.2),
                                        foregroundColor: Colors.white,
                                      ),
                                      icon: const Icon(Icons.refresh_rounded, size: 16),
                                      label: const Text('Retry'),
                                    ),
                                  ],
                                )
                              else
                                Text(
                                  CurrencyFormatter.format(
                                    _balance?.balance ?? 0,
                                    '$_currencyCode ',
                                  ),
                                  style: TextStyle(
                                    fontSize: 36,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -1,
                                    color: isLowBalance
                                        ? const Color(0xFFFFD1D1)
                                        : onPrimary,
                                  ),
                                ),
                              if (isLowBalance) ...[
                                const SizedBox(height: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.red.shade900.withValues(alpha: 0.88),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: Colors.redAccent.shade100.withValues(alpha: 0.6),
                                    ),
                                  ),
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.warning_rounded, color: Colors.white, size: 16),
                                      SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          'Balance low — top up now to avoid delivery failures',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                              const SizedBox(height: 12),
                              if (_transactions != null)
                                _buildStatsChips(_transactions!, onPrimary)
                              else if (_txError != null)
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.black.withValues(alpha: 0.32),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        _txError!,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    TextButton.icon(
                                      onPressed: _loadTransactions,
                                      style: TextButton.styleFrom(
                                        backgroundColor: Colors.white.withValues(alpha: 0.18),
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        minimumSize: Size.zero,
                                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      icon: const Icon(Icons.refresh_rounded, size: 14),
                                      label: const Text('Retry', style: TextStyle(fontSize: 11)),
                                    ),
                                  ],
                                ),
                              const SizedBox(height: 12),

                              // Pending invoice recovery banner
                              if (_pendingInvoiceId != null && canManage)
                                _PendingInvoiceBanner(
                                  isVerifying: _isVerifyingPending,
                                  onVerify: () =>
                                      _resumePendingInvoice(_pendingInvoiceId!),
                                  onDismiss: _dismissPendingInvoice,
                                ),

                              // Billing status badge
                              Container(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: billingEnabled
                                      ? Colors.green.shade900.withValues(alpha: 0.78)
                                      : Colors.red.shade900.withValues(alpha: 0.82),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: billingEnabled
                                        ? Colors.greenAccent.withValues(alpha: 0.55)
                                        : Colors.redAccent.shade100.withValues(alpha: 0.55),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      billingEnabled
                                          ? Icons.check_circle_outline
                                          : Icons.cancel_outlined,
                                      color: Colors.white,
                                      size: 14,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'Qore Billing: ${billingEnabled ? 'ON' : 'OFF'}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),

                        // Top Up CTA
                        if (canManage) ...[
                          const SizedBox(width: 12),
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: isDark ? Colors.black : primaryColor,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 16,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                              elevation: 0,
                            ),
                            onPressed: _showTopUpBottomSheet,
                            icon: const Icon(Icons.add_circle_outline, size: 20),
                            label: const Text(
                              'Top Up',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// =============================================================================
// _PendingInvoiceBanner — shown when a previous top-up was not yet verified
// =============================================================================

class _PendingInvoiceBanner extends StatelessWidget {
  final bool isVerifying;
  final VoidCallback onVerify;
  final VoidCallback onDismiss;

  const _PendingInvoiceBanner({
    required this.isVerifying,
    required this.onVerify,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.orange.shade800,
        borderRadius: BorderRadius.circular(10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: InkWell(
                borderRadius:
                    const BorderRadius.horizontal(left: Radius.circular(10)),
                onTap: isVerifying ? null : onVerify,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isVerifying)
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      else
                        const Icon(
                          Icons.warning_amber_rounded,
                          color: Colors.white,
                          size: 15,
                        ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          isVerifying
                              ? 'Verifying top-up…'
                              : 'Unfinished top-up — tap to verify',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Container(width: 1, height: 24, color: Colors.white30),
            InkWell(
              borderRadius:
                  const BorderRadius.horizontal(right: Radius.circular(10)),
              onTap: isVerifying ? null : onDismiss,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                child: Icon(Icons.close_rounded, color: Colors.white, size: 15),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// _TopUpAmountSheet — premium bottom sheet for amount selection
// =============================================================================

class _TopUpAmountSheet extends StatefulWidget {
  final double currentBalance;
  final String currencyCode;

  /// Called with (amount, preOpenedWindow).
  /// [preOpenedWindow] is a [html.WindowBase] on web, null on mobile.
  /// The callback should throw on failure — the sheet will show the error inline.
  final Future<void> Function(double amount, dynamic preOpenedWindow) onInitiate;

  const _TopUpAmountSheet({
    required this.currentBalance,
    required this.currencyCode,
    required this.onInitiate,
  });

  @override
  State<_TopUpAmountSheet> createState() => _TopUpAmountSheetState();
}

class _TopUpAmountSheetState extends State<_TopUpAmountSheet> {
  static const List<int> _presets = [50, 100, 200, 500];
  static const double _minAmount = 10;
  static const double _maxAmount = 50000;

  final _amountController = TextEditingController();
  int? _selectedPreset;
  bool _isLoading = false;
  String? _errorText;

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  double? get _parsedAmount {
    final t = _amountController.text.trim();
    if (t.isEmpty) return null;
    final parsed = double.tryParse(t);
    if (parsed == null || !parsed.isFinite) return null;
    return parsed;
  }

  String? _validate() {
    final amount = _parsedAmount;
    if (amount == null || !amount.isFinite) {
      return 'Please enter a valid amount.';
    }
    if (amount < _minAmount) {
      return 'Minimum top-up is ${_minAmount.toStringAsFixed(0)} ${widget.currencyCode}.';
    }
    if (amount > _maxAmount) {
      return 'Maximum top-up is ${_maxAmount.toStringAsFixed(0)} ${widget.currencyCode}.';
    }
    return null;
  }

  void _onPresetTap(int preset) {
    setState(() {
      _selectedPreset = preset;
      _amountController.text = preset.toString();
      _errorText = null;
    });
  }

  void _onConfirm() {
    final error = _validate();
    if (error != null) {
      setState(() => _errorText = error);
      return;
    }

    final amount = _parsedAmount!;

    // =========================================================
    // CRITICAL: Open the blank tab SYNCHRONOUSLY here, before
    // any `await`. This is the only reliable way to bypass
    // browser popup blockers — the tab must be opened as a
    // direct result of a user gesture, not after an async gap.
    // =========================================================
    dynamic preOpenedWindow;
    if (kIsWeb) {
      final cacheBuster = DateTime.now().millisecondsSinceEpoch;
      preOpenedWindow = html.window.open('/payment_loading.html?v=$cacheBuster', 'paymentWindow');
    }

    setState(() { _isLoading = true; _errorText = null; });

    widget.onInitiate(amount, preOpenedWindow)
        .then((_) {
          // Success path: the parent pops this sheet and shows the monitor.
          // If somehow we're still mounted (shouldn't happen), reset state.
          if (mounted) setState(() => _isLoading = false);
        })
        .catchError((e) {
          // Close pre-opened tab on failure
          if (preOpenedWindow != null) {
            try { (preOpenedWindow as html.Window).close(); } catch (_) {}
          }
          if (mounted) {
            setState(() {
              _isLoading = false;
              _errorText = e.toString().replaceAll('Exception: ', '');
            });
          }
        });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;

    final amount = _parsedAmount;
    final isValid = amount != null && amount >= _minAmount && amount <= _maxAmount;
    final newBalance =
        isValid ? (widget.currentBalance + amount) : widget.currentBalance;

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E2128) : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
            // Drag handle
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 12, bottom: 4),
                height: 4,
                width: 48,
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),

            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.account_balance_wallet_rounded,
                      color: primary,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Add Funds to Wallet',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: theme.textTheme.titleLarge?.color,
                          ),
                        ),
                        Text(
                          'Secure payment via MyFatoorah',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _isLoading ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                    style: IconButton.styleFrom(
                      backgroundColor: isDark ? Colors.white10 : Colors.grey.shade100,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // Current balance indicator
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                children: [
                  Text(
                    'Current balance: ',
                    style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
                  ),
                  Text(
                    CurrencyFormatter.format(widget.currentBalance),
                    style: TextStyle(
                      color: theme.textTheme.bodyMedium?.color,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (isValid) ...[
                    const SizedBox(width: 8),
                    Icon(Icons.arrow_forward_rounded, size: 14, color: Colors.grey.shade400),
                    const SizedBox(width: 8),
                    Text(
                      CurrencyFormatter.format(newBalance),
                      style: TextStyle(
                        color: Colors.green.shade600,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 20),

            // Preset amount pills
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                children: _presets.map((preset) {
                  final selected = _selectedPreset == preset;
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: preset != _presets.last ? 10 : 0,
                      ),
                      child: GestureDetector(
                        onTap: _isLoading ? null : () => _onPresetTap(preset),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          decoration: BoxDecoration(
                            color: selected
                                ? primary
                                : (isDark
                                    ? Colors.white.withValues(alpha: 0.06)
                                    : Colors.grey.shade100),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: selected
                                  ? primary
                                  : Colors.transparent,
                              width: 1.5,
                            ),
                          ),
                          child: Column(
                            children: [
                              Text(
                                '$preset',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: selected
                                      ? Colors.white
                                      : theme.textTheme.bodyLarge?.color,
                                ),
                              ),
                              Text(
                                widget.currencyCode,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: selected
                                      ? Colors.white.withValues(alpha: 0.8)
                                      : Colors.grey.shade500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),

            const SizedBox(height: 16),

            // Custom amount input
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: TextField(
                controller: _amountController,
                enabled: !_isLoading,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}$')),
                ],
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                onChanged: (_) => setState(() {
                  _selectedPreset = null;
                  _errorText = null;
                }),
                decoration: InputDecoration(
                  labelText: 'Or enter a custom amount',
                  prefixText: '${widget.currencyCode}  ',
                  prefixStyle: TextStyle(
                    color: Colors.grey.shade500,
                    fontWeight: FontWeight.w600,
                  ),
                  suffixText: 'Min: 10 ${widget.currencyCode}',
                  suffixStyle: TextStyle(
                    fontSize: 11,
                    color: Colors.grey.shade400,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  filled: true,
                  fillColor: isDark
                      ? Colors.white.withValues(alpha: 0.05)
                      : Colors.grey.shade50,
                  errorText: _errorText,
                ),
              ),
            ),

            const SizedBox(height: 24),

            // Payment methods badge
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                children: [
                  Icon(Icons.lock_rounded, size: 14, color: Colors.green.shade600),
                  const SizedBox(width: 6),
                  Text(
                    'Secured by MyFatoorah  ·  Visa, Mastercard, KNET & more',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Confirm button
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
              child: SizedBox(
                width: double.infinity,
                height: 56,
                child: ElevatedButton(
                  onPressed: _isLoading ? null : _onConfirm,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: primary,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: primary.withValues(alpha: 0.6),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    elevation: 0,
                  ),
                  child: _isLoading
                      ? const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(width: 12),
                            Text(
                              'Opening payment…',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        )
                      : Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.payment_rounded, size: 20),
                            const SizedBox(width: 10),
                            Text(
                              isValid
                                  ? 'Pay ${CurrencyFormatter.format(amount, '${widget.currencyCode} ')}'
                                  : 'Confirm Top-Up',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
            ],
          ),
        ),
      ),
    );
  }
}

// =============================================================================
// _PaymentMonitorSheet — web-only polling monitor shown after tab is opened
// =============================================================================

enum _MonitorStatus { waiting, success, timeout, failed }

class _PaymentMonitorSheet extends StatefulWidget {
  final String invoiceId;
  final String paymentUrl;
  final VoidCallback onPaymentSuccess;
  final VoidCallback onCancelled;

  const _PaymentMonitorSheet({
    required this.invoiceId,
    required this.paymentUrl,
    required this.onPaymentSuccess,
    required this.onCancelled,
  });

  @override
  State<_PaymentMonitorSheet> createState() => _PaymentMonitorSheetState();
}

class _PaymentMonitorSheetState extends State<_PaymentMonitorSheet>
    with TickerProviderStateMixin {
  final CompanyWalletService _walletService = CompanyWalletService();

  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _topupSubscription;
  Timer? _countdownTimer;
  DateTime? _lastAutoCheckAt;

  static const int _totalSeconds = 300; // 5 minutes
  int _secondsRemaining = _totalSeconds;
  _MonitorStatus _status = _MonitorStatus.waiting;
  bool _isManualVerifying = false;
  String _failureMessage = '';
  bool _isVerifying = false;
  bool _handled = false;

  StreamSubscription? _focusSubscription;
  StreamSubscription? _visibilitySubscription;

  late final AnimationController _pulseController;
  late final Animation<double> _pulseAnim;
  late final AnimationController _successController;
  late final Animation<double> _successAnim;

  @override
  void initState() {
    super.initState();

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.85, end: 1.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    _successController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    _successAnim = CurvedAnimation(
      parent: _successController,
      curve: Curves.elasticOut,
    );

    _startCountdown();
    _listenToTopupDoc();

    if (kIsWeb) {
      _focusSubscription = html.window.onFocus.listen((_) {
        _triggerFocusCheck();
      });
      _visibilitySubscription = html.document.onVisibilityChange.listen((_) {
        if (html.document.visibilityState == 'visible') {
          _triggerFocusCheck();
        }
      });
    }
  }

  @override
  void dispose() {
    _topupSubscription?.cancel();
    _countdownTimer?.cancel();
    _focusSubscription?.cancel();
    _visibilitySubscription?.cancel();
    _pulseController.dispose();
    _successController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------

  void _startCountdown() {
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      setState(() {
        if (_secondsRemaining > 0) {
          _secondsRemaining--;
        } else {
          t.cancel();
          _topupSubscription?.cancel();
          if (_status == _MonitorStatus.waiting) {
            _status = _MonitorStatus.timeout;
          }
        }
      });
    });
  }

  void _listenToTopupDoc() {
    _topupSubscription = FirebaseFirestore.instance
        .collection('wallet_topups')
        .doc(widget.invoiceId)
        .snapshots()
        .listen(
      (snap) {
        if (!mounted || !snap.exists || _status != _MonitorStatus.waiting) return;
        final data = snap.data() ?? {};
        final docStatus = data['status']?.toString().toLowerCase() ?? '';
        if (docStatus == 'completed') {
          _onPaymentConfirmed();
        } else if (docStatus == 'failed') {
          _onPaymentFailed(data['gatewayStatus']?.toString() ?? 'Payment failed.');
        }
      },
      onError: (e) {
        debugPrint('[Wallet] Topup listener error: $e');
      },
    );
  }

  void _triggerFocusCheck() {
    if (_status != _MonitorStatus.waiting) return;
    final now = DateTime.now();
    if (_lastAutoCheckAt != null && now.difference(_lastAutoCheckAt!).inSeconds < 15) {
      return;
    }
    _lastAutoCheckAt = now;
    _runVerification(isBackground: true);
  }

  Future<void> _runVerification({required bool isBackground}) async {
    if (_isVerifying || _status != _MonitorStatus.waiting) return;

    setState(() {
      _isVerifying = true;
      if (!isBackground) _isManualVerifying = true;
    });

    try {
      final result = await _walletService.verifyTopUp(widget.invoiceId);
      if (result['success'] == true) {
        await _onPaymentConfirmed();
      } else if (result['status'] == 'Failed') {
        await _onPaymentFailed(result['message']?.toString() ?? 'Payment failed.');
      } else if (!isBackground && mounted) {
        final msg = result['message']?.toString() ??
            'Payment not confirmed yet. Please wait or complete the payment in the browser tab.';
        _showInfoSnackbar(msg, isError: true);
      }
    } catch (e) {
      if (!isBackground && mounted) {
        _showInfoSnackbar('Verification could not be completed. Please try again.', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isVerifying = false;
          if (!isBackground) _isManualVerifying = false;
        });
      }
    }
  }

  Future<void> _onPaymentFailed(String errorMsg) async {
    if (_handled) return;
    _handled = true;
    _topupSubscription?.cancel();
    _countdownTimer?.cancel();
    await _walletService.clearPendingInvoice();

    if (!mounted) return;
    setState(() {
      _status = _MonitorStatus.failed;
      _failureMessage = errorMsg;
    });
  }

  Future<void> _onPaymentConfirmed() async {
    if (_handled) return;
    _handled = true;
    _topupSubscription?.cancel();
    _countdownTimer?.cancel();
    await _walletService.clearPendingInvoice();

    if (!mounted) return;
    setState(() => _status = _MonitorStatus.success);
    _pulseController.stop();
    _successController.forward();

    await Future.delayed(const Duration(milliseconds: 2000));
    if (mounted) {
      Navigator.pop(context);
      widget.onPaymentSuccess();
    }
  }

  void _reopenPaymentAndRetry() {
    _reopenPaymentTab();
    if (!mounted) return;
    setState(() {
      _handled = false;
      _status = _MonitorStatus.waiting;
      _secondsRemaining = _totalSeconds;
      _failureMessage = '';
    });
    _pulseController.repeat(reverse: true);
    _countdownTimer?.cancel();
    _startCountdown();
    _topupSubscription?.cancel();
    _listenToTopupDoc();
  }

  void _reopenPaymentTab() {
    if (kIsWeb) {
      html.window.open(widget.paymentUrl, '_blank');
    }
    _showInfoSnackbar('Payment tab reopened.', isError: false);
  }

  Future<void> _confirmCancel() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Cancel Top-Up?'),
        content: const Text(
          'If you have already completed the payment in the browser tab, your wallet will be credited automatically.\n\nAre you sure you want to stop monitoring?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep Waiting'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Cancel Top-Up'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      _topupSubscription?.cancel();
      _countdownTimer?.cancel();
      Navigator.pop(context);
      widget.onCancelled();
    }
  }

  void _showInfoSnackbar(String msg, {required bool isError}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? Colors.red.shade600 : Colors.green.shade600,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  String get _countdownText {
    final m = _secondsRemaining ~/ 60;
    final s = _secondsRemaining % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  double get _progressValue => _secondsRemaining / _totalSeconds;

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E2128) : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Drag handle
              Center(
                child: Container(
                  height: 4,
                  width: 48,
                  margin: const EdgeInsets.only(bottom: 24),
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // Status illustration
              _buildStatusIllustration(isDark, primary),

              const SizedBox(height: 24),

              // Status text
              _buildStatusText(theme),

              const SizedBox(height: 20),

              // Countdown / progress (waiting state only)
              if (_status == _MonitorStatus.waiting) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.timer_outlined, size: 16, color: Colors.grey.shade500),
                    const SizedBox(width: 6),
                    Text(
                      'Auto-checking for $_countdownText',
                      style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: _progressValue,
                    backgroundColor: Colors.grey.withValues(alpha: 0.2),
                    color: primary,
                    minHeight: 4,
                  ),
                ),
                const SizedBox(height: 24),

                // Action buttons
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton.icon(
                    onPressed: _isManualVerifying
                        ? null
                        : () => _runVerification(isBackground: false),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: primary,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      elevation: 0,
                    ),
                    icon: _isManualVerifying
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_circle_outline_rounded, size: 20),
                    label: Text(
                      _isManualVerifying
                          ? 'Checking…'
                          : "I've Completed the Payment",
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 12),

                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _reopenPaymentTab,
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: const Text('Reopen Tab'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextButton(
                        onPressed: _confirmCancel,
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.red,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text('Cancel'),
                      ),
                    ),
                  ],
                ),
              ],

              // Timeout or Failed state buttons
              if (_status == _MonitorStatus.timeout || _status == _MonitorStatus.failed) ...[
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton.icon(
                    onPressed: _status == _MonitorStatus.failed
                        ? () {
                            Navigator.pop(context);
                            widget.onCancelled();
                          }
                        : _reopenPaymentAndRetry,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _status == _MonitorStatus.failed ? Colors.red.shade600 : Colors.orange.shade600,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: Icon(_status == _MonitorStatus.failed ? Icons.close_rounded : Icons.open_in_new_rounded),
                    label: Text(
                      _status == _MonitorStatus.failed ? 'Close & Try Again' : 'Reopen Payment & Retry',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (_status == _MonitorStatus.timeout)
                  TextButton(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onCancelled();
                    },
                    style: TextButton.styleFrom(foregroundColor: Colors.grey),
                    child: const Text('Close & Cancel'),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatusIllustration(bool isDark, Color primary) {
    if (_status == _MonitorStatus.success) {
      return ScaleTransition(
        scale: _successAnim,
        child: Container(
          width: 80,
          height: 80,
          decoration: BoxDecoration(
            color: Colors.green.withValues(alpha: 0.1),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.check_circle_rounded,
            color: Colors.green,
            size: 48,
          ),
        ),
      );
    }

    if (_status == _MonitorStatus.timeout) {
      return Container(
        width: 80,
        height: 80,
        decoration: BoxDecoration(
          color: Colors.orange.withValues(alpha: 0.1),
          shape: BoxShape.circle,
        ),
        child: const Icon(
          Icons.timer_off_outlined,
          color: Colors.orange,
          size: 44,
        ),
      );
    }

    if (_status == _MonitorStatus.failed) {
      return Container(
        width: 80,
        height: 80,
        decoration: BoxDecoration(
          color: Colors.red.withValues(alpha: 0.1),
          shape: BoxShape.circle,
        ),
        child: const Icon(
          Icons.cancel_outlined,
          color: Colors.red,
          size: 44,
        ),
      );
    }

    // Waiting state — pulsing wallet icon
    return ScaleTransition(
      scale: _pulseAnim,
      child: Container(
        width: 80,
        height: 80,
        decoration: BoxDecoration(
          color: primary.withValues(alpha: 0.1),
          shape: BoxShape.circle,
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Icon(
              Icons.account_balance_wallet_rounded,
              color: primary,
              size: 40,
            ),
            Positioned(
              right: 12,
              top: 12,
              child: Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: Colors.green,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: isDark ? const Color(0xFF1E2128) : Colors.white,
                    width: 2,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusText(ThemeData theme) {
    if (_status == _MonitorStatus.success) {
      return Column(
        children: [
          const Text(
            'Payment Successful!',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.bold,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            'Your wallet balance has been updated.',
            style: TextStyle(color: Colors.grey.shade500, fontSize: 14),
            textAlign: TextAlign.center,
          ),
        ],
      );
    }

    if (_status == _MonitorStatus.timeout) {
      return Column(
        children: [
          const Text(
            'Verification Timed Out',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            'We stopped checking after 5 minutes. If you completed the payment, reopen the tab or retry.',
            style: TextStyle(color: Colors.grey.shade500, fontSize: 14),
            textAlign: TextAlign.center,
          ),
        ],
      );
    }

    if (_status == _MonitorStatus.failed) {
      return Column(
        children: [
          const Text(
            'Payment Failed',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.red),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            _failureMessage.isEmpty ? 'The payment could not be completed.' : _failureMessage,
            style: TextStyle(color: Colors.grey.shade500, fontSize: 14),
            textAlign: TextAlign.center,
          ),
        ],
      );
    }

    return Column(
      children: [
        const Text(
          'Complete Your Payment',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: const BoxDecoration(
                color: Colors.green,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                'Payment page opened in a new browser tab',
                style: TextStyle(color: Colors.grey.shade500, fontSize: 14),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'This sheet will close automatically when your payment is confirmed.',
          style: TextStyle(
            color: Colors.grey.shade400,
            fontSize: 12,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

// =============================================================================
// _TransactionsModal — transaction history bottom sheet (unchanged)
// =============================================================================

class _TransactionsModal extends StatefulWidget {
  final List<CompanyWalletTransaction> transactions;
  final Future<List<CompanyWalletTransaction>?> Function()? onRefresh;

  const _TransactionsModal({
    required this.transactions,
    this.onRefresh,
  });

  @override
  State<_TransactionsModal> createState() => _TransactionsModalState();
}

class _TransactionsModalState extends State<_TransactionsModal> {
  String _filter = 'All';
  late List<CompanyWalletTransaction> _txs;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _txs = widget.transactions;
  }

  Future<void> _handleRefresh() async {
    final cb = widget.onRefresh;
    if (cb == null || _refreshing) return;
    setState(() => _refreshing = true);
    try {
      final updated = await cb();
      if (mounted && updated != null) {
        setState(() => _txs = updated);
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  List<CompanyWalletTransaction> get _filteredTransactions {
    if (_filter == 'Credits') return _txs.where((t) => t.type == 'credit').toList();
    if (_filter == 'Debits') return _txs.where((t) => t.type == 'debit').toList();
    return _txs;
  }

  Widget _buildFilterChip(String label) {
    final isSelected = _filter == label;
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      onSelected: (selected) {
        if (selected) setState(() => _filter = label);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final txs = _filteredTransactions;

    return Container(
      height: MediaQuery.of(context).size.height * 0.75,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E2128) : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.1),
            blurRadius: 20,
            offset: const Offset(0, -5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 12, bottom: 8),
              height: 4,
              width: 48,
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 12, 20, 16),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Qore Delivery Transactions',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      letterSpacing: -0.5,
                    ),
                  ),
                ),
                if (widget.onRefresh != null) ...[
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Refresh',
                    icon: _refreshing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded),
                    onPressed: _refreshing ? null : _handleRefresh,
                    style: IconButton.styleFrom(
                      backgroundColor: isDark ? Colors.white10 : Colors.grey.shade100,
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(context),
                  style: IconButton.styleFrom(
                    backgroundColor: isDark ? Colors.white10 : Colors.grey.shade100,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                _buildFilterChip('All'),
                const SizedBox(width: 8),
                _buildFilterChip('Credits'),
                const SizedBox(width: 8),
                _buildFilterChip('Debits'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Divider(
            color: isDark ? Colors.white10 : Colors.grey.shade100,
            height: 1,
          ),
          Expanded(
            child: txs.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.receipt_long_rounded,
                          size: 64,
                          color: Colors.grey.withValues(alpha: 0.3),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'No transactions found.',
                          style: TextStyle(color: Colors.grey, fontSize: 16),
                        ),
                      ],
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    itemCount: txs.length,
                    separatorBuilder: (_, __) => Divider(
                      color: isDark ? Colors.white10 : Colors.grey.shade100,
                      height: 1,
                    ),
                    itemBuilder: (context, index) {
                      final tx = txs[index];
                      final isCredit = tx.type == 'credit';
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 6,
                          horizontal: 8,
                        ),
                        leading: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: (isCredit ? Colors.green : Colors.red)
                                .withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            isCredit
                                ? Icons.arrow_downward_rounded
                                : Icons.arrow_upward_rounded,
                            color: isCredit ? Colors.green : Colors.red,
                            size: 20,
                          ),
                        ),
                        title: Text(
                          tx.description,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                          ),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              tx.timestamp != null
                                  ? DateFormat('MMM d, yyyy • h:mm a')
                                      .format(TimeUtils.getRestaurantTime(tx.timestamp!))
                                  : 'Unknown Date',
                              style: TextStyle(
                                color: Colors.grey.shade600,
                                fontSize: 13,
                              ),
                            ),
                            if (tx.referenceId.trim().isNotEmpty)
                              Text(
                                'Ref: ${tx.referenceId.trim()}',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.grey.shade500,
                                  fontSize: 11,
                                ),
                              ),
                          ],
                        ),
                        trailing: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              '${isCredit ? '+' : '−'}${CurrencyFormatter.format(tx.amount)}',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                                color: isCredit ? Colors.green : Colors.red,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Bal: ${CurrencyFormatter.format(tx.balanceAfter)}',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey.shade600,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
