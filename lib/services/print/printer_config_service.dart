import 'dart:async';
import 'package:flutter/foundation.dart';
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
  bool _autoPrintKotOnPosSubmit = true;
  bool _autoPrintReceiptOnPayment = true;
  bool _autoPrintReceiptOnAccept = false;

  List<Printer> _printers = [];
  bool _isLoadingPrinters = false;

  PrinterConfigService() {
    _instance = this;
  }

  bool get isLoaded => _isLoaded;
  bool get isLoading => _isLoadingPrinters;
  List<Printer> get printers => List.unmodifiable(_printers);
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
                _kitchenPrinterUrl!.trim().isNotEmpty);
    }
  }

  String? getPrinterName(PrinterSlot slot) {
    switch (slot) {
      case PrinterSlot.receipt:
        return _receiptPrinterName;
      case PrinterSlot.kitchen:
        return _kitchenPrinterName;
    }
  }

  String? getPrinterUrl(PrinterSlot slot) {
    switch (slot) {
      case PrinterSlot.receipt:
        return _receiptPrinterUrl;
      case PrinterSlot.kitchen:
        return _kitchenPrinterUrl;
    }
  }

  bool isSilentEnabled(PrinterSlot slot) {
    switch (slot) {
      case PrinterSlot.receipt:
        return _silentPrintReceipt;
      case PrinterSlot.kitchen:
        return _silentPrintKitchen;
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
      _autoPrintKotOnPosSubmit = _prefs?.getBool(_keyAutoKotPos) ?? true;
      _autoPrintReceiptOnPayment =
          _prefs?.getBool(_keyAutoReceiptPayment) ?? true;
      _autoPrintReceiptOnAccept =
          _prefs?.getBool(_keyAutoReceiptAccept) ?? false;

      _isLoaded = true;
      notifyListeners();
      unawaited(refreshPrinters());
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Init error: $e');
      _isLoaded = true;
    }
  }

  Future<void> refreshPrinters() async {
    if (_isLoadingPrinters) return;
    _isLoadingPrinters = true;
    notifyListeners();
    try {
      final list = await Printing.listPrinters();
      _printers = list;
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Scan error: $e');
    } finally {
      _isLoadingPrinters = false;
      notifyListeners();
    }
  }

  /// Resolves the configured OS printer for a given slot.
  /// CRITICAL: If the printer is not found or not configured, this returns `null`.
  /// It NEVER falls back to `printers.first`.
  Future<Printer?> resolvePrinter(PrinterSlot slot) async {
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
      debugPrint('⚠️ [PrinterConfigService] Error listing printers: $e');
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
}
