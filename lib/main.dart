import 'dart:async';
import 'services/core/firebase_web_config.dart';
import 'services/core/user_scope_service.dart';
export 'services/core/user_scope_service.dart';
import 'package:flutter/material.dart';
import 'core/app_scroll_behavior.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:provider/provider.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:firebase_app_check/firebase_app_check.dart'; // ✅ App Check for security
import 'package:flutter_web_plugins/url_strategy.dart';
// ✅ Replaces deprecated universal_html for sessionStorage access — Safari-safe
import 'services/core/firestore_session_guard.dart' as session_guard;
import 'Screens/core/ConnectionUtils.dart';
import 'utils/app_logger.dart';
import 'Screens/core/MainScreen.dart';
import 'Screens/core/SplashScreen.dart';
import 'Widgets/Authorization.dart';
import 'Widgets/AppErrorDialog.dart';
import 'Widgets/QoreLoadingScreen.dart';
import 'Widgets/RestaurantStatusService.dart';
import 'Widgets/notification.dart';
import 'Widgets/QrServiceRequestNotificationService.dart';
import 'Widgets/FCM_Service.dart';
import 'services/ingredients/ingredient_service.dart';
import 'services/ingredients/recipe_service.dart';
import 'services/inventory/inventory_service.dart';
import 'services/inventory/purchase_order_email_service.dart';
import 'services/inventory/purchase_order_service.dart';
import 'services/inventory/supplier_email_service.dart';
import 'services/inventory/waste_service.dart';
import 'services/inventory/offline_inventory_sync_service.dart';
import 'firebase_options.dart';
import 'Widgets/BranchFilterService.dart'; // ✅ Branch filter for multi-branch users
import 'services/core/dashboard_theme_service.dart'; // ✅ Added for Dashboard Dark/Light Theme
import 'services/pos/pos_service.dart';
import 'services/pos/offline_pos_sync_service.dart';
import 'services/staff/staff_service.dart';
import 'services/staff/offline_attendance_sync_service.dart';
import 'services/ai/ai_cache_service.dart';
import 'services/app/app_update_service.dart'; // ✅ Force cache clear & reload
import 'services/ai/gemini_service.dart';
import 'services/ai/ai_data_fetcher.dart';
import 'services/ai/ai_insights_service.dart';
import 'services/expenses/expense_service.dart'; // ✅ Added
import 'services/inventory/ck_alert_service.dart'; // ✅ CK Alerts
import 'services/staff/attendance_config_service.dart'; // ✅ Attendance Config
import 'services/staff/attendance_auto_absent_service.dart'; // ✅ Auto-Absent Timer
import 'services/staff/payroll_config_service.dart'; // ✅ Payroll Config
import 'services/staff/payroll_service.dart'; // ✅ Payroll Computation
import 'services/staff/leave_management_service.dart'; // ✅ Leave Management
import 'services/core/global_search_service.dart';
import 'services/core/screen_action_service.dart';
import 'services/core/app_notification_service.dart';
import 'services/core/app_feature_service.dart';
import 'services/core/app_config_service.dart';
import 'services/core/industry_context_service.dart';
import 'services/core/critical_modal_service.dart';
import 'services/core/branch_query_snapshot_helper.dart';
import 'services/firestore_index_logger.dart';
import 'services/export/report_export_queue_service.dart';
import 'services/print/printer_config_service.dart'; // ✅ Thermal & KOT Dual-Slot Printer Config
import 'providers/kiosk_mode_provider.dart';
import 'providers/customer_kiosk_provider.dart'; // ✅ Customer Kiosk (isolated)
import 'services/analytics/analytics_cache_service.dart'; // ✅ Global Analytics Cache
import 'theme/app_theme_tokens.dart';
import 'utils/responsive_helper.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
bool firestoreOfflinePersistenceAvailable = true;
const Color _darkNavBar = Color(0xFF1A1A1A);
TextTheme _adminTextTheme(TextTheme base, AppThemeColors colors) {
  final fontBase = base.apply(
    fontFamily: 'Roboto',
    fontFamilyFallback: const ['NotoSansArabic'],
  );
  return fontBase.copyWith(
    displayLarge: fontBase.displayLarge?.copyWith(color: colors.textPrimary),
    displayMedium: fontBase.displayMedium?.copyWith(color: colors.textPrimary),
    displaySmall: fontBase.displaySmall?.copyWith(color: colors.textPrimary),
    headlineLarge: fontBase.headlineLarge?.copyWith(color: colors.textPrimary),
    headlineMedium:
        fontBase.headlineMedium?.copyWith(color: colors.textPrimary),
    headlineSmall: fontBase.headlineSmall?.copyWith(color: colors.textPrimary),
    titleLarge: fontBase.titleLarge?.copyWith(
      color: colors.textPrimary,
      fontWeight: FontWeight.w700,
    ),
    titleMedium: fontBase.titleMedium?.copyWith(
      color: colors.textPrimary,
      fontWeight: FontWeight.w600,
    ),
    titleSmall: fontBase.titleSmall?.copyWith(
      color: colors.textPrimary,
      fontWeight: FontWeight.w600,
    ),
    bodyLarge: fontBase.bodyLarge?.copyWith(color: colors.textPrimary),
    bodyMedium: fontBase.bodyMedium?.copyWith(color: colors.textSecondary),
    bodySmall: fontBase.bodySmall?.copyWith(color: colors.textMuted),
    labelLarge: fontBase.labelLarge?.copyWith(
      color: colors.textPrimary,
      fontWeight: FontWeight.w700,
    ),
    labelMedium: fontBase.labelMedium?.copyWith(color: colors.textSecondary),
    labelSmall: fontBase.labelSmall?.copyWith(color: colors.textMuted),
  );
}

// ---------------------------------------------------------------------------
// ✅ UPDATED TOP-LEVEL BACKGROUND HANDLER
// ---------------------------------------------------------------------------
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  debugPrint("Handling a background message: ${message.messageId}");
  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();
  const AndroidInitializationSettings initializationSettingsAndroid =
      AndroidInitializationSettings('@mipmap/ic_launcher');
  const InitializationSettings initializationSettings = InitializationSettings(
    android: initializationSettingsAndroid,
  );
  await flutterLocalNotificationsPlugin.initialize(initializationSettings);
  const AndroidNotificationChannel channel = AndroidNotificationChannel(
    'high_importance_channel',
    'New Order Notifications',
    description: 'This channel is used for important order notifications.',
    importance: Importance.max,
    playSound: true,
  );
  await flutterLocalNotificationsPlugin
      .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(channel);
  String title = message.data['title'] ??
      message.notification?.title ??
      "New Order Received";
  String body = message.data['body'] ??
      message.notification?.body ??
      "Open app to view details";
  await flutterLocalNotificationsPlugin.show(
    message.hashCode,
    title,
    body,
    NotificationDetails(
      android: AndroidNotificationDetails(
        channel.id,
        channel.name,
        channelDescription: channel.description,
        icon: '@mipmap/ic_launcher',
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
      ),
    ),
  );
}

int getStableId(String id) {
  int hash = 5381;
  for (int i = 0; i < id.length; i++) {
    hash = ((hash << 5) + hash) + id.codeUnitAt(i);
  }
  return hash & 0x7FFFFFFF;
}

bool _isDropdownValueAssertion(Object exception) {
  final message = exception.toString();
  return message
          .contains('There should be exactly one item with [DropdownButton]') ||
      (message.contains('DropdownButton') &&
          message.contains('Either zero or 2 or more'));
}

Future<void> _configureFirestoreOfflinePersistence() async {
  try {
    if (kIsWeb) {
      // 1. Prevent re-configuring settings on hot restart (avoids poisoning
      //    the JS Firestore SDK instance which causes IndexedDB lock errors
      //    and Safari assertion crashes).
      //    Uses firestore_session_guard (package:web / dart:js_interop) instead
      //    of the deprecated universal_html / dart:html sessionStorage APIs.
      if (session_guard.isFirestoreAlreadyConfigured()) {
        debugPrint(
            'ℹ️ [DIAGNOSTIC] Firestore settings already configured in this session, skipping configuration.');
        return;
      }
      // 2. Always disable IndexedDB persistence on the web to prevent Safari/WebKit
      //    IndexedDB lock conflicts and query hangs (especially when running
      //    multiple tabs or on iOS/iPadOS).
      final bool enableWebPersistence = false;
      FirebaseFirestore.instance.settings = Settings(
        persistenceEnabled: enableWebPersistence,
        cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
        ignoreUndefinedProperties: true,
      );
      session_guard.markFirestoreConfigured();
      debugPrint(
          '✅ [DIAGNOSTIC] Firestore web settings applied (persistenceEnabled: $enableWebPersistence)');
      return;
    }
    FirebaseFirestore.instance.settings = const Settings(
      persistenceEnabled: true,
      cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
      ignoreUndefinedProperties: true,
    );
    debugPrint('✅ [DIAGNOSTIC] Firestore offline persistence enabled');
  } catch (e) {
    firestoreOfflinePersistenceAvailable = false;
    debugPrint('⚠️ [DIAGNOSTIC] Firestore offline persistence not enabled: $e');
  }
}

/// Activates Firebase App Check dynamically after Firebase is initialized.
/// Reads the reCAPTCHA site key from Firestore config/app_config so that
/// each client's key is isolated in their own database. App Check is skipped
/// (non-fatal) if no key is present — Firestore Security Rules remain the
/// primary security layer.
Future<void> _activateAppCheckDynamic() async {
  if (!kIsWeb) {
    // Mobile: use standard providers (unchanged)
    try {
      await FirebaseAppCheck.instance.activate(
        androidProvider:
            kDebugMode ? AndroidProvider.debug : AndroidProvider.playIntegrity,
        appleProvider:
            kDebugMode ? AppleProvider.debug : AppleProvider.appAttest,
      );
      debugPrint('✅ [DIAGNOSTIC] Firebase App Check initialized (mobile)');
    } catch (e) {
      debugPrint('⚠️ [DIAGNOSTIC] App Check not configured (mobile): $e');
    }
    return;
  }

  // Web: read reCAPTCHA key dynamically from client's own Firestore database.
  // This means the single compiled build supports 100+ clients, each with
  // their own key stored in their own isolated Firestore project.
  try {
    final doc = await FirebaseFirestore.instance
        .collection('config')
        .doc('app_config')
        .get()
        .timeout(const Duration(seconds: 5));
    final recaptchaKey =
        doc.data()?['recaptchaKey'] as String?;
    if (recaptchaKey != null && recaptchaKey.trim().isNotEmpty) {
      await FirebaseAppCheck.instance.activate(
        webProvider: ReCaptchaV3Provider(recaptchaKey.trim()),
      );
      debugPrint('✅ [DIAGNOSTIC] Firebase App Check initialized (web, dynamic key)');
    } else {
      debugPrint(
        'ℹ️ [DIAGNOSTIC] App Check skipped: no recaptchaKey in config/app_config. '
        'Add one via the onboarding script --recaptcha-key flag to enable it.',
      );
    }
  } catch (e) {
    // Non-fatal — Firestore security rules remain active regardless.
    debugPrint('⚠️ [DIAGNOSTIC] App Check dynamic init skipped: $e');
  }
}

void main() async {
  AppErrorDialog.navigatorKey = navigatorKey;
  if (kIsWeb) {
    usePathUrlStrategy();
  }
  // Wrap entire app in error zone for global error handling
  runZonedGuarded<Future<void>>(
    () async {
      debugPrint('🚀 [DIAGNOSTIC] main() started');
      WidgetsFlutterBinding.ensureInitialized();
      debugPrint('🚀 [DIAGNOSTIC] WidgetsFlutterBinding initialized');

      // ── Dynamic Firebase Initialization ───────────────────────────────────
      // On web: tries to load config from Firebase Hosting /__/firebase/init.json
      // so the same compiled build can serve 100+ client databases with zero
      // credential mixing. Falls back to compiled options for local dev.
      // On mobile: always uses the compiled DefaultFirebaseOptions (unchanged).
      bool isFirebaseMissing;
      try {
        isFirebaseMissing = Firebase.apps.isEmpty;
      } catch (_) {
        // Safari/WebKit throws "undefined is not an object (evaluating 'firebase_core.getApps')"
        // before firebase-app.js is injected; firebase_core_web only catches Chrome's "of undefined".
        isFirebaseMissing = true;
      }
      if (isFirebaseMissing) {
        try {
          final FirebaseOptions? dynamicOptions =
              await fetchHostingFirebaseConfig();
          await Firebase.initializeApp(
            options: dynamicOptions ?? DefaultFirebaseOptions.currentPlatform,
          );
        } catch (configErr) {
          debugPrint('❌ [Firebase] Config load failed: $configErr');
          runApp(
            MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.wifi_off_rounded, size: 48, color: Colors.red),
                        const SizedBox(height: 16),
                        const Text(
                          'Could not load restaurant configuration.',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          configErr.toString(),
                          style: const TextStyle(fontSize: 13, color: Colors.grey),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          return;
        }
      }
      debugPrint('🚀 [DIAGNOSTIC] Firebase initialized');
      await _configureFirestoreOfflinePersistence();
      // ✅ App Check is intentionally NOT awaited before runApp().
      // It performs a Firestore read that can take up to 5 s on slow connections
      // (especially iPad/Safari). Blocking runApp() on this was causing the grey
      // screen delay. App Check is a defence-in-depth layer — Firestore Security
      // Rules are the primary security boundary and remain active regardless.
      // We fire-and-forget AFTER runApp() so the first frame is never blocked.
      debugPrint('🚀 [DIAGNOSTIC] App Check will activate in background (non-blocking).');
      // Initialize Crashlytics & Telemetry for error reporting
      FlutterError.onError = (errorDetails) {
        if (_isDropdownValueAssertion(errorDetails.exception)) {
          debugPrint(
              '⚠️ [DROPDOWN SAFETY] Ignored stale/duplicate dropdown value: ${errorDetails.exceptionAsString()}');
          return;
        }
        if (AppErrorDialog.shouldSuppress(errorDetails.exception)) {
          return;
        }
        FirestoreIndexLogger.logIfMissingIndex(
          errorDetails.exception,
          operation: 'FlutterError',
          stackTrace: errorDetails.stack,
        );
        AppLogger.error(
          'FlutterError: ${errorDetails.exceptionAsString()}',
          error: errorDetails.exception,
          stackTrace: errorDetails.stack,
        );
      };

      PlatformDispatcher.instance.onError = (error, stack) {
        if (_isDropdownValueAssertion(error)) return true;
        if (AppErrorDialog.shouldSuppress(error)) return true;
        FirestoreIndexLogger.logIfMissingIndex(
          error,
          operation: 'PlatformDispatcher',
          stackTrace: stack,
        );
        AppLogger.error(
          'PlatformDispatcher Error: $error',
          error: error,
          stackTrace: stack,
        );
        return true;
      };

      ErrorWidget.builder = (FlutterErrorDetails details) {
        if (_isDropdownValueAssertion(details.exception)) {
          return const SizedBox.shrink();
        }
        AppLogger.error(
          'ErrorWidget: ${details.exceptionAsString()}',
          error: details.exception,
          stackTrace: details.stack,
        );
        return const SizedBox.shrink();
      };
      FirebaseMessaging.onBackgroundMessage(
        _firebaseMessagingBackgroundHandler,
      );
      // ✅ Initialize DashboardThemeService before runApp
      final dashboardThemeService = DashboardThemeService();
      await dashboardThemeService.initialize();
      // ✅ Start listening for force-update signals (web only)
      final appUpdateService = AppUpdateService();
      unawaited(appUpdateService.startListening());
      debugPrint('🚀 [DIAGNOSTIC] AppUpdateService initialized in background');
      // ✅ Register type recipes for Firestore SafeQuerySnapshot (Web RTI compiler tree-shaking workaround)
      BranchQuerySnapshotHelper.registerTypeRecipes();
      debugPrint('🚀 [DIAGNOSTIC] Calling runApp(MyApp())');
      runApp(MyApp(dashboardThemeService: dashboardThemeService));
      debugPrint('🚀 [DIAGNOSTIC] runApp() executed');
      // ✅ Activate App Check in the background AFTER runApp() has been called.
      // This unblocks runApp() from the 5 s Firestore timeout that was causing
      // grey-screen / slow-load issues on iPad and Safari.
      // Web: reads reCAPTCHA key from Firestore config/app_config.
      // Mobile: uses PlayIntegrity / DeviceCheck / debug providers.
      unawaited(_activateAppCheckDynamic().then((_) {
        debugPrint('🔒 [DIAGNOSTIC] Firebase App Check activated (background).');
      }).catchError((Object e) {
        debugPrint('⚠️ [DIAGNOSTIC] App Check background activation failed (non-fatal): $e');
      }));
    },
    (error, stackTrace) {
      if (_isDropdownValueAssertion(error)) {
        debugPrint(
            '⚠️ [DROPDOWN SAFETY] Ignored stale/duplicate dropdown value outside build: $error');
        return;
      }
      if (AppErrorDialog.shouldSuppress(error)) {
        return;
      }
      // Global error handler for async errors
      FirestoreIndexLogger.logIfMissingIndex(
        error,
        operation: 'Unhandled async error',
        stackTrace: stackTrace,
      );
      AppLogger.error(
        'Unhandled async error: $error',
        error: error,
        stackTrace: stackTrace,
      );
    },
  );
}

class MyApp extends StatelessWidget {
  final DashboardThemeService dashboardThemeService;
  const MyApp({super.key, required this.dashboardThemeService});
  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ConnectivityService>(
          create: (_) {
            final service = ConnectivityService();
            service.startMonitoring();
            return service;
          },
        ),
        Provider<AuthService>(create: (_) => AuthService()),
        Provider<IngredientService>(create: (_) => IngredientService()),
        Provider<RecipeService>(create: (_) => RecipeService()),
        Provider<InventoryService>(create: (_) => InventoryService()),
        Provider<PurchaseOrderService>(create: (_) => PurchaseOrderService()),
        Provider<PurchaseOrderEmailService>(
          create: (_) => PurchaseOrderEmailService(),
        ),
        Provider<SupplierEmailService>(create: (_) => SupplierEmailService()),
        Provider<WasteService>(create: (_) => WasteService()),
        ChangeNotifierProvider<ExpenseService>(
          create: (_) => ExpenseService(),
        ),
        ChangeNotifierProvider<UserScopeService>(
          create: (_) => UserScopeService(),
        ),
        ChangeNotifierProvider<AppFeatureService>(
          create: (_) => AppFeatureService(),
        ),
        ChangeNotifierProvider<AppConfigService>(
          create: (_) => AppConfigService(),
        ),
        ChangeNotifierProvider<IndustryContextService>(
          create: (_) => IndustryContextService(),
        ),
        ChangeNotifierProxyProvider2<ConnectivityService, UserScopeService,
            OfflinePosSyncService>(
          lazy: false,
          create: (_) => OfflinePosSyncService(),
          update: (_, connectivity, userScope, service) {
            final syncService = service ?? OfflinePosSyncService();
            if (connectivity.isOnline && userScope.isLoaded) {
              syncService.scheduleReconcile(
                branchIds: userScope.branchIds,
                performedBy: userScope.userIdentifier.isNotEmpty
                    ? userScope.userIdentifier
                    : userScope.userEmail,
              );
            }
            return syncService;
          },
        ),
        ChangeNotifierProxyProvider2<ConnectivityService, UserScopeService,
            OfflineInventorySyncService>(
          lazy: false,
          create: (_) => OfflineInventorySyncService(),
          update: (_, connectivity, userScope, service) {
            final syncService = service ?? OfflineInventorySyncService();
            if (connectivity.isOnline && userScope.isLoaded) {
              syncService.scheduleReconcile(
                branchIds: userScope.branchIds,
                performedBy: userScope.userIdentifier.isNotEmpty
                    ? userScope.userIdentifier
                    : userScope.userEmail,
              );
            }
            return syncService;
          },
        ),
        ChangeNotifierProxyProvider2<ConnectivityService, UserScopeService,
            OfflineAttendanceSyncService>(
          lazy: false,
          create: (_) => OfflineAttendanceSyncService(),
          update: (_, connectivity, userScope, service) {
            final syncService = service ?? OfflineAttendanceSyncService();
            if (connectivity.isOnline && userScope.isLoaded) {
              syncService.scheduleReconcile(
                branchIds: userScope.branchIds,
                performedBy: userScope.userIdentifier.isNotEmpty
                    ? userScope.userIdentifier
                    : userScope.userEmail,
              );
            }
            return syncService;
          },
        ),
        ChangeNotifierProvider<OrderNotificationService>(
          create: (_) => OrderNotificationService(),
        ),
        ChangeNotifierProvider<CriticalModalService>(
          create: (_) => CriticalModalService(),
        ),
        ChangeNotifierProvider<QrServiceRequestNotificationService>(
          create: (_) => QrServiceRequestNotificationService(),
        ),
        ChangeNotifierProvider<AppNotificationService>(
          create: (_) => AppNotificationService(),
        ),
        ChangeNotifierProvider<RestaurantStatusService>(
          create: (_) => RestaurantStatusService(),
        ),
        ChangeNotifierProvider(create: (_) => BadgeCountProvider()),
        ChangeNotifierProxyProvider<UserScopeService, BranchFilterService>(
          create: (_) => BranchFilterService(),
          update: (_, userScope, branchFilter) {
            branchFilter ??= BranchFilterService();
            if (userScope.isLoaded) {
              branchFilter.validateSelection(userScope.branchIds);
              // Automatically load names for all accessible branches
              branchFilter.loadBranchNames(userScope.branchIds);
            }
            return branchFilter;
          },
        ),
        ChangeNotifierProvider<DashboardThemeService>.value(
          value: dashboardThemeService,
        ),
        ChangeNotifierProvider<PosService>(create: (_) => PosService()),
        Provider<StaffService>(create: (_) => StaffService()),
        Provider<LeaveManagementService>(create: (_) => LeaveManagementService()),
        Provider<PayrollService>(create: (_) => PayrollService()),
        ChangeNotifierProvider<AIInsightsService>(
          create: (_) => AIInsightsService(
            geminiService: GeminiService(),
            cacheService: AICacheService(),
            dataFetcher: AIDataFetcher(),
          ),
        ),
        ChangeNotifierProvider<CKAlertService>(create: (_) => CKAlertService()),
        ChangeNotifierProvider<AttendanceConfigService>(
          create: (ctx) => AttendanceConfigService(),
        ),
        ChangeNotifierProvider<PayrollConfigService>(
          create: (ctx) => PayrollConfigService(),
        ),
        // AttendanceAutoAbsentService needs StaffService injected
        // so it can delegate absent-record creation and stale-session
        // force-close to a single source of truth.
        ChangeNotifierProxyProvider<StaffService, AttendanceAutoAbsentService>(
          create: (ctx) => AttendanceAutoAbsentService(
            staffService: ctx.read<StaffService>(),
          ),
          update: (_, staffService, previous) =>
              previous ??
              AttendanceAutoAbsentService(staffService: staffService),
        ),
        ChangeNotifierProvider<GlobalSearchService>(
          create: (_) => GlobalSearchService(),
        ),
        ChangeNotifierProvider<ScreenActionService>(
          create: (_) => ScreenActionService(),
        ),
        ChangeNotifierProvider<ReportExportQueueService>(
          create: (_) => ReportExportQueueService(),
        ),
        ChangeNotifierProvider<KioskModeProvider>(
          create: (_) => KioskModeProvider(),
        ),
        ChangeNotifierProvider<CustomerKioskProvider>(
          create: (_) => CustomerKioskProvider(), // ✅ Customer self-service kiosk
        ),
        ChangeNotifierProvider<AnalyticsCacheService>(
          create: (_) => AnalyticsCacheService(), // ✅ Global Analytics Cache
        ),
        ChangeNotifierProvider<PrinterConfigService>(
          create: (_) {
            final service = PrinterConfigService.instance;
            service.initialize();
            return service;
          },
        ),
      ],
      builder: (context, child) {
        final themeService = context.watch<DashboardThemeService>();
        final primary =
            AppThemeColors.normalizePrimary(themeService.primaryColor);
        final lightColors = AppThemeColors.light(primary);
        final darkColors = AppThemeColors.dark(primary);
        return MaterialApp(
          scrollBehavior: const AppScrollBehavior(),
          themeMode: themeService.isDarkMode ? ThemeMode.dark : ThemeMode.light,
          navigatorKey: navigatorKey,
          scaffoldMessengerKey: reportExportMessengerKey,
          theme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.light,
            primaryColor: primary,
            colorScheme: ColorScheme.fromSeed(
              seedColor: primary,
              brightness: Brightness.light,
            ).copyWith(
              primary: primary,
              onPrimary: lightColors.onPrimary,
              secondary: primary,
              onSecondary: lightColors.onPrimary,
              surface: lightColors.surface,
              onSurface: lightColors.textPrimary,
              outline: lightColors.border,
              outlineVariant: lightColors.border,
            ),
            extensions: [lightColors],
            textTheme: _adminTextTheme(
              ThemeData.light(useMaterial3: true).textTheme,
              lightColors,
            ),
            primaryTextTheme: _adminTextTheme(
              ThemeData.light(useMaterial3: true).primaryTextTheme,
              lightColors,
            ),
            visualDensity: VisualDensity.adaptivePlatformDensity,
            scaffoldBackgroundColor: lightColors.pageBackground,
            cardColor: lightColors.surface,
            cardTheme: CardThemeData(
              color: lightColors.surface,
              surfaceTintColor: Colors.transparent,
              elevation: 2,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            appBarTheme: AppBarTheme(
              backgroundColor: lightColors.surface,
              foregroundColor: lightColors.textPrimary,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              centerTitle: true,
              iconTheme: IconThemeData(color: primary),
              actionsIconTheme: IconThemeData(color: primary),
              toolbarTextStyle: TextStyle(color: lightColors.textPrimary),
              titleTextStyle: TextStyle(
                color: primary,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            bottomNavigationBarTheme: BottomNavigationBarThemeData(
              backgroundColor: lightColors.surface,
              selectedItemColor: primary,
              unselectedItemColor: lightColors.textMuted,
              elevation: 10,
            ),
            tabBarTheme: TabBarThemeData(
              labelColor: primary,
              unselectedLabelColor: lightColors.textMuted,
              indicatorColor: primary,
            ),
            drawerTheme: DrawerThemeData(
              backgroundColor: lightColors.surface,
              surfaceTintColor: Colors.transparent,
            ),
            scrollbarTheme: const ScrollbarThemeData(
              minThumbLength: 48,
              radius: Radius.circular(8),
              interactive: true,
            ),
            dialogTheme: DialogThemeData(
              backgroundColor: lightColors.surface,
              surfaceTintColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            bottomSheetTheme: BottomSheetThemeData(
              backgroundColor: lightColors.surface,
              surfaceTintColor: Colors.transparent,
              modalBackgroundColor: lightColors.surface,
            ),
            popupMenuTheme: PopupMenuThemeData(
              color: lightColors.surface,
              surfaceTintColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: lightColors.border),
              ),
            ),
            menuTheme: MenuThemeData(
              style: MenuStyle(
                backgroundColor: WidgetStateProperty.all(lightColors.surface),
                surfaceTintColor: WidgetStateProperty.all(Colors.transparent),
                side: WidgetStateProperty.all(
                    BorderSide(color: lightColors.border)),
                shape: WidgetStateProperty.all(
                  RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ),
            elevatedButtonTheme: ElevatedButtonThemeData(
              style: ElevatedButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            filledButtonTheme: FilledButtonThemeData(
              style: FilledButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.white,
                disabledForegroundColor: Colors.white.withValues(alpha: 0.65),
                padding:
                    const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            chipTheme: ChipThemeData(
              backgroundColor: lightColors.surface,
              selectedColor: primary,
              secondarySelectedColor: primary,
              disabledColor: lightColors.surfaceSubtle,
              labelStyle: TextStyle(color: lightColors.textPrimary),
              secondaryLabelStyle: const TextStyle(color: Colors.white),
              checkmarkColor: Colors.white,
              side: BorderSide(color: lightColors.border),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            outlinedButtonTheme: OutlinedButtonThemeData(
              style: OutlinedButton.styleFrom(
                foregroundColor: primary,
                side: BorderSide(color: lightColors.borderStrong, width: 1.2),
                padding:
                    const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            textButtonTheme: TextButtonThemeData(
              style: TextButton.styleFrom(foregroundColor: primary),
            ),
            switchTheme: SwitchThemeData(
              thumbColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return lightColors.onPrimary;
                }
                return lightColors.textMuted;
              }),
              trackColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return primary;
                }
                return lightColors.surfaceSubtle;
              }),
              trackOutlineColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return primary;
                }
                return lightColors.border;
              }),
            ),
            inputDecorationTheme: InputDecorationTheme(
              filled: true,
              fillColor: lightColors.surface,
              hintStyle: TextStyle(color: lightColors.textMuted),
              labelStyle: TextStyle(color: lightColors.textSecondary),
              prefixIconColor: lightColors.textMuted,
              suffixIconColor: lightColors.textMuted,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: lightColors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: lightColors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: primary, width: 2),
              ),
            ),
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            scaffoldBackgroundColor: darkColors.pageBackground,
            canvasColor: darkColors.pageBackground,
            primaryColor: primary,
            extensions: [darkColors],
            textTheme: _adminTextTheme(
                ThemeData.dark(useMaterial3: true).textTheme, darkColors),
            primaryTextTheme: _adminTextTheme(
                ThemeData.dark(useMaterial3: true).primaryTextTheme,
                darkColors),
            iconTheme: IconThemeData(color: darkColors.textPrimary),
            colorScheme: ColorScheme.dark(
              primary: primary,
              onPrimary: darkColors.onPrimary,
              secondary: primary,
              onSecondary: darkColors.onPrimary,
              surface: darkColors.surface,
              onSurface: darkColors.textPrimary,
              error: darkColors.danger,
              onError: darkColors.textPrimary,
              outline: darkColors.border,
              outlineVariant: darkColors.border,
            ),
            cardTheme: CardThemeData(
              color: darkColors.surface,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: darkColors.borderStrong, width: 0.5),
              ),
            ),
            appBarTheme: AppBarTheme(
              backgroundColor: _darkNavBar,
              foregroundColor: darkColors.textPrimary,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              centerTitle: true,
              iconTheme: IconThemeData(color: darkColors.textPrimary),
              actionsIconTheme: IconThemeData(color: primary),
              toolbarTextStyle: TextStyle(color: darkColors.textPrimary),
              titleTextStyle: TextStyle(
                color: darkColors.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            bottomNavigationBarTheme: BottomNavigationBarThemeData(
              backgroundColor: _darkNavBar,
              selectedItemColor: primary,
              unselectedItemColor: darkColors.textMuted,
              elevation: 10,
            ),
            drawerTheme: DrawerThemeData(
              backgroundColor: darkColors.surface,
              surfaceTintColor: Colors.transparent,
            ),
            scrollbarTheme: const ScrollbarThemeData(
              minThumbLength: 48,
              radius: Radius.circular(8),
              interactive: true,
            ),
            dialogTheme: DialogThemeData(
              backgroundColor: darkColors.surface,
              surfaceTintColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            bottomSheetTheme: BottomSheetThemeData(
              backgroundColor: darkColors.surface,
              surfaceTintColor: Colors.transparent,
              modalBackgroundColor: darkColors.surface,
            ),
            popupMenuTheme: PopupMenuThemeData(
              color: darkColors.surface,
              surfaceTintColor: Colors.transparent,
              textStyle: TextStyle(color: darkColors.textPrimary),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: darkColors.border),
              ),
            ),
            menuTheme: MenuThemeData(
              style: MenuStyle(
                backgroundColor: WidgetStateProperty.all(darkColors.surface),
                surfaceTintColor: WidgetStateProperty.all(Colors.transparent),
                side: WidgetStateProperty.all(
                    BorderSide(color: darkColors.border)),
                shape: WidgetStateProperty.all(
                  RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ),
            dividerTheme: DividerThemeData(
              color: darkColors.borderStrong,
              thickness: 1,
            ),
            listTileTheme: ListTileThemeData(
              iconColor: darkColors.textPrimary,
              textColor: darkColors.textPrimary,
              selectedColor: darkColors.textPrimary,
              selectedTileColor: primary.withValues(alpha: 0.15),
            ),
            elevatedButtonTheme: ElevatedButtonThemeData(
              style: ElevatedButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
                elevation: 0,
                shadowColor: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
            filledButtonTheme: FilledButtonThemeData(
              style: FilledButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.white,
                disabledForegroundColor: Colors.white.withValues(alpha: 0.65),
                padding:
                    const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
            outlinedButtonTheme: OutlinedButtonThemeData(
              style: OutlinedButton.styleFrom(
                foregroundColor: darkColors.textPrimary,
                backgroundColor: primary.withValues(alpha: 0.08),
                side: BorderSide(color: darkColors.border, width: 1.2),
                padding:
                    const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
            textButtonTheme: TextButtonThemeData(
              style: TextButton.styleFrom(
                foregroundColor: primary,
                padding:
                    const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
            chipTheme: ChipThemeData(
              backgroundColor: darkColors.surface,
              selectedColor: primary,
              secondarySelectedColor: primary,
              disabledColor: darkColors.surface,
              labelStyle: TextStyle(color: darkColors.textPrimary),
              secondaryLabelStyle: const TextStyle(color: Colors.white),
              checkmarkColor: Colors.white,
              side: BorderSide(color: darkColors.border),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            switchTheme: SwitchThemeData(
              thumbColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return darkColors.onPrimary;
                }
                return darkColors.textMuted;
              }),
              trackColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return primary;
                }
                return darkColors.surface;
              }),
              trackOutlineColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return primary;
                }
                return darkColors.border;
              }),
            ),
            checkboxTheme: CheckboxThemeData(
              fillColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return primary;
                }
                return darkColors.surface;
              }),
              checkColor: WidgetStateProperty.all(darkColors.onPrimary),
              side: BorderSide(color: darkColors.border),
            ),
            radioTheme: RadioThemeData(
              fillColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return primary;
                }
                return darkColors.textMuted;
              }),
            ),
            tabBarTheme: TabBarThemeData(
              labelColor: darkColors.textPrimary,
              unselectedLabelColor: darkColors.textMuted,
              indicatorColor: primary,
              dividerColor: darkColors.borderStrong,
            ),
            textSelectionTheme: TextSelectionThemeData(
              cursorColor: darkColors.textPrimary,
              selectionColor: primary.withValues(alpha: 0.25),
              selectionHandleColor: primary,
            ),
            inputDecorationTheme: InputDecorationTheme(
              filled: true,
              fillColor: darkColors.surface,
              hintStyle: TextStyle(color: darkColors.textMuted),
              labelStyle: TextStyle(color: darkColors.textSecondary),
              prefixIconColor: darkColors.textMuted,
              suffixIconColor: darkColors.textMuted,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: darkColors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: darkColors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: primary, width: 2),
              ),
              errorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: darkColors.danger),
              ),
              focusedErrorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: darkColors.danger, width: 2),
              ),
            ),
          ),
          builder: (context, child) {
            final appChild = child ?? const SizedBox.shrink();
            return AppDisplayScaler(
              uiScale: themeService.uiScale,
              textScale: themeService.textScale,
              autoScale: themeService.isAutoDisplayScale,
              child: OfflineBanner(child: appChild),
            );
          },
          home: const SplashScreen(),
          debugShowCheckedModeBanner: false,
        );
      },
    );
  }
}

class ScopeLoader extends StatefulWidget {
  final User user;
  const ScopeLoader({super.key, required this.user});
  @override
  State<ScopeLoader> createState() => _ScopeLoaderState();
}

class _ScopeLoaderState extends State<ScopeLoader> with WidgetsBindingObserver {
  bool _showPermissionBanner = false;
  bool _isPermissionBannerDismissed = false;
  bool _isLoadingScope = false;
  bool _isEnablingNotifications = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadScope();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ScopeLoader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.user.uid != widget.user.uid ||
        oldWidget.user.email != widget.user.email) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadScope();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      AppErrorDialog.suppressTransientErrors(
        duration: const Duration(seconds: 12),
        reason: 'app resume',
      );
      _checkPermissionsStatusOnly();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadScope();
      });
    }
  }

  Future<void> _loadScope() async {
    if (_isLoadingScope) return;
    _isLoadingScope = true;
    final loadingUser = widget.user;
    final scopeService = context.read<UserScopeService>();
    final branchFilterService = context.read<BranchFilterService>();
    final notificationService = context.read<OrderNotificationService>();
    final qrNotificationService =
        context.read<QrServiceRequestNotificationService>();
    final criticalModalService = context.read<CriticalModalService>();
    AppUpdateService().attachCriticalModalService(criticalModalService);
    final appNotificationService = context.read<AppNotificationService>();
    final appFeatureService = context.read<AppFeatureService>();
    final statusService = context.read<RestaurantStatusService>();
    final authService = context.read<AuthService>();
    try {
      final bool isSuccess = await scopeService.loadUserScope(
        loadingUser,
        authService,
      );
      if (!isSuccess || !mounted || loadingUser.uid != widget.user.uid) {
        return;
      }
      try {
        appFeatureService.startListening();
        context.read<AppConfigService>().startListening();
      } catch (e) {
        debugPrint('⚠️ App feature listener initialization skipped: $e');
      }
      final bool featureConfigReady =
          await appFeatureService.waitUntilReadyForUi();
      if (!featureConfigReady) {
        debugPrint(
          '⚠️ Operational listeners paused until feature config is available.',
        );
      }
      if (scopeService.branchIds.isNotEmpty) {
        try {
          String restaurantName = "Branch ${scopeService.branchIds.first}";
          if (scopeService.userEmail.isNotEmpty) {
            restaurantName =
                "Restaurant (${scopeService.userEmail.split('@').first})";
          }
          statusService.initialize(
            scopeService.branchIds.first,
            restaurantName: restaurantName,
          );
        } catch (e) {
          debugPrint('⚠️ Restaurant status initialization skipped: $e');
        }
      }
      if (featureConfigReady) {
        try {
          notificationService.init(
            scopeService,
            navigatorKey,
            featureService: appFeatureService,
            criticalModalService: criticalModalService,
            branchFilterService: branchFilterService,
          );
        } catch (e) {
          debugPrint('⚠️ Order notification initialization skipped: $e');
        }
      }
      if (featureConfigReady) {
        try {
          qrNotificationService.init(
            scopeService,
            navigatorKey,
            featureService: appFeatureService,
            criticalModalService: criticalModalService,
            branchFilterService: branchFilterService,
          );
        } catch (e) {
          debugPrint('⚠️ QR request notification initialization skipped: $e');
        }
      }
      if (featureConfigReady) {
        try {
          appNotificationService.init(
            scopeService,
            featureService: appFeatureService,
            branchFilterService: branchFilterService,
          );
          AppErrorDialog.notificationRecorder = null;
        } catch (e) {
          debugPrint('⚠️ App notification initialization skipped: $e');
        }
      }
      try {
        await FcmService().init(
          scopeService.userIdentifier,
          staffDocumentId: scopeService.staffDocumentId,
        );
      } catch (e) {
        debugPrint('⚠️ FCM initialization skipped: $e');
      }
      // ✅ CRITICAL FIX: Process any pending notification from cold start
      // This handles the case where user tapped notification while app was terminated
      if (featureConfigReady && FcmService.hasPendingNotification) {
        try {
          debugPrint("📬 Processing pending cold-start notification...");
          // Small delay to ensure UI is fully ready
          await Future.delayed(const Duration(milliseconds: 500));
          if (mounted) {
            FcmService.processPendingNotification(
              notificationService,
              scopeService,
            );
          }
        } catch (e) {
          debugPrint('⚠️ Pending notification processing skipped: $e');
        }
      }
      await _requestInitialPermissions();
      debugPrint('🎯 SYSTEM READY: FCM-Only Mode Active');
    } finally {
      _isLoadingScope = false;
    }
  }

  Future<void> _requestInitialPermissions() async {
    if (kIsWeb) {
      try {
        final scopeService = context.read<UserScopeService>();
        final settings = await FcmService().getNotificationSettings();
        if (FcmService.isPermissionAllowed(settings)) {
          await FcmService().requestPermissionAndRegister(
            scopeService.userIdentifier,
            staffDocumentId: scopeService.staffDocumentId,
          );
        }
        if (mounted) {
          setState(() {
            _showPermissionBanner = !FcmService.isPermissionAllowed(settings);
            if (FcmService.isPermissionAllowed(settings)) {
              _isPermissionBannerDismissed = false;
            }
          });
        }
      } catch (e) {
        debugPrint('⚠️ Web notification permission check skipped: $e');
      }
      return;
    }
    PermissionStatus status;
    try {
      status = await Permission.notification.status;
    } catch (e) {
      debugPrint('⚠️ Notification permission status unavailable: $e');
      return;
    }
    if (status.isGranted) {
      if (mounted) setState(() => _showPermissionBanner = false);
      return;
    }
    if (!status.isPermanentlyDenied) {
      try {
        status = await Permission.notification.request();
      } catch (e) {
        debugPrint('⚠️ Notification permission request skipped: $e');
        return;
      }
    }
    if (mounted) {
      setState(() {
        _showPermissionBanner = !status.isGranted;
        if (status.isGranted) {
          _isPermissionBannerDismissed = false; // Reset on fix
        }
      });
    }
  }

  Future<void> _checkPermissionsStatusOnly() async {
    if (kIsWeb) {
      try {
        final settings = await FcmService().getNotificationSettings();
        if (mounted) {
          setState(() {
            _showPermissionBanner = !FcmService.isPermissionAllowed(settings);
            if (FcmService.isPermissionAllowed(settings)) {
              _isPermissionBannerDismissed = false;
            }
          });
        }
      } catch (e) {
        debugPrint('⚠️ Web notification permission status unavailable: $e');
      }
      return;
    }
    PermissionStatus status;
    try {
      status = await Permission.notification.status;
    } catch (e) {
      debugPrint('⚠️ Notification permission status unavailable: $e');
      return;
    }
    if (mounted) {
      setState(() {
        _showPermissionBanner = !status.isGranted;
        if (status.isGranted) {
          _isPermissionBannerDismissed = false; // Reset on fix
        }
      });
    }
  }

  Future<void> _enableNotificationsFromBanner() async {
    if (_isEnablingNotifications) return;
    setState(() => _isEnablingNotifications = true);
    try {
      if (kIsWeb) {
        final scopeService = context.read<UserScopeService>();
        final settings = await FcmService().requestPermissionAndRegister(
          scopeService.userIdentifier,
          staffDocumentId: scopeService.staffDocumentId,
        );
        final allowed = FcmService.isPermissionAllowed(settings);
        if (!mounted) return;
        setState(() {
          _showPermissionBanner = !allowed;
          if (allowed) _isPermissionBannerDismissed = false;
        });
        if (allowed) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            const SnackBar(
              content: Text('Browser notifications enabled for this device.'),
              backgroundColor: Colors.green,
            ),
          );
        } else {
          await AppErrorDialog.show(
            context,
            'Browser notifications are still blocked. Click the lock icon in the address bar, allow notifications for this site, then reload the app.',
            title: 'Notifications Blocked',
          );
        }
        return;
      }
      var status = await Permission.notification.request();
      if (status.isPermanentlyDenied) {
        await openAppSettings();
        status = await Permission.notification.status;
      }
      if (!mounted) return;
      setState(() {
        _showPermissionBanner = !status.isGranted;
        if (status.isGranted) _isPermissionBannerDismissed = false;
      });
    } catch (e) {
      if (mounted) {
        await AppErrorDialog.show(
          context,
          e,
          title: 'Notification Setup Failed',
        );
      }
    } finally {
      if (mounted) setState(() => _isEnablingNotifications = false);
    }
  }

  Widget _buildPermissionBanner() {
    final colors = context.appColors;
    final accent = colors.warning;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          bottom: BorderSide(color: colors.border, width: 1),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: accent.withValues(alpha: 0.2)),
            ),
            child: Icon(
              Icons.notifications_active_rounded,
              color: accent,
              size: 16,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              "Notifications are required to receive orders.",
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.25,
                color: colors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: _isEnablingNotifications
                ? null
                : _enableNotificationsFromBanner,
            style: TextButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: Colors.white,
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              visualDensity: VisualDensity.compact,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: _isEnablingNotifications
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text(
                    "Enable",
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
          ),
          IconButton(
            onPressed: () {
              setState(() {
                _isPermissionBannerDismissed = true;
              });
            },
            icon: Icon(Icons.close_rounded, size: 18, color: colors.textMuted),
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            tooltip: 'Dismiss',
          ),
        ],
      ),
    );
  }

  Widget _buildScopeLoadError(UserScopeService scopeService) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final title = scopeService.isCacheRecoveryScopeError
        ? 'Workspace Cache Needs Refresh'
        : 'Workspace Could Not Load';
    final message = scopeService.errorMessage.isNotEmpty
        ? scopeService.errorMessage
        : 'Workspace data could not be loaded right now. Please try again.';
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: colors.outlineVariant),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 24,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        color: colors.errorContainer,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Icon(
                        scopeService.isCacheRecoveryScopeError
                            ? Icons.refresh_rounded
                            : Icons.wifi_off_rounded,
                        color: colors.onErrorContainer,
                        size: 34,
                      ),
                    ),
                    const SizedBox(height: 22),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        FilledButton.icon(
                          onPressed: _isLoadingScope
                              ? null
                              : () {
                                  scopeService.clearLoadError();
                                  _loadScope();
                                },
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Retry'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () =>
                              AppUpdateService().reloadForWorkspaceRecovery(),
                          icon: const Icon(Icons.restart_alt_rounded),
                          label: const Text('Reload app'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => context.read<AuthService>().signOut(),
                          icon: const Icon(Icons.logout_rounded),
                          label: const Text('Sign out'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scopeService = context.watch<UserScopeService>();
    // ✅ FIX: Handle missing account cleanly without infinite logout loops
    if (scopeService.isAccountMissing) {
      final message = scopeService.errorMessage.isNotEmpty
          ? scopeService.errorMessage
          : 'Account Record Missing. Please contact Admin.';
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.account_circle_outlined,
                      size: 72, color: Theme.of(context).colorScheme.error),
                  const SizedBox(height: 24),
                  Text(
                    'Staff Profile Needs Setup',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: () => context.read<AuthService>().signOut(),
                    icon: const Icon(Icons.logout),
                    label: const Text('Sign out'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    if (!scopeService.isLoaded) {
      if (scopeService.errorMessage.isNotEmpty) {
        return _buildScopeLoadError(scopeService);
      }
      return const QoreLoadingScreen(
        title: 'Qore Admin',
        message: 'Preparing your workspace',
        status: 'Verifying credentials',
      );
    }
    return Scaffold(
      body: Column(
        children: [
          if (_showPermissionBanner && !_isPermissionBannerDismissed)
            SafeArea(bottom: false, child: _buildPermissionBanner()),
          const Expanded(child: HomeScreen()),
        ],
      ),
    );
  }
}

