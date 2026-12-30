import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'kot_station_router.dart';

enum PrinterSlot {
  receipt,
  kitchen,
  drinks,
  desserts,
}

enum ThermalPaperSize {
  roll80,
  roll58,
}

class SerialPortInfo {
  final String port;
  final String label;

  const SerialPortInfo({required this.port, required this.label});
}

enum CashDrawerCloseCheckMode {
  auto,
  physical,
  software,
}

class CashDrawerStatusResult {
  final bool supported;
  final bool? isOpen; // null when unsupported or unknown
  final String transport; // tcp_direct | serial_com | winspool_usb | offline | legacy_agent | none
  final int? rawByte;
  final bool? pin3High;
  final String? reason;
  final String message;

  const CashDrawerStatusResult({
    required this.supported,
    required this.isOpen,
    required this.transport,
    this.rawByte,
    this.pin3High,
    this.reason,
    required this.message,
  });

  factory CashDrawerStatusResult.fromAgentJson(Map<String, dynamic> body) {
    final supported = body['supported'] == true;
    final rawByte = (body['rawByte'] as num?)?.toInt();
    final pin3High = body['pin3High'] is bool ? body['pin3High'] as bool : null;
    final drawerOpen =
        body['drawerOpen'] is bool ? body['drawerOpen'] as bool : null;
    final transport = (body['transport'] ?? 'unknown').toString();
    final reason = body['reason']?.toString();
    final message = (body['message']?.toString().trim().isNotEmpty ?? false)
        ? body['message'].toString().trim()
        : (supported
            ? (drawerOpen == true ? 'Drawer is open.' : 'Drawer is closed.')
            : 'Drawer sensor status unavailable.');
    return CashDrawerStatusResult(
      supported: supported && drawerOpen != null,
      isOpen: supported ? drawerOpen : null,
      transport: transport,
      rawByte: rawByte,
      pin3High: pin3High,
      reason: reason,
      message: message,
    );
  }
}

class CashDrawerKickResult {
  final bool success;
  final String message;
  final String? printerName;
  final String? method;

  const CashDrawerKickResult({
    required this.success,
    required this.message,
    this.printerName,
    this.method,
  });
}

class PrinterConfigService extends ChangeNotifier {
  static PrinterConfigService? _instance;
  static PrinterConfigService get instance =>
      _instance ??= PrinterConfigService();

  static const String _keyReceiptName = 'printer_config_receipt_name';
  static const String _keyReceiptUrl = 'printer_config_receipt_url';
  static const String _keyKitchenName = 'printer_config_kitchen_name';
  static const String _keyKitchenUrl = 'printer_config_kitchen_url';
  static const String _keyDrinksName = 'printer_config_drinks_name';
  static const String _keyDrinksUrl = 'printer_config_drinks_url';
  static const String _keyDessertsName = 'printer_config_desserts_name';
  static const String _keyDessertsUrl = 'printer_config_desserts_url';
  static const String _keyPaperSize = 'printer_config_paper_size';
  static const String _keySilentReceipt = 'printer_config_silent_receipt';
  static const String _keySilentKitchen = 'printer_config_silent_kitchen';
  static const String _keySilentDrinks = 'printer_config_silent_drinks';
  static const String _keySilentDesserts = 'printer_config_silent_desserts';
  static const String _keySeparateDrinksKot =
      'printer_config_separate_drinks_kot';
  static const String _keySeparateDessertsKot =
      'printer_config_separate_desserts_kot';
  static const String _keyCombineDrinksAndDessertsKot =
      'printer_config_combine_drinks_desserts_kot';
  static const String _keyDrinksCategoryIds =
      'printer_config_drinks_category_ids';
  static const String _keyDessertsCategoryIds =
      'printer_config_desserts_category_ids';
  static const String _keyAutoKotAccept = 'printer_config_auto_kot_accept';
  static const String _keyAutoKotPos = 'printer_config_auto_kot_pos';
  static const String _keyAlsoPrintKotAtPos =
      'printer_config_also_print_kot_at_pos';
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
  static const String _keyRequireDrawerClose =
      'printer_config_require_drawer_close';
  static const String _keyDrawerCloseCheckMode =
      'printer_config_drawer_close_check_mode';
  static const String _keyDrawerSensorInvert =
      'printer_config_drawer_sensor_invert';
  static const String _keyDrawerPrinterHostOverride =
      'printer_config_drawer_printer_host_override';
  static const String _keyVfdEnabled = 'printer_config_vfd_enabled';
  static const String _keyVfdPort = 'printer_config_vfd_port';
  static const String _keyVfdBaudRate = 'printer_config_vfd_baud_rate';
  static const String _keyVfdProtocol = 'printer_config_vfd_protocol';
  static const String _keyVfdWelcome1 = 'printer_config_vfd_welcome_1';
  static const String _keyVfdWelcome2 = 'printer_config_vfd_welcome_2';
  static const String workflowSettingsCollection = 'settings';
  static const String workflowConfigDocId = 'printer_workflow_config';
  static const Duration _workflowWriteTimeout = Duration(seconds: 15);
  static const Duration _workflowRetryDelay = Duration(seconds: 5);

  SharedPreferences? _prefs;
  bool _isLoaded = false;
  Future<void>? _initFuture;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _workflowSub;
  StreamSubscription<User?>? _workflowAuthSub;
  Timer? _workflowRetryTimer;
  bool _workflowWatching = false;
  bool _workflowAuthBound = false;
  String? _workflowBranchId;
  Map<String, dynamic> _workflowGlobalMap = const {};
  Map<String, Map<String, dynamic>> _workflowBranchOverrides = const {};
  DateTime? _workflowLastSyncedAt;
  String? _workflowLastSyncError;

  String? _receiptPrinterName;
  String? _receiptPrinterUrl;
  String? _kitchenPrinterName;
  String? _kitchenPrinterUrl;
  String? _drinksPrinterName;
  String? _drinksPrinterUrl;
  String? _dessertsPrinterName;
  String? _dessertsPrinterUrl;
  ThermalPaperSize _paperSize = ThermalPaperSize.roll80;
  bool _silentPrintReceipt = false;
  bool _silentPrintKitchen = false;
  bool _silentPrintDrinks = false;
  bool _silentPrintDesserts = false;
  bool _separateDrinksKot = false;
  bool _separateDessertsKot = false;
  bool _combineDrinksAndDessertsKot = true;
  List<String> _drinksCategoryIds = [];
  List<String> _dessertsCategoryIds = [];
  bool _autoPrintKotOnAccept = true;
  bool _autoPrintKotOnPosSubmit = false;
  bool _alsoPrintKotAtPos = false;
  bool _autoPrintReceiptOnPayment = true;
  bool _autoPrintReceiptOnAccept = false;
  bool _autoKickDrawerOnPayment = true;
  bool _autoKickDrawerOnRegister = true;
  int _drawerPin = 0; // 0 = Pin 2 (Standard ESC/POS), 1 = Pin 5
  bool _requireDrawerCloseBeforePayment = false;
  CashDrawerCloseCheckMode _drawerCloseCheckMode =
      CashDrawerCloseCheckMode.auto;
  bool _drawerSensorInvertPolarity = false;
  String? _drawerPrinterHostOverride;
  bool _drawerNeedsClose = false;
  DateTime? _lastDrawerOpenedAt;
  String? _lastDrawerOpenReason;
  bool _vfdEnabled = false;
  String? _vfdPort;
  int _vfdBaudRate = 9600;
  String _vfdProtocol = 'escpos'; // 'escpos' | 'cd5220'
  String _vfdWelcomeLine1 = 'WELCOME';
  String _vfdWelcomeLine2 = 'NEXT CUSTOMER PLEASE';
  List<SerialPortInfo> _serialPorts = [];
  bool _isLoadingSerialPorts = false;
  Timer? _vfdDebounceTimer;
  Timer? _vfdWelcomeResetTimer;
  bool _isShowingPostPaymentHold = false;

  List<Printer> _printers = [];
  bool _isLoadingPrinters = false;

  // QoreHardware Agent Integration (Printers & Physical Peripherals)
  static const String kDefaultAgentUrl = 'http://127.0.0.1:18888';
  bool _isAgentConnected = false;
  bool _agentMultiPageSafe = false;
  bool _agentSliceSafe = false;
  String? _agentVersion;
  List<String> _agentPrinters = [];
  final Map<String, bool> _agentPrinterOnlineStatus = {};
  bool _disposed = false;
  Timer? _agentHealthTimer;
  Future<bool>? _activeAgentCheck;
  int _connectedHealthTicks = 0;
  bool _isRefreshingAgentPrinters = false;

  PrinterConfigService() {
    _instance = this;
  }

  bool get isLoaded => _isLoaded;
  bool get isLoading => _isLoadingPrinters;
  List<Printer> get printers => List.unmodifiable(_printers);
  bool get isAgentConnected => _isAgentConnected;
  bool get isAgentMultiPageSafe => _agentMultiPageSafe;
  bool get isAgentSliceSafe => _agentSliceSafe;
  String? get agentVersion => _agentVersion;
  bool get isAgentLegacy => _isAgentConnected && !_agentMultiPageSafe;
  List<String> get agentPrinters => List.unmodifiable(_agentPrinters);
  String get agentUrl => kDefaultAgentUrl;
  String? get receiptPrinterName => _receiptPrinterName;
  String? get receiptPrinterUrl => _receiptPrinterUrl;
  String? get kitchenPrinterName => _kitchenPrinterName;
  String? get kitchenPrinterUrl => _kitchenPrinterUrl;
  String? get drinksPrinterName => _drinksPrinterName;
  String? get drinksPrinterUrl => _drinksPrinterUrl;
  String? get dessertsPrinterName => _dessertsPrinterName;
  String? get dessertsPrinterUrl => _dessertsPrinterUrl;
  ThermalPaperSize get paperSize => _paperSize;
  bool get silentPrintReceipt => _silentPrintReceipt;
  bool get silentPrintKitchen => _silentPrintKitchen;
  bool get silentPrintDrinks => _silentPrintDrinks;
  bool get silentPrintDesserts => _silentPrintDesserts;
  bool get separateDrinksKot => _separateDrinksKot;
  bool get separateDessertsKot => _separateDessertsKot;
  bool get combineDrinksAndDessertsKot => _combineDrinksAndDessertsKot;
  List<String> get drinksCategoryIds => List.unmodifiable(_drinksCategoryIds);
  List<String> get dessertsCategoryIds =>
      List.unmodifiable(_dessertsCategoryIds);
  bool get autoPrintKotOnAccept => _autoPrintKotOnAccept;
  bool get autoPrintKotOnPosSubmit => _autoPrintKotOnPosSubmit;
  bool get alsoPrintKotAtPos => _alsoPrintKotAtPos;
  bool get autoPrintReceiptOnPayment => _autoPrintReceiptOnPayment;
  bool get autoPrintReceiptOnAccept => _autoPrintReceiptOnAccept;
  bool get autoKickDrawerOnPayment => _autoKickDrawerOnPayment;
  bool get autoKickDrawerOnRegister => _autoKickDrawerOnRegister;
  int get drawerPin => _drawerPin;
  bool get requireDrawerCloseBeforePayment => _requireDrawerCloseBeforePayment;
  CashDrawerCloseCheckMode get drawerCloseCheckMode => _drawerCloseCheckMode;
  bool get drawerSensorInvertPolarity => _drawerSensorInvertPolarity;
  String? get drawerPrinterHostOverride => _drawerPrinterHostOverride;
  bool get drawerNeedsClose => _drawerNeedsClose;
  DateTime? get lastDrawerOpenedAt => _lastDrawerOpenedAt;
  String? get lastDrawerOpenReason => _lastDrawerOpenReason;
  bool get vfdEnabled => _vfdEnabled;
  String? get vfdPort => _vfdPort;
  int get vfdBaudRate => _vfdBaudRate;
  String get vfdProtocol => _vfdProtocol;
  String get vfdWelcomeLine1 => _vfdWelcomeLine1;
  String get vfdWelcomeLine2 => _vfdWelcomeLine2;
  String? get workflowBranchId => _workflowBranchId;
  DateTime? get workflowLastSyncedAt => _workflowLastSyncedAt;
  String? get workflowLastSyncError => _workflowLastSyncError;
  bool get isWorkflowSynced =>
      _workflowLastSyncedAt != null && _workflowLastSyncError == null;
  List<SerialPortInfo> get serialPorts => List.unmodifiable(_serialPorts);
  bool get isLoadingSerialPorts => _isLoadingSerialPorts;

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
        // Kitchen printer(s) handle KOTs separately from the POS bill printer.
        return (_kitchenPrinterName != null &&
                _kitchenPrinterName!.trim().isNotEmpty) ||
            (_kitchenPrinterUrl != null &&
                _kitchenPrinterUrl!.trim().isNotEmpty);
      case PrinterSlot.drinks:
        return (_drinksPrinterName != null &&
                _drinksPrinterName!.trim().isNotEmpty) ||
            (_drinksPrinterUrl != null &&
                _drinksPrinterUrl!.trim().isNotEmpty);
      case PrinterSlot.desserts:
        return (_dessertsPrinterName != null &&
                _dessertsPrinterName!.trim().isNotEmpty) ||
            (_dessertsPrinterUrl != null &&
                _dessertsPrinterUrl!.trim().isNotEmpty);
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
            : null;
      case PrinterSlot.drinks:
        return (_drinksPrinterName != null &&
                _drinksPrinterName!.trim().isNotEmpty)
            ? _drinksPrinterName
            : null;
      case PrinterSlot.desserts:
        return (_dessertsPrinterName != null &&
                _dessertsPrinterName!.trim().isNotEmpty)
            ? _dessertsPrinterName
            : null;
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
            : null;
      case PrinterSlot.drinks:
        return (_drinksPrinterUrl != null &&
                _drinksPrinterUrl!.trim().isNotEmpty)
            ? _drinksPrinterUrl
            : null;
      case PrinterSlot.desserts:
        return (_dessertsPrinterUrl != null &&
                _dessertsPrinterUrl!.trim().isNotEmpty)
            ? _dessertsPrinterUrl
            : null;
    }
  }

  bool isSilentEnabled(PrinterSlot slot) {
    switch (slot) {
      case PrinterSlot.receipt:
        return _silentPrintReceipt;
      case PrinterSlot.kitchen:
        return _silentPrintKitchen;
      case PrinterSlot.drinks:
        return isConfigured(PrinterSlot.drinks)
            ? _silentPrintDrinks
            : _silentPrintKitchen;
      case PrinterSlot.desserts:
        return isConfigured(PrinterSlot.desserts)
            ? _silentPrintDesserts
            : _silentPrintKitchen;
    }
  }

  /// Returns true if both slots point to the exact same configured printer.
  bool isSamePhysicalPrinter(PrinterSlot a, PrinterSlot b) {
    final nameA = getPrinterName(a)?.trim().toLowerCase() ?? '';
    final nameB = getPrinterName(b)?.trim().toLowerCase() ?? '';
    final urlA = getPrinterUrl(a)?.trim().toLowerCase() ?? '';
    final urlB = getPrinterUrl(b)?.trim().toLowerCase() ?? '';
    if (nameA.isNotEmpty && nameA == nameB) return true;
    if (urlA.isNotEmpty && urlA == urlB) return true;
    return false;
  }

  /// Resolves target printer slot(s) for KOT jobs according to role separation:
  /// - Kitchen printer(s): KOTs only
  /// - POS printer: Customer bills only, unless `alsoPrintKotAtPos` is ON
  List<PrinterSlot> resolveKotTargetSlots() {
    final slots = <PrinterSlot>[];
    if (isConfigured(PrinterSlot.kitchen)) {
      slots.add(PrinterSlot.kitchen);
    }
    if (_alsoPrintKotAtPos && isConfigured(PrinterSlot.receipt)) {
      if (!slots.contains(PrinterSlot.kitchen) ||
          !isSamePhysicalPrinter(PrinterSlot.kitchen, PrinterSlot.receipt)) {
        slots.add(PrinterSlot.receipt);
      }
    }
    return slots;
  }

  /// Resolves target printer slot(s) for a specific KOT station:
  /// - `kitchen`: Kitchen printer (+ optional POS copy if `alsoPrintKotAtPos`)
  /// - `drinks` / `desserts`: Dedicated printer if assigned; otherwise falls
  ///   back cleanly to `kitchen` (+ optional POS copy if `alsoPrintKotAtPos`).
  List<PrinterSlot> resolveKotTargetSlotsForStation(KotStation station) {
    if (station == KotStation.kitchen) {
      return resolveKotTargetSlots();
    }
    // Combined Drinks & Desserts ticket routes to Drinks printer (fallback Kitchen).
    final dedicatedSlot =
        station == KotStation.desserts ? PrinterSlot.desserts : PrinterSlot.drinks;
    final slots = <PrinterSlot>[];
    if (isConfigured(dedicatedSlot)) {
      slots.add(dedicatedSlot);
    } else if (station == KotStation.drinksAndDesserts &&
        isConfigured(PrinterSlot.desserts)) {
      slots.add(PrinterSlot.desserts);
    } else if (isConfigured(PrinterSlot.kitchen)) {
      slots.add(PrinterSlot.kitchen);
    }
    if (_alsoPrintKotAtPos && isConfigured(PrinterSlot.receipt)) {
      final alreadyTargetsReceipt = slots.any(
        (s) => isSamePhysicalPrinter(s, PrinterSlot.receipt),
      );
      if (!alreadyTargetsReceipt) {
        slots.add(PrinterSlot.receipt);
      }
    }
    return slots;
  }

  Future<void> initialize() {
    if (_isLoaded) return Future<void>.value();
    final existing = _initFuture;
    if (existing != null) return existing;
    final future = _initializeInternal().whenComplete(() {
      _initFuture = null;
    });
    _initFuture = future;
    return future;
  }

  Future<void> _initializeInternal() async {
    try {
      _prefs = await SharedPreferences.getInstance();
      _receiptPrinterName = _prefs?.getString(_keyReceiptName);
      _receiptPrinterUrl = _prefs?.getString(_keyReceiptUrl);
      _kitchenPrinterName = _prefs?.getString(_keyKitchenName);
      _kitchenPrinterUrl = _prefs?.getString(_keyKitchenUrl);
      _drinksPrinterName = _prefs?.getString(_keyDrinksName);
      _drinksPrinterUrl = _prefs?.getString(_keyDrinksUrl);
      _dessertsPrinterName = _prefs?.getString(_keyDessertsName);
      _dessertsPrinterUrl = _prefs?.getString(_keyDessertsUrl);

      final savedPaper = _prefs?.getString(_keyPaperSize);
      if (savedPaper == 'roll58' || savedPaper == '58mm') {
        _paperSize = ThermalPaperSize.roll58;
      } else {
        _paperSize = ThermalPaperSize.roll80;
      }

      _silentPrintReceipt = _prefs?.getBool(_keySilentReceipt) ?? false;
      _silentPrintKitchen = _prefs?.getBool(_keySilentKitchen) ?? false;
      _silentPrintDrinks = _prefs?.getBool(_keySilentDrinks) ?? false;
      _silentPrintDesserts = _prefs?.getBool(_keySilentDesserts) ?? false;
      _separateDrinksKot = _prefs?.getBool(_keySeparateDrinksKot) ?? false;
      _separateDessertsKot = _prefs?.getBool(_keySeparateDessertsKot) ?? false;
      _combineDrinksAndDessertsKot =
          _prefs?.getBool(_keyCombineDrinksAndDessertsKot) ?? true;
      _drinksCategoryIds =
          List<String>.from(_prefs?.getStringList(_keyDrinksCategoryIds) ?? const []);
      _dessertsCategoryIds =
          List<String>.from(_prefs?.getStringList(_keyDessertsCategoryIds) ?? const []);
      _autoPrintKotOnAccept = _prefs?.getBool(_keyAutoKotAccept) ?? true;
      _autoPrintKotOnPosSubmit = _prefs?.getBool(_keyAutoKotPos) ?? false;
      _alsoPrintKotAtPos = _prefs?.getBool(_keyAlsoPrintKotAtPos) ?? false;
      _autoPrintReceiptOnPayment =
          _prefs?.getBool(_keyAutoReceiptPayment) ?? true;
      _autoPrintReceiptOnAccept =
          _prefs?.getBool(_keyAutoReceiptAccept) ?? false;
      _autoKickDrawerOnPayment =
          _prefs?.getBool(_keyAutoKickDrawerPayment) ?? true;
      _autoKickDrawerOnRegister =
          _prefs?.getBool(_keyAutoKickDrawerRegister) ?? true;
      _drawerPin = _prefs?.getInt(_keyDrawerPin) ?? 0;
      _requireDrawerCloseBeforePayment =
          _prefs?.getBool(_keyRequireDrawerClose) ?? false;
      final savedDrawerMode =
          (_prefs?.getString(_keyDrawerCloseCheckMode) ?? 'auto')
              .trim()
              .toLowerCase();
      _drawerCloseCheckMode = switch (savedDrawerMode) {
        'physical' => CashDrawerCloseCheckMode.physical,
        'software' => CashDrawerCloseCheckMode.software,
        _ => CashDrawerCloseCheckMode.auto,
      };
      _drawerSensorInvertPolarity =
          _prefs?.getBool(_keyDrawerSensorInvert) ?? false;
      final savedHost =
          _prefs?.getString(_keyDrawerPrinterHostOverride)?.trim();
      _drawerPrinterHostOverride =
          (savedHost != null && savedHost.isNotEmpty) ? savedHost : null;
      _vfdEnabled = _prefs?.getBool(_keyVfdEnabled) ?? false;
      _vfdPort = _prefs?.getString(_keyVfdPort);
      _vfdBaudRate = _prefs?.getInt(_keyVfdBaudRate) ?? 9600;
      _vfdProtocol = _prefs?.getString(_keyVfdProtocol) ?? 'escpos';
      _vfdWelcomeLine1 =
          _prefs?.getString(_keyVfdWelcome1) ?? 'WELCOME';
      _vfdWelcomeLine2 =
          _prefs?.getString(_keyVfdWelcome2) ?? 'NEXT CUSTOMER PLEASE';

      _isLoaded = true;
      notifyListeners();
      unawaited(ensureWorkflowSynced());
      unawaited(checkAgentHealth().then((connected) {
        if (_disposed) return;
        if (connected) {
          unawaited(refreshAgentPrinters());
        } else if (!kIsWeb) {
          unawaited(refreshPrinters());
        }
      }));
      _scheduleNextHealthCheck();
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Init error: $e');
      _isLoaded = true;
    }
  }

  /// Schedules adaptive health polling: reconnects quickly (3s) when offline
  /// and polls gently (10s) once connected, never clearing saved settings.
  void _scheduleNextHealthCheck() {
    if (_disposed) return;
    _agentHealthTimer?.cancel();
    final delay = _isAgentConnected
        ? const Duration(seconds: 10)
        : const Duration(seconds: 3);
    _agentHealthTimer = Timer(delay, () async {
      if (_disposed) return;
      await checkAgentHealth();
      _scheduleNextHealthCheck();
    });
  }

  /// Ensures we have a fresh agent connection check before critical print or
  /// cash-drawer operations (e.g. right after page reload or PC wake).
  Future<bool> ensureAgentConnected() async {
    if (_isAgentConnected && _agentPrinters.isNotEmpty) return true;
    final ok = await checkAgentHealth();
    if (ok && _agentPrinters.isEmpty) {
      await refreshAgentPrinters();
    }
    return ok;
  }

  /// Resolves the live Windows printer name matching the saved slot name
  /// (exact -> case-insensitive -> substring). Never wipes the saved setting.
  String? resolveAgentPrinterName(PrinterSlot slot) {
    final saved = getPrinterName(slot)?.trim();
    if (saved == null || saved.isEmpty) return null;
    if (_agentPrinters.isEmpty) return saved;
    for (final p in _agentPrinters) {
      if (p == saved) return p;
    }
    final lower = saved.toLowerCase();
    for (final p in _agentPrinters) {
      if (p.toLowerCase() == lower) return p;
    }
    for (final p in _agentPrinters) {
      if (p.toLowerCase().contains(lower) || lower.contains(p.toLowerCase())) {
        return p;
      }
    }
    return saved;
  }

  @override
  void dispose() {
    _disposed = true;
    _agentHealthTimer?.cancel();
    _vfdDebounceTimer?.cancel();
    _vfdWelcomeResetTimer?.cancel();
    _workflowRetryTimer?.cancel();
    _workflowSub?.cancel();
    _workflowAuthSub?.cancel();
    _workflowWatching = false;
    _workflowAuthBound = false;
    super.dispose();
  }

  // ── Branch-Wide Firestore Sync for Workflow Toggles ──────────────────────
  // Hardware settings (printer names, URLs, COM ports, VFD) stay device-local.
  // Operational toggles sync across the branch via `settings/printer_workflow_config`.

  Map<String, dynamic> _currentWorkflowMap() => <String, dynamic>{
        'autoPrintKotOnAccept': _autoPrintKotOnAccept,
        'autoPrintKotOnPosSubmit': _autoPrintKotOnPosSubmit,
        'alsoPrintKotAtPos': _alsoPrintKotAtPos,
        'autoPrintReceiptOnPayment': _autoPrintReceiptOnPayment,
        'autoPrintReceiptOnAccept': _autoPrintReceiptOnAccept,
        'autoKickDrawerOnPayment': _autoKickDrawerOnPayment,
        'autoKickDrawerOnRegister': _autoKickDrawerOnRegister,
        'requireDrawerCloseBeforePayment': _requireDrawerCloseBeforePayment,
        'separateDrinksKot': _separateDrinksKot,
        'separateDessertsKot': _separateDessertsKot,
        'combineDrinksAndDessertsKot': _combineDrinksAndDessertsKot,
        'drinksCategoryIds': _drinksCategoryIds,
        'dessertsCategoryIds': _dessertsCategoryIds,
      };

  bool _hasAuthUser() {
    try {
      return FirebaseAuth.instance.currentUser != null;
    } catch (_) {
      return false;
    }
  }

  /// Binds which branch's workflow toggles should apply on this terminal.
  /// Pass null or empty string to use Global Default.
  void bindWorkflowBranch(String? branchId) {
    final clean = (branchId ?? '').trim();
    final next = clean.isEmpty ? null : clean;
    if (next == _workflowBranchId) {
      unawaited(ensureWorkflowSynced());
      return;
    }
    _workflowBranchId = next;
    _applyEffectiveWorkflowFromMaps();
    unawaited(ensureWorkflowSynced());
  }

  /// Clears active Firestore workflow listener on sign-out without losing
  /// device-local printer hardware settings.
  void resetWorkflowSyncForLogout() {
    _workflowRetryTimer?.cancel();
    _workflowRetryTimer = null;
    _workflowSub?.cancel();
    _workflowSub = null;
    _workflowWatching = false;
    _workflowBranchId = null;
    _workflowGlobalMap = const {};
    _workflowBranchOverrides = const {};
    _workflowLastSyncedAt = null;
    _workflowLastSyncError = null;
    notifyListeners();
  }

  Future<void> ensureWorkflowSynced() async {
    if (Firebase.apps.isEmpty) return;
    _bindWorkflowAuthListener();
    if (!_hasAuthUser()) return;
    if (_workflowWatching && _workflowSub != null) return;
    _startWorkflowWatching();
  }

  void _bindWorkflowAuthListener() {
    if (_workflowAuthBound) return;
    _workflowAuthBound = true;
    try {
      _workflowAuthSub = FirebaseAuth.instance.authStateChanges().listen((user) {
        if (user == null) {
          resetWorkflowSyncForLogout();
        } else if (!_workflowWatching || _workflowSub == null) {
          _startWorkflowWatching();
        }
      });
    } catch (e) {
      _workflowAuthBound = false;
      debugPrint('⚠️ [PrinterConfigService] Auth listener skipped: $e');
    }
  }

  void _startWorkflowWatching() {
    _workflowRetryTimer?.cancel();
    _workflowRetryTimer = null;
    _workflowSub?.cancel();
    _workflowSub = null;
    _workflowWatching = true;
    try {
      _workflowSub = FirebaseFirestore.instance
          .collection(workflowSettingsCollection)
          .doc(workflowConfigDocId)
          .snapshots()
          .listen(
        (snap) {
          _workflowLastSyncedAt = DateTime.now();
          _workflowLastSyncError = null;
          _ingestWorkflowDoc(snap.data());
        },
        onError: (Object error) {
          debugPrint('⚠️ [PrinterConfigService] Workflow snapshot error: $error');
          _workflowSub?.cancel();
          _workflowSub = null;
          _workflowWatching = false;
          _workflowLastSyncError = error.toString();
          notifyListeners();
          if (_hasAuthUser() && !_disposed) {
            _workflowRetryTimer?.cancel();
            _workflowRetryTimer = Timer(_workflowRetryDelay, () {
              if (!_disposed && _hasAuthUser() && !_workflowWatching) {
                _startWorkflowWatching();
              }
            });
          }
        },
      );
    } catch (e) {
      _workflowSub = null;
      _workflowWatching = false;
      _workflowLastSyncError = e.toString();
      notifyListeners();
    }
  }

  void _ingestWorkflowDoc(Map<String, dynamic>? data) {
    final nextGlobal = data == null ? <String, dynamic>{} : Map<String, dynamic>.from(data);
    nextGlobal.remove('branchOverrides');
    final nextOverrides = <String, Map<String, dynamic>>{};
    final rawOverrides = data?['branchOverrides'];
    if (rawOverrides is Map) {
      rawOverrides.forEach((key, value) {
        final id = key?.toString().trim() ?? '';
        if (id.isNotEmpty && value is Map) {
          nextOverrides[id] = Map<String, dynamic>.from(value);
        }
      });
    }
    _workflowGlobalMap = nextGlobal;
    _workflowBranchOverrides = nextOverrides;
    _applyEffectiveWorkflowFromMaps();
  }

  void _applyEffectiveWorkflowFromMaps() {
    final effective = <String, dynamic>{
      ..._workflowGlobalMap,
      if (_workflowBranchId != null &&
          _workflowBranchOverrides.containsKey(_workflowBranchId))
        ..._workflowBranchOverrides[_workflowBranchId]!,
    };
    if (effective.isEmpty) {
      notifyListeners();
      return;
    }

    bool changed = false;
    bool? readBool(String key) {
      final raw = effective[key];
      if (raw is bool) return raw;
      return null;
    }

    void syncField(String key, bool current, void Function(bool) assign, String prefKey) {
      final remote = readBool(key);
      if (remote != null && remote != current) {
        assign(remote);
        unawaited(_prefs?.setBool(prefKey, remote));
        changed = true;
      }
    }

    syncField('autoPrintKotOnAccept', _autoPrintKotOnAccept,
        (v) => _autoPrintKotOnAccept = v, _keyAutoKotAccept);
    syncField('autoPrintKotOnPosSubmit', _autoPrintKotOnPosSubmit,
        (v) => _autoPrintKotOnPosSubmit = v, _keyAutoKotPos);
    syncField('alsoPrintKotAtPos', _alsoPrintKotAtPos,
        (v) => _alsoPrintKotAtPos = v, _keyAlsoPrintKotAtPos);
    syncField('autoPrintReceiptOnPayment', _autoPrintReceiptOnPayment,
        (v) => _autoPrintReceiptOnPayment = v, _keyAutoReceiptPayment);
    syncField('autoPrintReceiptOnAccept', _autoPrintReceiptOnAccept,
        (v) => _autoPrintReceiptOnAccept = v, _keyAutoReceiptAccept);
    syncField('autoKickDrawerOnPayment', _autoKickDrawerOnPayment,
        (v) => _autoKickDrawerOnPayment = v, _keyAutoKickDrawerPayment);
    syncField('autoKickDrawerOnRegister', _autoKickDrawerOnRegister,
        (v) => _autoKickDrawerOnRegister = v, _keyAutoKickDrawerRegister);
    syncField('requireDrawerCloseBeforePayment', _requireDrawerCloseBeforePayment,
        (v) {
      _requireDrawerCloseBeforePayment = v;
      if (!v) {
        _drawerNeedsClose = false;
        _lastDrawerOpenedAt = null;
        _lastDrawerOpenReason = null;
      }
    }, _keyRequireDrawerClose);
    syncField('separateDrinksKot', _separateDrinksKot,
        (v) => _separateDrinksKot = v, _keySeparateDrinksKot);
    syncField('separateDessertsKot', _separateDessertsKot,
        (v) => _separateDessertsKot = v, _keySeparateDessertsKot);
    syncField('combineDrinksAndDessertsKot', _combineDrinksAndDessertsKot,
        (v) => _combineDrinksAndDessertsKot = v, _keyCombineDrinksAndDessertsKot);

    void syncStringList(
      String key,
      List<String> current,
      void Function(List<String>) assign,
      String prefKey,
    ) {
      final raw = effective[key];
      if (raw is! List) return;
      final next = raw
          .map((e) => e?.toString().trim() ?? '')
          .where((e) => e.isNotEmpty)
          .toList();
      if (!listEquals(next, current)) {
        assign(next);
        unawaited(_prefs?.setStringList(prefKey, next));
        changed = true;
      }
    }

    syncStringList('drinksCategoryIds', _drinksCategoryIds,
        (v) => _drinksCategoryIds = v, _keyDrinksCategoryIds);
    syncStringList('dessertsCategoryIds', _dessertsCategoryIds,
        (v) => _dessertsCategoryIds = v, _keyDessertsCategoryIds);

    if (changed || _workflowLastSyncedAt != null) {
      notifyListeners();
    }
  }

  Future<void> _pushWorkflowToFirestore() async {
    if (Firebase.apps.isEmpty || !_hasAuthUser()) return;
    final payload = _currentWorkflowMap();
    final updatedBy =
        (FirebaseAuth.instance.currentUser?.email ?? 'staff').trim();
    final docRef = FirebaseFirestore.instance
        .collection(workflowSettingsCollection)
        .doc(workflowConfigDocId);
    try {
      if (_workflowBranchId != null && _workflowBranchId!.isNotEmpty) {
        await docRef.set({
          'branchOverrides': {
            _workflowBranchId!: {
              ...payload,
              'updatedAt': Timestamp.now(),
              'updatedBy': updatedBy,
            },
          },
          'updatedAt': FieldValue.serverTimestamp(),
          'updatedBy': updatedBy,
        }, SetOptions(merge: true)).timeout(_workflowWriteTimeout);
        _workflowBranchOverrides = {
          ..._workflowBranchOverrides,
          _workflowBranchId!: payload,
        };
      } else {
        await docRef.set({
          ...payload,
          'updatedAt': FieldValue.serverTimestamp(),
          'updatedBy': updatedBy,
        }, SetOptions(merge: true)).timeout(_workflowWriteTimeout);
        _workflowGlobalMap = payload;
      }
      _workflowLastSyncedAt = DateTime.now();
      _workflowLastSyncError = null;
      notifyListeners();
    } catch (e) {
      _workflowLastSyncError = e.toString();
      debugPrint('⚠️ [PrinterConfigService] Workflow Firestore save failed: $e');
      notifyListeners();
    }
  }

  /// Checks if QorePrint local agent is active on 127.0.0.1:18888.
  /// Coalesces concurrent calls and periodically refreshes printer online status.
  Future<bool> checkAgentHealth() {
    final inflight = _activeAgentCheck;
    if (inflight != null) return inflight;
    final future = _runAgentHealthCheck().whenComplete(() {
      _activeAgentCheck = null;
    });
    _activeAgentCheck = future;
    return future;
  }

  Future<bool> _runAgentHealthCheck() async {
    try {
      final response = await http
          .get(Uri.parse('$kDefaultAgentUrl/health'))
          .timeout(const Duration(seconds: 2));

      if (response.statusCode == 200) {
        bool multiPageSafe = false;
        bool sliceSafe = false;
        String? version;
        try {
          final body = jsonDecode(response.body);
          if (body is Map) {
            multiPageSafe = body['multiPageSafe'] == true;
            sliceSafe = body['sliceSafe'] == true;
            final rawVersion = body['version']?.toString().trim();
            if (rawVersion != null && rawVersion.isNotEmpty) {
              version = rawVersion;
            }
          }
        } catch (_) {}
        final wasDisconnected = !_isAgentConnected;
        final versionChanged = _agentVersion != version;
        _isAgentConnected = true;
        _agentMultiPageSafe = multiPageSafe;
        _agentSliceSafe = sliceSafe;
        _agentVersion = version;
        _connectedHealthTicks++;
        if (wasDisconnected || versionChanged) {
          _connectedHealthTicks = 0;
          notifyListeners();
          unawaited(refreshAgentPrinters());
          unawaited(refreshSerialPorts());
          _scheduleNextHealthCheck();
        } else if (_agentPrinters.isEmpty || _connectedHealthTicks % 3 == 0) {
          unawaited(refreshAgentPrinters());
        }
        return true;
      }
    } catch (_) {
      // Agent is offline or unreachable — keep all saved printer settings intact!
    }

    if (_isAgentConnected) {
      _isAgentConnected = false;
      _agentMultiPageSafe = false;
      _agentSliceSafe = false;
      _agentVersion = null;
      _connectedHealthTicks = 0;
      notifyListeners();
      _scheduleNextHealthCheck();
    }
    return false;
  }

  /// Fetches real Windows printer names from the local agent
  Future<List<String>> refreshAgentPrinters() async {
    if (_isRefreshingAgentPrinters) return _agentPrinters;
    _isRefreshingAgentPrinters = true;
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
                _agentPrinterOnlineStatus[name.toLowerCase()] = isOnline;
              }
            }
          }
        } else {
          for (final name in list) {
            _agentPrinterOnlineStatus[name] = true;
            _agentPrinterOnlineStatus[name.toLowerCase()] = true;
          }
        }

        _isAgentConnected = true;
        notifyListeners();
        return list;
      }
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Agent printers error: $e');
    } finally {
      _isRefreshingAgentPrinters = false;
    }
    return _agentPrinters;
  }

  /// Checks if a printer name is currently connected and ready (case-insensitive)
  bool isPrinterOnline(String? printerName) {
    if (printerName == null || printerName.trim().isEmpty) return false;
    final clean = printerName.trim();
    if (_isAgentConnected) {
      return _agentPrinterOnlineStatus[clean] ??
          _agentPrinterOnlineStatus[clean.toLowerCase()] ??
          false;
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
          .timeout(const Duration(seconds: 30));

      if (response.statusCode != 200) {
        debugPrint(
            '⚠️ [PrinterConfigService] Agent /print returned ${response.statusCode}: ${response.body}');
        return false;
      }
      return true;
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Print via agent failed: $e');
      return false;
    }
  }

  /// Kicks open the cash drawer attached to the receipt thermal printer.
  /// Never gated on paper status or Windows spooler online flags so cashiers
  /// can always open the till even when printer paper runs out.
  Future<bool> kickCashDrawer({
    String? printerName,
    int? pinOverride,
    bool pulseBothPins = false,
    bool markNeedsClose = true,
    String? reason,
  }) async {
    final result = await kickCashDrawerWithRetry(
      printerName: printerName,
      pinOverride: pinOverride,
      pulseBothPins: pulseBothPins,
      markNeedsClose: markNeedsClose,
      reason: reason,
    );
    return result.success;
  }

  /// Kicks the cash drawer and retries with both pins only when the printer
  /// agent was reachable and responded (skips slow duplicate timeout when no
  /// printer is configured or the print agent is unreachable).
  Future<CashDrawerKickResult> kickCashDrawerWithRetry({
    String? printerName,
    int? pinOverride,
    bool pulseBothPins = false,
    bool markNeedsClose = true,
    String? reason,
  }) async {
    if (!_isLoaded) {
      await initialize();
    }
    final result = await kickCashDrawerDetailed(
      printerName: printerName,
      pinOverride: pinOverride,
      pulseBothPins: pulseBothPins,
      markNeedsClose: markNeedsClose,
      reason: reason,
    );
    if (!result.success && !pulseBothPins && _shouldRetryDrawerBothPins(result)) {
      return kickCashDrawerDetailed(
        printerName: printerName,
        pinOverride: pinOverride,
        pulseBothPins: true,
        markNeedsClose: markNeedsClose,
        reason: reason,
      );
    }
    // Transient cold-start timeout / socket hiccup: if agent answers /health, retry once.
    if (!result.success &&
        result.message.toLowerCase().contains('could not reach qorehardware')) {
      final alive = await checkAgentHealth();
      if (alive) {
        return kickCashDrawerDetailed(
          printerName: printerName,
          pinOverride: pinOverride,
          pulseBothPins: pulseBothPins,
          markNeedsClose: markNeedsClose,
          reason: reason,
        );
      }
    }
    return result;
  }

  static bool _shouldRetryDrawerBothPins(CashDrawerKickResult result) {
    final msg = result.message.toLowerCase();
    if (msg.contains('no receipt printer configured')) return false;
    if (msg.contains('could not reach qorehardware')) return false;
    return true;
  }

  /// Opens the cash drawer if [payment] includes a positive cash tender and
  /// `autoKickDrawerOnPayment` is enabled. Returns the kick result when
  /// attempted, or `null` when skipped (non-cash, zero cash, or disabled).
  Future<CashDrawerKickResult?> kickCashDrawerForPayment({
    required bool includesCash,
    required double cashAmount,
    String? printerName,
    Future<void> Function(CashDrawerKickResult result)? onAttempted,
  }) async {
    if (!_isLoaded) {
      await initialize();
    }
    if (!includesCash || cashAmount <= 0.005 || !_autoKickDrawerOnPayment) {
      return null;
    }
    final result = await kickCashDrawerWithRetry(
      printerName: printerName,
      markNeedsClose: true,
      reason: 'cash_payment',
    );
    if (onAttempted != null) {
      await onAttempted(result);
    }
    return result;
  }

  void markDrawerNeedsClose({String? reason}) {
    _drawerNeedsClose = true;
    _lastDrawerOpenedAt = DateTime.now();
    _lastDrawerOpenReason = reason;
    notifyListeners();
  }

  void acknowledgeDrawerClosed() {
    if (!_drawerNeedsClose && _lastDrawerOpenReason == null) return;
    _drawerNeedsClose = false;
    _lastDrawerOpenedAt = null;
    _lastDrawerOpenReason = null;
    notifyListeners();
  }

  Future<CashDrawerKickResult> kickCashDrawerDetailed({
    String? printerName,
    int? pinOverride,
    bool pulseBothPins = false,
    bool markNeedsClose = true,
    String? reason,
  }) async {
    if (!_isLoaded) {
      await initialize();
    }
    if (!_isAgentConnected) {
      await ensureAgentConnected();
    }
    String? target = printerName?.trim();
    if (target == null || target.isEmpty) {
      target = resolveAgentPrinterName(PrinterSlot.receipt)?.trim();
    }
    if ((target == null || target.isEmpty) && _agentPrinters.length == 1) {
      target = _agentPrinters.first.trim();
    }
    final hostOverride = _drawerPrinterHostOverride?.trim();
    if ((target == null || target.isEmpty) &&
        (hostOverride == null || hostOverride.isEmpty)) {
      debugPrint(
          '⚠️ [PrinterConfigService] No receipt printer configured for cash drawer kick');
      return const CashDrawerKickResult(
        success: false,
        message:
            'No Receipt Printer configured. Assign one in Printer Settings to open the drawer.',
      );
    }

    final pin = pinOverride ?? _drawerPin;

    try {
      final response = await http
          .post(
            Uri.parse('$kDefaultAgentUrl/open-cash-drawer'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'printer': target ?? '',
              'pin': pin,
              if (hostOverride != null && hostOverride.isNotEmpty)
                'host': hostOverride,
              if (pulseBothPins) 'pulseBothPins': true,
            }),
          )
          .timeout(const Duration(seconds: 10));

      Map<String, dynamic> body = const {};
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) {
          body = decoded;
        } else if (decoded is Map) {
          body = decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {}

      final ok = response.statusCode == 200 &&
          (body['status']?.toString().toLowerCase() != 'error');
      if (ok) {
        final method = body['method']?.toString();
        if (markNeedsClose) {
          markDrawerNeedsClose(reason: reason ?? 'manual_kick');
        }
        debugPrint(
            '⚡ [PrinterConfigService] Cash drawer kicked on ${target ?? hostOverride} (Pin ${pin == 1 ? 5 : 2}, method=${method ?? 'raw'})');
        return CashDrawerKickResult(
          success: true,
          message: 'Cash drawer opened.',
          printerName: target ?? hostOverride,
          method: method,
        );
      }

      final detail = body['message']?.toString().trim();
      debugPrint(
          '⚠️ [PrinterConfigService] Cash drawer kick failed (${response.statusCode}): $detail');
      return CashDrawerKickResult(
        success: false,
        message: (detail != null && detail.isNotEmpty)
            ? detail
            : 'Printer "${target ?? hostOverride}" rejected drawer pulse (status ${response.statusCode}).',
        printerName: target ?? hostOverride,
      );
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Cash drawer error: $e');
      return CashDrawerKickResult(
        success: false,
        message:
            'Could not reach QoreHardware print agent on $kDefaultAgentUrl. Ensure QoreHardware is running.',
        printerName: target ?? hostOverride,
      );
    }
  }

  /// Queries physical cash drawer open/closed status via QoreHardware v2.2.0
  /// (`POST /cash-drawer-status`). Returns `supported: false` cleanly when
  /// connected via one-way USB spooler, older agent (404), or offline.
  Future<CashDrawerStatusResult> checkCashDrawerStatus({
    String? printerName,
    int timeoutMs = 1200,
  }) async {
    String? target = printerName?.trim();
    if (target == null || target.isEmpty) {
      target = resolveAgentPrinterName(PrinterSlot.receipt)?.trim();
    }
    if ((target == null || target.isEmpty) && _agentPrinters.length == 1) {
      target = _agentPrinters.first.trim();
    }
    final hostOverride = _drawerPrinterHostOverride?.trim();
    if ((target == null || target.isEmpty) &&
        (hostOverride == null || hostOverride.isEmpty)) {
      return const CashDrawerStatusResult(
        supported: false,
        isOpen: null,
        transport: 'none',
        reason: 'missing_printer',
        message: 'No Receipt Printer configured.',
      );
    }

    try {
      final response = await http
          .post(
            Uri.parse('$kDefaultAgentUrl/cash-drawer-status'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'printer': target ?? '',
              if (hostOverride != null && hostOverride.isNotEmpty)
                'host': hostOverride,
              'invertLogic': _drawerSensorInvertPolarity,
              'timeoutMs': timeoutMs,
            }),
          )
          .timeout(const Duration(seconds: 2));

      if (response.statusCode == 404) {
        return const CashDrawerStatusResult(
          supported: false,
          isOpen: null,
          transport: 'legacy_agent',
          reason: 'legacy_agent',
          message:
              'Installed QoreHardware version is older than v2.2.0. Update QoreHardware or use Software Reminder mode.',
        );
      }
      if (response.statusCode != 200) {
        return CashDrawerStatusResult(
          supported: false,
          isOpen: null,
          transport: 'agent_error',
          reason: 'http_${response.statusCode}',
          message:
              'Drawer sensor check returned HTTP ${response.statusCode}. Falling back to Software Reminder.',
        );
      }

      final decoded = jsonDecode(response.body);
      final body = decoded is Map<String, dynamic>
          ? decoded
          : (decoded is Map
              ? decoded.map((k, v) => MapEntry(k.toString(), v))
              : <String, dynamic>{});
      return CashDrawerStatusResult.fromAgentJson(body);
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Drawer status check error: $e');
      return const CashDrawerStatusResult(
        supported: false,
        isOpen: null,
        transport: 'offline',
        reason: 'agent_unreachable',
        message:
            'Could not reach QoreHardware for physical sensor check. Using Software Reminder.',
      );
    }
  }

  Future<void> setCustomPrinterName(PrinterSlot slot, String? name) async {
    _prefs ??= await SharedPreferences.getInstance();
    final trimmed = name?.trim();
    final cleanName = (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    switch (slot) {
      case PrinterSlot.receipt:
        _receiptPrinterName = cleanName;
        _receiptPrinterUrl = null;
        if (cleanName != null) {
          await _prefs?.setString(_keyReceiptName, cleanName);
          await _prefs?.remove(_keyReceiptUrl);
          // Default silent printing ON when user first assigns a printer via
          // QorePrint agent (unless they explicitly toggled it before).
          if (_isAgentConnected && !(_prefs?.containsKey(_keySilentReceipt) ?? false)) {
            _silentPrintReceipt = true;
            await _prefs?.setBool(_keySilentReceipt, true);
          }
        } else {
          await _prefs?.remove(_keyReceiptName);
          await _prefs?.remove(_keyReceiptUrl);
        }
        break;
      case PrinterSlot.kitchen:
        _kitchenPrinterName = cleanName;
        _kitchenPrinterUrl = null;
        if (cleanName != null) {
          await _prefs?.setString(_keyKitchenName, cleanName);
          await _prefs?.remove(_keyKitchenUrl);
          if (_isAgentConnected && !(_prefs?.containsKey(_keySilentKitchen) ?? false)) {
            _silentPrintKitchen = true;
            await _prefs?.setBool(_keySilentKitchen, true);
          }
        } else {
          await _prefs?.remove(_keyKitchenName);
          await _prefs?.remove(_keyKitchenUrl);
        }
        break;
      case PrinterSlot.drinks:
        _drinksPrinterName = cleanName;
        _drinksPrinterUrl = null;
        if (cleanName != null) {
          await _prefs?.setString(_keyDrinksName, cleanName);
          await _prefs?.remove(_keyDrinksUrl);
          if (_isAgentConnected && !(_prefs?.containsKey(_keySilentDrinks) ?? false)) {
            _silentPrintDrinks = true;
            await _prefs?.setBool(_keySilentDrinks, true);
          }
        } else {
          await _prefs?.remove(_keyDrinksName);
          await _prefs?.remove(_keyDrinksUrl);
        }
        break;
      case PrinterSlot.desserts:
        _dessertsPrinterName = cleanName;
        _dessertsPrinterUrl = null;
        if (cleanName != null) {
          await _prefs?.setString(_keyDessertsName, cleanName);
          await _prefs?.remove(_keyDessertsUrl);
          if (_isAgentConnected && !(_prefs?.containsKey(_keySilentDesserts) ?? false)) {
            _silentPrintDesserts = true;
            await _prefs?.setBool(_keySilentDesserts, true);
          }
        } else {
          await _prefs?.remove(_keyDessertsName);
          await _prefs?.remove(_keyDessertsUrl);
        }
        break;
    }
    notifyListeners();
  }

  Future<void> refreshPrinters() async {
    if (_disposed || _isLoadingPrinters) return;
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
      if (!_disposed) {
        notifyListeners();
      }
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
    final targetUrl = getPrinterUrl(slot);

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
      case PrinterSlot.drinks:
        _drinksPrinterName = printer?.name;
        _drinksPrinterUrl = printer?.url;
        if (printer != null) {
          await _prefs?.setString(_keyDrinksName, printer.name);
          await _prefs?.setString(_keyDrinksUrl, printer.url);
        } else {
          await _prefs?.remove(_keyDrinksName);
          await _prefs?.remove(_keyDrinksUrl);
        }
        break;
      case PrinterSlot.desserts:
        _dessertsPrinterName = printer?.name;
        _dessertsPrinterUrl = printer?.url;
        if (printer != null) {
          await _prefs?.setString(_keyDessertsName, printer.name);
          await _prefs?.setString(_keyDessertsUrl, printer.url);
        } else {
          await _prefs?.remove(_keyDessertsName);
          await _prefs?.remove(_keyDessertsUrl);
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
      case PrinterSlot.drinks:
        _silentPrintDrinks = enabled;
        await _prefs?.setBool(_keySilentDrinks, enabled);
        break;
      case PrinterSlot.desserts:
        _silentPrintDesserts = enabled;
        await _prefs?.setBool(_keySilentDesserts, enabled);
        break;
    }
    notifyListeners();
  }

  Future<void> setSeparateDrinksKot(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _separateDrinksKot = value;
    await _prefs?.setBool(_keySeparateDrinksKot, value);
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setSeparateDessertsKot(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _separateDessertsKot = value;
    await _prefs?.setBool(_keySeparateDessertsKot, value);
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setCombineDrinksAndDessertsKot(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _combineDrinksAndDessertsKot = value;
    await _prefs?.setBool(_keyCombineDrinksAndDessertsKot, value);
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setDrinksCategoryIds(List<String> ids) async {
    _prefs ??= await SharedPreferences.getInstance();
    _drinksCategoryIds = ids
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    await _prefs?.setStringList(_keyDrinksCategoryIds, _drinksCategoryIds);
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setDessertsCategoryIds(List<String> ids) async {
    _prefs ??= await SharedPreferences.getInstance();
    _dessertsCategoryIds = ids
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    await _prefs?.setStringList(_keyDessertsCategoryIds, _dessertsCategoryIds);
    notifyListeners();
    await _pushWorkflowToFirestore();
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
    await _pushWorkflowToFirestore();
  }

  Future<void> setAutoPrintKotOnPosSubmit(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoPrintKotOnPosSubmit = value;
    await _prefs?.setBool(_keyAutoKotPos, value);
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setAlsoPrintKotAtPos(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _alsoPrintKotAtPos = value;
    await _prefs?.setBool(_keyAlsoPrintKotAtPos, value);
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setAutoPrintReceiptOnPayment(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoPrintReceiptOnPayment = value;
    await _prefs?.setBool(_keyAutoReceiptPayment, value);
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setAutoPrintReceiptOnAccept(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoPrintReceiptOnAccept = value;
    await _prefs?.setBool(_keyAutoReceiptAccept, value);
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setAutoKickDrawerOnPayment(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoKickDrawerOnPayment = value;
    await _prefs?.setBool(_keyAutoKickDrawerPayment, value);
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setAutoKickDrawerOnRegister(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _autoKickDrawerOnRegister = value;
    await _prefs?.setBool(_keyAutoKickDrawerRegister, value);
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setDrawerPin(int pin) async {
    _prefs ??= await SharedPreferences.getInstance();
    _drawerPin = pin;
    await _prefs?.setInt(_keyDrawerPin, pin);
    notifyListeners();
  }

  Future<void> setRequireDrawerCloseBeforePayment(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _requireDrawerCloseBeforePayment = value;
    await _prefs?.setBool(_keyRequireDrawerClose, value);
    if (!value) {
      _drawerNeedsClose = false;
      _lastDrawerOpenedAt = null;
      _lastDrawerOpenReason = null;
    }
    notifyListeners();
    await _pushWorkflowToFirestore();
  }

  Future<void> setDrawerCloseCheckMode(CashDrawerCloseCheckMode mode) async {
    _prefs ??= await SharedPreferences.getInstance();
    _drawerCloseCheckMode = mode;
    await _prefs?.setString(_keyDrawerCloseCheckMode, mode.name);
    notifyListeners();
  }

  Future<void> setDrawerSensorInvertPolarity(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _drawerSensorInvertPolarity = value;
    await _prefs?.setBool(_keyDrawerSensorInvert, value);
    notifyListeners();
  }

  Future<void> setDrawerPrinterHostOverride(String? host) async {
    _prefs ??= await SharedPreferences.getInstance();
    final clean = host?.trim();
    _drawerPrinterHostOverride =
        (clean != null && clean.isNotEmpty) ? clean : null;
    if (_drawerPrinterHostOverride != null) {
      await _prefs?.setString(
          _keyDrawerPrinterHostOverride, _drawerPrinterHostOverride!);
    } else {
      await _prefs?.remove(_keyDrawerPrinterHostOverride);
    }
    notifyListeners();
  }

  // ── 2-Line VFD Customer Pole Display ────────────────────────────────────

  Future<void> setVfdEnabled(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    _vfdEnabled = value;
    await _prefs?.setBool(_keyVfdEnabled, value);
    notifyListeners();
    if (value) {
      unawaited(showCustomerDisplayWelcome());
    }
  }

  Future<void> setVfdPort(String? port) async {
    _prefs ??= await SharedPreferences.getInstance();
    final clean = port?.trim().toUpperCase();
    _vfdPort = (clean != null && clean.isNotEmpty) ? clean : null;
    if (_vfdPort != null) {
      await _prefs?.setString(_keyVfdPort, _vfdPort!);
    } else {
      await _prefs?.remove(_keyVfdPort);
    }
    notifyListeners();
  }

  Future<void> setVfdBaudRate(int baudRate) async {
    _prefs ??= await SharedPreferences.getInstance();
    _vfdBaudRate = baudRate;
    await _prefs?.setInt(_keyVfdBaudRate, baudRate);
    notifyListeners();
  }

  Future<void> setVfdProtocol(String protocol) async {
    _prefs ??= await SharedPreferences.getInstance();
    _vfdProtocol = protocol == 'cd5220' ? 'cd5220' : 'escpos';
    await _prefs?.setString(_keyVfdProtocol, _vfdProtocol);
    notifyListeners();
  }

  Future<void> setVfdWelcomeLines(String line1, String line2) async {
    _prefs ??= await SharedPreferences.getInstance();
    _vfdWelcomeLine1 = line1.trim();
    _vfdWelcomeLine2 = line2.trim();
    await _prefs?.setString(_keyVfdWelcome1, _vfdWelcomeLine1);
    await _prefs?.setString(_keyVfdWelcome2, _vfdWelcomeLine2);
    notifyListeners();
  }

  Future<List<SerialPortInfo>> refreshSerialPorts() async {
    if (_isLoadingSerialPorts) return _serialPorts;
    _isLoadingSerialPorts = true;
    notifyListeners();
    try {
      final response = await http
          .get(Uri.parse('$kDefaultAgentUrl/serial-ports'))
          .timeout(const Duration(seconds: 4));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final rawPorts = data['ports'] as List<dynamic>? ?? const [];
        final parsed = <SerialPortInfo>[];
        for (final item in rawPorts) {
          if (item is Map) {
            final port = (item['port'] ?? '').toString().trim().toUpperCase();
            final label = (item['label'] ?? port).toString().trim();
            if (port.isNotEmpty) {
              parsed.add(SerialPortInfo(port: port, label: label));
            }
          }
        }
        _serialPorts = parsed;
      }
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Serial ports scan failed: $e');
    } finally {
      _isLoadingSerialPorts = false;
      notifyListeners();
    }
    return _serialPorts;
  }

  /// Formats a 20-column line with left and right-aligned segments
  /// e.g. `formatDisplayRow('TOTAL:', 'QAR 45.00')` -> `'TOTAL:     QAR 45.00'`
  static String formatDisplayRow(String left, String right, {int width = 20}) {
    final cleanLeft = _toAscii(left).trimRight();
    final cleanRight = _toAscii(right).trim();
    if (cleanRight.isEmpty) {
      return cleanLeft.length >= width
          ? cleanLeft.substring(0, width)
          : cleanLeft.padRight(width);
    }
    if (cleanRight.length >= width) {
      return cleanRight.substring(0, width);
    }
    final maxLeft = width - cleanRight.length - 1;
    final clippedLeft = maxLeft <= 0
        ? ''
        : (cleanLeft.length > maxLeft
            ? cleanLeft.substring(0, maxLeft)
            : cleanLeft);
    final spaces = width - clippedLeft.length - cleanRight.length;
    return '$clippedLeft${' ' * (spaces > 0 ? spaces : 0)}$cleanRight';
  }

  static String _toAscii(String input) {
    final buf = StringBuffer();
    for (final r in input.runes) {
      if (r >= 0x20 && r <= 0x7E) {
        buf.writeCharCode(r);
      } else {
        buf.write(' ');
      }
    }
    return buf.toString();
  }

  /// Sends 2 lines to the configured VFD display (debounced for fast POS taps).
  void scheduleCustomerDisplayUpdate({
    required String line1,
    required String line2,
    Duration? resetToWelcomeAfter,
  }) {
    if (!_vfdEnabled || _vfdPort == null || !_isAgentConnected) return;

    _vfdWelcomeResetTimer?.cancel();
    _vfdDebounceTimer?.cancel();
    _isShowingPostPaymentHold = resetToWelcomeAfter != null;
    _vfdDebounceTimer = Timer(const Duration(milliseconds: 60), () {
      unawaited(sendCustomerDisplay(line1: line1, line2: line2));
      if (resetToWelcomeAfter != null) {
        _vfdWelcomeResetTimer = Timer(resetToWelcomeAfter, () {
          _isShowingPostPaymentHold = false;
          unawaited(showCustomerDisplayWelcome());
        });
      }
    });
  }

  void showCustomerDisplayWelcomeIfIdle() {
    if (_isShowingPostPaymentHold) return;
    if (!_vfdEnabled || _vfdPort == null || !_isAgentConnected) return;
    _vfdDebounceTimer?.cancel();
    unawaited(showCustomerDisplayWelcome());
  }

  Future<bool> showCustomerDisplayWelcome() {
    _isShowingPostPaymentHold = false;
    return sendCustomerDisplay(
      line1: _vfdWelcomeLine1.isEmpty ? 'WELCOME' : _vfdWelcomeLine1,
      line2: _vfdWelcomeLine2,
    );
  }

  Future<bool> testCustomerDisplay() {
    return sendCustomerDisplay(
      line1: formatDisplayRow('QORE POS DISPLAY', 'OK'),
      line2: formatDisplayRow('TOTAL:', 'QAR 99.50'),
      force: true,
    );
  }

  Future<bool> sendCustomerDisplay({
    required String line1,
    required String line2,
    bool force = false,
  }) async {
    if (!force && !_vfdEnabled) return false;
    final port = _vfdPort?.trim();
    if (port == null || port.isEmpty) return false;

    try {
      final response = await http
          .post(
            Uri.parse('$kDefaultAgentUrl/customer-display'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'port': port,
              'baudRate': _vfdBaudRate,
              'protocol': _vfdProtocol,
              'line1': _toAscii(line1),
              'line2': _toAscii(line2),
            }),
          )
          .timeout(const Duration(seconds: 3));
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('⚠️ [PrinterConfigService] Customer display write error: $e');
      return false;
    }
  }
}
