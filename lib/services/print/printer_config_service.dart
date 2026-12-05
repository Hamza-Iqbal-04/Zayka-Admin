import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum PrinterSlot {
  receipt,
  kitchen,
}

enum ThermalPaperSize {
  roll80,
  roll58,
}

class PrinterConfigService extends ChangeNotifier {
  static PrinterConfigService? _instance;
  static PrinterConfigService get instance =>
      _instance ??= PrinterConfigService();

  static const String _keyReceiptName = 'printer_config_receipt_name';
  static const String _keyReceiptUrl = 'printer_config_receipt_url';
  static const String _keyKitchenName = 'printer_config_kitchen_name';
  static const String _keyKitchenUrl = 'printer_config_kitchen_url';
  static const String _keyPaperSize = 'printer_config_paper_size';
  static const String _keySilentReceipt = 'printer_config_silent_receipt';
  static const String _keySilentKitchen = 'printer_config_silent_kitchen';
  static const String _keyAutoKotAccept = 'printer_config_auto_kot_accept';
  static const String _keyAutoKotPos = 'printer_config_auto_kot_pos';
  static const String _keyAutoReceiptPayment =
      'printer_config_auto_receipt_payment';
  static const String _keyAutoReceiptAccept =
      'printer_config_auto_receipt_accept';
  static const String _keyAutoKickDrawerPayment =
      'printer_config_auto_kick_drawer_payment';
  static const String _keyAutoKickDrawerRegister =
      'printer_config_auto_kick_drawer_register';
  static const String _keyDrawerPin =
      'printer_config_drawer_pin';

  SharedPreferences? _prefs;
  bool _isLoaded = false;

  String? _receiptPrinterName;
  String? _receiptPrinterUrl;
  String? _kitchenPrinterName;
  String? _kitchenPrinterUrl;
  ThermalPaperSize _paperSize = ThermalPaperSize.roll80;
  bool _silentPrintReceipt = false;
  bool _silentPrintKitchen = false;
  bool _autoPrintKotOnAccept = true;
  bool _autoPrintKotOnPosSubmit = false;
  bool _autoPrintReceiptOnPayment = true;
  bool _autoPrintReceiptOnAccept = false;
  bool _autoKickDrawerOnPayment = true;
  bool _autoKickDrawerOnRegister = true;
  int _drawerPin = 0; // 0 = Pin 2 (Standard ESC/POS), 1 = Pin 5

  List<Printer> _printers = [];
  bool _isLoadingPrinters = false;

  // QoreHardware Agent Integration (Printers & Physical Peripherals)
  static const String kDefaultAgentUrl = 'http://127.0.0.1:18888';
  bool _isAgentConnected = false;
  List<String> _agentPrinters = [];
  final Map<String, bool> _agentPrinterOnlineStatus = {};
  Timer? _agentHealthTimer;

  PrinterConfigService() {
    _instance = this;
  }

  bool get isLoaded => _isLoaded;
  bool get isLoading => _isLoadingPrinters;
  List<Printer> get printers => List.unmodifiable(_printers);
  bool get isAgentConnected => _isAgentConnected;
  List<String> get agentPrinters => List.unmodifiable(_agentPrinters);
  String get agentUrl => kDefaultAgentUrl;
  String? get receiptPrinterName => _receiptPrinterName;
  String? get receiptPrinterUrl => _receiptPrinterUrl;
  String? get kitchenPrinterName => _kitchenPrinterName;
  String? get kitchenPrinterUrl => _kitchenPrinterUrl;
  ThermalPaperSize get paperSize => _paperSize;
  bool get silentPrintReceipt => _silentPrintReceipt;
  bool get silentPrintKitchen => _silentPrintKitchen;
  bool get autoPrintKotOnAccept => _autoPrintKotOnAccept;
  bool get autoPrintKotOnPosSubmit => _autoPrintKotOnPosSubmit;
  bool get autoPrintReceiptOnPayment => _autoPrintReceiptOnPayment;
  bool get autoPrintReceiptOnAccept => _autoPrintReceiptOnAccept;
  bool get autoKickDrawerOnPayment => _autoKickDrawerOnPayment;
  bool get autoKickDrawerOnRegister => _autoKickDrawerOnRegister;
  int get drawerPin => _drawerPin;

  PdfPageFormat get pdfPageFormat {
    switch (_paperSize) {
      case ThermalPaperSize.roll58:
        return const PdfPageFormat(
          48 * PdfPageFormat.mm,
          double.infinity,
          marginLeft: 2 * PdfPageFormat.mm,
          marginRight: 2 * PdfPageFormat.mm,
          marginTop: 4 * PdfPageFormat.mm,
          marginBottom: 4 * PdfPageFormat.mm,
        );
      case ThermalPaperSize.roll80:
        return const PdfPageFormat(
          70 * PdfPageFormat.mm,
          double.infinity,
          marginLeft: 3 * PdfPageFormat.mm,
          marginRight: 3 * PdfPageFormat.mm,
          marginTop: 4 * PdfPageFormat.mm,
          marginBottom: 4 * PdfPageFormat.mm,
        );
    }
  }

  bool isConfigured(PrinterSlot slot) {
    switch (slot) {
      case PrinterSlot.receipt:
        return (_receiptPrinterName != null &&
                _receiptPrinterName!.trim().isNotEmpty) ||
            (_receiptPrinterUrl != null &&
                _receiptPrinterUrl!.trim().isNotEmpty);
      case PrinterSlot.kitchen:
        return (_kitchenPrinterName != null &&
                _kitchenPrinterName!.trim().isNotEmpty) ||
            (_kitchenPrinterUrl != null &&
                _kitchenPrinterUrl!.trim().isNotEmpty) ||
            isConfigured(PrinterSlot.receipt);
    }
  }

  String? getPrinterName(PrinterSlot slot) {
    switch (slot) {
      case PrinterSlot.receipt:
        return _receiptPrinterName;
      case PrinterSlot.kitchen:
        return (_kitchenPrinterName != null &&
                _kitchenPrinterName!.trim().isNotEmpty)
            ? _kitchenPrinterName
            : _receiptPrinterName;
    }
  }

  String? getPrinterUrl(PrinterSlot slot) {
    switch (slot) {
      case PrinterSlot.receipt:
        return _receiptPrinterUrl;
      case PrinterSlot.kitchen:
        return (_kitchenPrinterUrl != null &&
                _kitchenPrinterUrl!.trim().isNotEmpty)
            ? _kitchenPrinterUrl
            : _receiptPrinterUrl;
    }
  }

  bool isSilentEnabled(PrinterSlot slot) {
    switch (slot) {
      case PrinterSlot.receipt:
        return _silentPrintReceipt;
      case PrinterSlot.kitchen:
        return _silentPrintKitchen || _silentPrintReceipt;
    }
  }

  Future<void> initialize() async {
    if (_isLoaded) return;
    try {
      _prefs = await SharedPreferences.getInstance();
      _receiptPrinterName = _prefs?.getString(_keyReceiptName);
      _receiptPrinterUrl = _prefs?.getString(_keyReceiptUrl);
      _kitchenPrinterName = _prefs?.getString(_keyKitchenName);
      _kitchenPrinterUrl = _prefs?.getString(_keyKitchenUrl);

      final savedPaper = _prefs?.getString(_keyPaperSize);
      if (savedPaper == 'roll58' || savedPaper == '58mm') {
        _paperSize = ThermalPaperSize.roll58;
      } else {
        _paperSize = ThermalPaperSize.roll80;
      }

      _silentPrintReceipt = _prefs?.getBool(_keySilentReceipt) ?? false;
      _silentPrintKitchen = _prefs?.getBool(_keySilentKitchen) ?? false;
      _autoPrintKotOnAccept = _prefs?.getBool(_keyAutoKotAccept) ?? true;
      _autoPrintKotOnPosSubmit = _prefs?.getBool(_keyAutoKotPos) ?? false;
      _autoPrintReceiptOnPayment =
          _prefs?.getBool(_keyAutoReceiptPayment) ?? true;
      _autoPrintReceiptOnAccept =
          _prefs?.getBool(_keyAutoReceiptAccept) ?? false;
      _autoKickDrawerOnPayment =
          _prefs?.getBool(_keyAutoKickDrawerPayment) ?? true;
      _autoKickDrawerOnRegister =
          _prefs?.getBool(_keyAutoKickDrawerRegister) ?? true;
      _drawerPin = _prefs?.getInt(_keyDrawerPin) ?? 0;

      _isLoaded = true;
      notifyListeners();
      unawaited(refreshPrinters());
      unawaited(checkAgentHealth());

      _agentHealthTimer?.cancel();
      _agentHealthTimer = Timer.periodic(const Duration(seconds: 8), (_) {
        checkAgentHealth();
      });
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Init error: $e');
      _isLoaded = true;
    }
  }

  @override
  void dispose() {
    _agentHealthTimer?.cancel();
    super.dispose();
  }

  /// Checks if QorePrint local agent is active on 127.0.0.1:18888
  Future<bool> checkAgentHealth() async {
    try {
      final response = await http
          .get(Uri.parse('$kDefaultAgentUrl/health'))
          .timeout(const Duration(seconds: 2));

      if (response.statusCode == 200) {
        if (!_isAgentConnected) {
          _isAgentConnected = true;
          notifyListeners();
          unawaited(refreshAgentPrinters());
        }
        return true;
      }
    } catch (_) {
      // Agent is offline or unreachable
    }

    if (_isAgentConnected) {
      _isAgentConnected = false;
      notifyListeners();
    }
    return false;
  }

  /// Fetches real Windows printer names from the local agent
  Future<List<String>> refreshAgentPrinters() async {
    try {
      final response = await http
          .get(Uri.parse('$kDefaultAgentUrl/printers'))
          .timeout(const Duration(seconds: 3));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final list = (data['printers'] as List<dynamic>?)
                ?.map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList() ??
            [];
        _agentPrinters = list;
        _agentPrinterOnlineStatus.clear();

        final details = data['details'] as List<dynamic>?;
        if (details != null) {
          for (final item in details) {
            if (item is Map) {
              final name = (item['name'] ?? '').toString().trim();
              final isOnline = item['isOnline'] == true;
              if (name.isNotEmpty) {
                _agentPrinterOnlineStatus[name] = isOnline;
              }
            }
          }
        } else {
          for (final name in list) {
            _agentPrinterOnlineStatus[name] = true;
          }
        }

        _isAgentConnected = true;
        notifyListeners();
        return list;
      }
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Agent printers error: $e');
    }
    return _agentPrinters;
  }

  /// Checks if a printer name is currently connected and ready (not offline/unplugged)
  bool isPrinterOnline(String? printerName) {
    if (printerName == null || printerName.trim().isEmpty) return false;
    final clean = printerName.trim();
    if (_isAgentConnected) {
      return _agentPrinterOnlineStatus[clean] ?? false;
    }
    return _printers.any((p) => p.name.trim().toLowerCase() == clean.toLowerCase());
  }

  /// Sends PDF bytes to the agent for silent background printing
  Future<bool> printViaAgent({
    required String printerName,
    required Uint8List pdfBytes,
    required String jobName,
  }) async {
    try {
      final payload = jsonEncode({
        'printer': printerName,
        'pdfBase64': base64Encode(pdfBytes),
        'jobName': jobName,
      });

      final response = await http
          .post(
            Uri.parse('$kDefaultAgentUrl/print'),
            headers: {'Content-Type': 'application/json'},
            body: payload,
          )
          .timeout(const Duration(seconds: 10));

      return response.statusCode == 200;
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Print via agent failed: $e');
      return false;
    }
  }

  /// Kicks open the cash drawer attached to the receipt thermal printer
  Future<bool> kickCashDrawer({
    String? printerName,
    int? pinOverride,
  }) async {
    final target = printerName ?? getPrinterName(PrinterSlot.receipt);
    if (target == null || target.trim().isEmpty) {
      debugPrint(
          '⚠️ [PrinterConfigService] No receipt printer configured for cash drawer kick');
      return false;
    }

    final pin = pinOverride ?? _drawerPin;

    try {
      final response = await http
          .post(
            Uri.parse('$kDefaultAgentUrl/open-cash-drawer'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'printer': target.trim(),
              'pin': pin,
            }),
          )
          .timeout(const Duration(seconds: 4));

      final success = response.statusCode == 200;
      if (success) {
        debugPrint(
            '⚡ [PrinterConfigService] Cash drawer kicked on $target (Pin ${pin == 1 ? 5 : 2})');
      } else {
        debugPrint(
            '⚠️ [PrinterConfigService] Cash drawer kick returned status: ${response.statusCode}');
      }
      return success;
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Cash drawer error: $e');
      return false;
    }
  }

  Future<void> setCustomPrinterName(PrinterSlot slot, String? name) async {
    _prefs ??= await SharedPreferences.getInstance();
    switch (slot) {
      case PrinterSlot.receipt:
        _receiptPrinterName = name;
        _receiptPrinterUrl = null;
        if (name != null && name.trim().isNotEmpty) {
          await _prefs?.setString(_keyReceiptName, name.trim());
          await _prefs?.remove(_keyReceiptUrl);
        } else {
          await _prefs?.remove(_keyReceiptName);
          await _prefs?.remove(_keyReceiptUrl);
        }
        break;
      case PrinterSlot.kitchen:
        _kitchenPrinterName = name;
        _kitchenPrinterUrl = null;
        if (name != null && name.trim().isNotEmpty) {
          await _prefs?.setString(_keyKitchenName, name.trim());
          await _prefs?.remove(_keyKitchenUrl);
        } else {
          await _prefs?.remove(_keyKitchenName);
          await _prefs?.remove(_keyKitchenUrl);
        }
        break;
    }
    notifyListeners();
  }

  Future<void> refreshPrinters() async {
    if (_isLoadingPrinters) return;
    _isLoadingPrinters = true;
    notifyListeners();
    try {
      if (!kIsWeb) {
        final list = await Printing.listPrinters();
        _printers = list;
      } else {
        // On Flutter Web, browsers cannot enumerate local OS printers natively.
        // We fetch system printers via the local QorePrint Agent daemon!
        await refreshAgentPrinters();
      }
    } catch (e) {
      if (e is! UnimplementedError) {
        debugPrint('⚠️ [PrinterConfigService] Scan error: $e');
      }
    } finally {
      _isLoadingPrinters = false;
      notifyListeners();
    }
  }

  /// Resolves the configured OS printer for a given slot.
  /// CRITICAL: If the printer is not found or not configured, this returns `null`.
  /// It NEVER falls back to `printers.first`.
  Future<Printer?> resolvePrinter(PrinterSlot slot) async {
    if (kIsWeb) {
      // On web, direct resolution via Printing.listPrinters() is not supported by browsers.
      return null;
    }

    final targetName = getPrinterName(slot);
    final targetUrl = slot == PrinterSlot.receipt
        ? _receiptPrinterUrl
        : _kitchenPrinterUrl;

    if ((targetName == null || targetName.trim().isEmpty) &&
        (targetUrl == null || targetUrl.trim().isEmpty)) {
      return null;
    }

    try {
      final printers = await Printing.listPrinters();
      if (printers.isEmpty) return null;

      // 1. Match by exact URL if available
      if (targetUrl != null && targetUrl.trim().isNotEmpty) {
        for (final p in printers) {
          if (p.url == targetUrl.trim()) return p;
        }
      }

      // 2. Match by exact Name
      if (targetName != null && targetName.trim().isNotEmpty) {
        for (final p in printers) {
          if (p.name.trim().toLowerCase() == targetName.trim().toLowerCase()) {
            return p;
          }
        }
      }

      // 3. Substring match by Name
      if (targetName != null && targetName.trim().isNotEmpty) {
        for (final p in printers) {
          if (p.name.toLowerCase().contains(targetName.toLowerCase())) {
            return p;
          }
        }
      }

      return null;
    } catch (e) {
      if (e is! UnimplementedError) {
        debugPrint('⚠️ [PrinterConfigService] Error listing printers: $e');
      }
      return null;
    }
  }

  Future<void> setPrinter(PrinterSlot slot, Printer? printer) async {
    _prefs ??= await SharedPreferences.getInstance();
    switch (slot) {
      case PrinterSlot.receipt:
        _receiptPrinterName = printer?.name;
        _receiptPrinterUrl = printer?.url;
        if (printer != null) {
          await _prefs?.setString(_keyReceiptName, printer.name);
          await _prefs?.setString(_keyReceiptUrl, printer.url);
        } else {
          await _prefs?.remove(_keyReceiptName);
          await _prefs?.remove(_keyReceiptUrl);
        }
        break;
      case PrinterSlot.kitchen:
        _kitchenPrinterName = printer?.name;
        _kitchenPrinterUrl = printer?.url;
        if (printer != null) {
          await _prefs?.setString(_keyKitchenName, printer.name);
          await _prefs?.setString(_keyKitchenUrl, printer.url);
        } else {
          await _prefs?.remove(_keyKitchenName);
          await _prefs?.remove(_keyKitchenUrl);
        }
        break;
    }
    notifyListeners();
  }

  Future<void> setSilentPrint(PrinterSlot slot, bool enabled) async {
    _prefs ??= await SharedPreferences.getInstance();
    switch (slot) {
      case PrinterSlot.receipt:
        _silentPrintReceipt = enabled;
        await _prefs?.setBool(_keySilentReceipt, enabled);
        break;
      case PrinterSlot.kitchen:
        _silentPrintKitchen = enabled;
        await _prefs?.setBool(_keySilentKitchen, enabled);
        break;
    }
    notifyListeners();
  }

  Future<void> setPaperSize(ThermalPaperSize size) async {
    _prefs ??= await SharedPreferences.getInstance();
    _paperSize = size;
    await _prefs?.setString(
        _keyPaperSize, size == ThermalPaperSize.roll58 ? 'roll58' : 'roll80');
    notifyListeners();
  }

  Future<void> setAutoPrintKotOnAccept(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoPrintKotOnAccept = value;
    await _prefs?.setBool(_keyAutoKotAccept, value);
    notifyListeners();
  }

  Future<void> setAutoPrintKotOnPosSubmit(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoPrintKotOnPosSubmit = value;
    await _prefs?.setBool(_keyAutoKotPos, value);
    notifyListeners();
  }

  Future<void> setAutoPrintReceiptOnPayment(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoPrintReceiptOnPayment = value;
    await _prefs?.setBool(_keyAutoReceiptPayment, value);
    notifyListeners();
  }

  Future<void> setAutoPrintReceiptOnAccept(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoPrintReceiptOnAccept = value;
    await _prefs?.setBool(_keyAutoReceiptAccept, value);
    notifyListeners();
  }

  Future<void> setAutoKickDrawerOnPayment(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoKickDrawerOnPayment = value;
    await _prefs?.setBool(_keyAutoKickDrawerPayment, value);
    notifyListeners();
  }

  Future<void> setAutoKickDrawerOnRegister(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoKickDrawerOnRegister = value;
    await _prefs?.setBool(_keyAutoKickDrawerRegister, value);
    notifyListeners();
  }

  Future<void> setDrawerPin(int pin) async {
    _prefs ??= await SharedPreferences.getInstance();
    _drawerPin = pin;
    await _prefs?.setInt(_keyDrawerPin, pin);
    notifyListeners();
  }
}
