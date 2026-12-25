import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../../../services/wallet/company_wallet_service.dart';
import '../../../Widgets/AppErrorDialog.dart';

/// Mobile-only full-screen payment WebView.
///
/// On web, this widget is never shown — the web flow uses [_PaymentMonitorSheet]
/// inside [ServiceWalletPanel] instead.
class WalletTopUpScreen extends StatefulWidget {
  final String invoiceId;
  final String paymentUrl;

  const WalletTopUpScreen({
    super.key,
    required this.invoiceId,
    required this.paymentUrl,
  });

  @override
  State<WalletTopUpScreen> createState() => _WalletTopUpScreenState();
}

class _WalletTopUpScreenState extends State<WalletTopUpScreen> {
  final CompanyWalletService _walletService = CompanyWalletService();
  late final WebViewController _controller;

  bool _isPageLoading = true;
  bool _isVerifying = false;
  bool _paymentCompleted = false;
  bool _invalidUrl = false;

  // Firestore real-time listener — auto-detects when the backend credits the wallet
  StreamSubscription? _walletTopupSubscription;

  @override
  void initState() {
    super.initState();
    final parsedUri = Uri.tryParse(widget.paymentUrl.trim());
    if (parsedUri == null ||
        parsedUri.scheme.toLowerCase() != 'https' ||
        parsedUri.host.trim().isEmpty) {
      _invalidUrl = true;
      _isPageLoading = false;
      return;
    }
    if (!kIsWeb) _initWebView(parsedUri);
    _listenToTopupStatus();
  }

  @override
  void dispose() {
    _walletTopupSubscription?.cancel();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Firestore listener — watches the wallet_topups doc for this invoice
  // ---------------------------------------------------------------------------

  void _listenToTopupStatus() {
    // Watch the wallet_topups document for this invoice.
    // When the backend (callback or sweep) marks it "completed", auto-close.
    _walletTopupSubscription = FirebaseFirestore.instance
        .collection('wallet_topups')
        .doc(widget.invoiceId)
        .snapshots()
        .listen(
      (snap) async {
        if (!snap.exists || _paymentCompleted) return;
        final status = snap.data()?['status']?.toString();
        if (status == 'completed') {
          _paymentCompleted = true;
          _walletTopupSubscription?.cancel();
          await _walletService.clearPendingInvoice();
          if (mounted) Navigator.pop(context, true);
        }
      },
      onError: (e) {
        debugPrint('[PaymentWebView] Firestore listener error: $e');
        // Fall back gracefully — user can still tap "Verify" manually
      },
    );
  }

  // ---------------------------------------------------------------------------
  // WebView setup
  // ---------------------------------------------------------------------------

  void _initWebView(Uri initialUri) {
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.transparent)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() => _isPageLoading = true);
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _isPageLoading = false);
          },
          onWebResourceError: (error) {
            debugPrint('[PaymentWebView] Resource error: ${error.description}');
          },
          onNavigationRequest: (request) {
            if (_isMyfatoorahCallback(request.url)) {
              debugPrint('[PaymentWebView] Caught callback URL: ${request.url}');
              // Trigger manual verification as backup
              _verifyPayment(isBackground: false);
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      )
      ..loadRequest(initialUri);
  }

  /// Checks whether [rawUrl] is a MyFatoorah payment result/callback URL.
  /// Requires a matching callback host/path so 3DS bank ACS redirects containing
  /// generic query parameters like `paymentId` or `InvoiceId` are not blocked.
  bool _isMyfatoorahCallback(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();

    final isBackendCallbackHost = host.endsWith('.cloudfunctions.net') ||
        host.endsWith('.a.run.app') ||
        host.endsWith('.web.app') ||
        host.endsWith('.firebaseapp.com') ||
        host.contains('mddprod-2954f');

    if (isBackendCallbackHost && path.contains('myfatoorahwebhook')) {
      return true;
    }

    const knownPaths = [
      'paymentsucceeded',
      'paymentfailed',
      'paymentcancelled',
      'invoicepayment',
      'resultpage',
      'payment-result',
      'payment-success',
      'payment-failed',
      'payment-cancel',
      'checkoutsuccess',
      'checkoutfail',
    ];
    final isKnownCallbackHost =
        isBackendCallbackHost || host.endsWith('myfatoorah.com');
    if (isKnownCallbackHost && knownPaths.any((p) => path.contains(p))) {
      return true;
    }

    if (isBackendCallbackHost) {
      final q = uri.queryParameters;
      if (q.containsKey('paymentId') ||
          q.containsKey('PaymentId') ||
          q.containsKey('InvoiceId') ||
          q.containsKey('invoiceId') ||
          q.containsKey('paymentStatus') ||
          (q.containsKey('Id') && q.containsKey('status'))) {
        return true;
      }
    }

    return false;
  }

  // ---------------------------------------------------------------------------
  // Manual verification (backup — primary path is the Firestore listener)
  // ---------------------------------------------------------------------------

  Future<void> _verifyPayment({required bool isBackground}) async {
    if (_isVerifying || _paymentCompleted) return;
    if (mounted && !isBackground) setState(() => _isVerifying = true);

    try {
      final result = await _walletService.verifyTopUp(widget.invoiceId);
      final success = result['success'] == true;

      if (success) {
        _paymentCompleted = true;
        _walletTopupSubscription?.cancel();
        await _walletService.clearPendingInvoice();
        if (mounted) Navigator.pop(context, true);
      } else if (!isBackground && mounted) {
        final msg =
            result['message']?.toString() ?? 'Payment not confirmed yet. Please wait.';
        AppErrorDialog.show(context, msg);
      }
    } catch (e) {
      if (!isBackground && mounted) {
        AppErrorDialog.show(context, 'Verification failed: $e');
      }
    } finally {
      if (mounted && !isBackground) setState(() => _isVerifying = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    if (_invalidUrl) {
      return Scaffold(
        appBar: AppBar(title: const Text('Secure Payment')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline_rounded, size: 56, color: Colors.red.shade600),
                const SizedBox(height: 16),
                const Text(
                  'Invalid Payment Link',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                const Text(
                  'The payment gateway did not return a valid HTTPS URL. Please go back and try again.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
                const SizedBox(height: 20),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Go Back'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (kIsWeb) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.web_asset_off_rounded, size: 64, color: Colors.grey),
              const SizedBox(height: 16),
              const Text('In-app browser is not available on web.'),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Go Back'),
              ),
            ],
          ),
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _isVerifying) return;
        final nav = Navigator.of(context);
        final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Text('Leave Payment?'),
            content: const Text(
              'If you have already paid, your wallet will be credited automatically. You can safely leave.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Stay'),
              ),
              TextButton(
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Leave Anyway'),
              ),
            ],
          ),
        );
        if (confirm == true && mounted) nav.pop(false);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.green.shade50,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Icon(Icons.lock_rounded, size: 14, color: Colors.green.shade700),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Secure Payment', style: TextStyle(fontSize: 15)),
                  Text(
                    'Ref: ${widget.invoiceId}',
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.grey.shade500,
                      fontWeight: FontWeight.normal,
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            if (_isVerifying)
              const Padding(
                padding: EdgeInsets.all(16),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              TextButton.icon(
                onPressed: () => _verifyPayment(isBackground: false),
                icon: const Icon(Icons.check_circle_outline, size: 18),
                label: const Text('Verify'),
              ),
          ],
        ),
        body: Stack(
          children: [
            WebViewWidget(controller: _controller),

            if (_isPageLoading)
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: LinearProgressIndicator(),
              ),

            if (_isVerifying)
              Container(
                color: Colors.black38,
                child: Center(
                  child: Card(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 20),
                          Text(
                            'Verifying Payment…',
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                          ),
                          SizedBox(height: 8),
                          Text(
                            'Please wait — do not close the app.',
                            style: TextStyle(color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
