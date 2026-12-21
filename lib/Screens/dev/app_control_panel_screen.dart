import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../main.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/industry_context_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';
import '../../Models/industry_model.dart';
import '../../Widgets/industry_picker_widget.dart';

class AppControlPanelScreen extends StatefulWidget {
  const AppControlPanelScreen({super.key});

  @override
  State<AppControlPanelScreen> createState() => _AppControlPanelScreenState();
}

class _AppControlPanelScreenState extends State<AppControlPanelScreen> {
  // ─── SaaS Central Registry View State ───
  DocumentSnapshot? _selectedClient;
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();

  // ─── Onboarding Wizard State (4-step) ───
  final _formKey    = GlobalKey<FormState>();
  final _step1Key   = GlobalKey<FormState>();
  final _step2Key   = GlobalKey<FormState>();

  // Step 0 — Firebase Project
  String _accountMode            = 'same_account'; // same_account | editor_added | json_key
  List<Map<String,String>> _firebaseProjectsList = [];
  bool   _loadingProjects        = false;
  String _selectedDropdownProjectId = '';
  String _serviceAccountJsonText = '';
  bool   _projectAccessVerified  = false;
  bool   _verifyingAccess        = false;
  String _accessVerifyError      = '';

  // Step 1 — Business info
  final _projectIdController    = TextEditingController();
  final _businessNameController = TextEditingController();
  final _adminNameController    = TextEditingController();
  final _adminEmailController   = TextEditingController();
  final _adminPhoneController   = TextEditingController();
  final _branchNameController   = TextEditingController(text: 'Main Branch');
  final _branchCityController   = TextEditingController(text: 'Doha');
  final _clientAddressController= TextEditingController();
  final _clientWebsiteController= TextEditingController();
  String _branchCountry         = 'QA';

  // Step 2 — Plan & subscription
  final _recaptchaController  = TextEditingController();
  String _selectedTier        = 'elite';
  int    _selectedDurationDays= 365;
  String _selectedCurrency    = 'QAR';
  IndustryType _selectedIndustry = IndustryType.food;
  bool   _enableRiders        = true;

  // Step 3 — Review & Provision
  int  _wizardStep        = 0;
  bool _isProvisioning    = false;
  int  _provisioningStepIndex = 0; // 0..5  (which step we're on)
  Map<String, dynamic>? _provisioningResult;
  String _provisioningError = '';
  StateSetter? _modalSetState;

  void _updateState(VoidCallback fn) {
    if (mounted) {
      setState(fn);
    }
    if (_modalSetState != null) {
      _modalSetState!(fn);
    }
  }

  // Pagination for Dev Dashboard
  int _clientLimit = 50;

  // ─── Local Single-Client View State (Original Panel) ───
  final Set<String> _busyKeys = {};
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> _auditDocs = [];
  String _selectedPanel = 'features';
  String _auditActionFilter = 'all';
  String _auditModuleFilter = 'all';
  DocumentSnapshot<Map<String, dynamic>>? _lastAuditDoc;
  bool _auditLoading = false;
  bool _auditEndReached = false;

  bool _isBusy(String key) => _busyKeys.contains(key);

  @override
  void dispose() {
    _searchController.dispose();
    _projectIdController.dispose();
    _businessNameController.dispose();
    _adminNameController.dispose();
    _adminEmailController.dispose();
    _adminPhoneController.dispose();
    _recaptchaController.dispose();
    _clientWebsiteController.dispose();
    _clientAddressController.dispose();
    _branchNameController.dispose();
    _branchCityController.dispose();
    super.dispose();
  }

  // ─── SaaS Registry Cloud Call Actions ───

  // ─── Wizard helpers ────────────────────────────────────────────────────────

  String get _effectiveProjectId {
    if (_accountMode == 'same_account' && _selectedDropdownProjectId.trim().isNotEmpty) {
      return _selectedDropdownProjectId.trim().toLowerCase();
    }
    return _projectIdController.text.trim().toLowerCase();
  }

  Future<void> _loadFirebaseProjects() async {
    if (_loadingProjects) return;
    _updateState(() { _loadingProjects = true; _firebaseProjectsList = []; });
    try {
      final fn = FirebaseFunctions.instanceFor(region: 'us-central1');
      final result = await fn
          .httpsCallable('listFirebaseProjects',
              options: HttpsCallableOptions(timeout: const Duration(seconds: 30)))
          .call();
      final data = Map<String, dynamic>.from(result.data as Map);
      final projects = (data['projects'] as List? ?? [])
          .map((p) => {
                'projectId':   p['projectId']?.toString() ?? '',
                'displayName': p['displayName']?.toString() ?? '',
              })
          .where((p) => p['projectId']!.isNotEmpty)
          .toList();
      _updateState(() { _firebaseProjectsList = projects; });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: const Text('Could not load projects. Please try again.'), backgroundColor: Colors.red.shade700),
        );
      }
    } finally {
      _updateState(() => _loadingProjects = false);
    }
  }

  Future<void> _verifyProjectAccess() async {
    final pid = _effectiveProjectId;
    if (pid.isEmpty) {
      _updateState(() => _accessVerifyError = 'Please select or enter a project ID first.');
      return;
    }
    if (_accountMode == 'json_key' && _serviceAccountJsonText.trim().isEmpty) {
      _updateState(() => _accessVerifyError = 'Please paste a service account JSON first.');
      return;
    }
    _updateState(() { _verifyingAccess = true; _projectAccessVerified = false; _accessVerifyError = ''; });
    try {
      final fn = FirebaseFunctions.instanceFor(region: 'us-central1');
      final payload = <String, dynamic>{
        'projectId':   pid,
        'accountMode': _accountMode,
      };
      if (_accountMode == 'json_key') payload['serviceAccountJson'] = _serviceAccountJsonText.trim();
      await fn
          .httpsCallable('validateProjectAccess',
              options: HttpsCallableOptions(timeout: const Duration(seconds: 25)))
          .call(payload);
      _updateState(() { _projectAccessVerified = true; _accessVerifyError = ''; });
    } on FirebaseFunctionsException catch (e) {
      _updateState(() { _projectAccessVerified = false; _accessVerifyError = e.message ?? 'Access verification failed.'; });
    } catch (e) {
      debugPrint('verifyProjectAccess error: $e');
      _updateState(() { _projectAccessVerified = false; _accessVerifyError = 'Access verification failed. Please check permissions and retry.'; });
    } finally {
      _updateState(() => _verifyingAccess = false);
    }
  }

  Future<void> _startProvisioning() async {
    final pid = _effectiveProjectId;
    if (pid.isEmpty) return;

    _updateState(() {
      _isProvisioning = true;
      _provisioningStepIndex = 0;
      _provisioningResult = null;
      _provisioningError = '';
    });

    try {
      final fn = FirebaseFunctions.instanceFor(region: 'us-central1');
      final payload = <String, dynamic>{
        'projectId':        pid,
        'accountMode':      _accountMode,
        'businessName':     _businessNameController.text.trim(),
        'adminEmail':       _adminEmailController.text.trim().toLowerCase(),
        'adminName':        _adminNameController.text.trim(),
        'adminPhone':       _adminPhoneController.text.trim(),
        'branchName':       _branchNameController.text.trim(),
        'branchCity':       _branchCityController.text.trim(),
        'branchCountry':    _branchCountry,
        'currency':         _selectedCurrency,
        'tier':             _selectedTier,
        'industry':         _selectedIndustry.id,
        'enableRiders':     _enableRiders,
        'subscriptionDays': _selectedDurationDays,
        'recaptchaKey':     _recaptchaController.text.trim(),
      };
      if (_accountMode == 'json_key') {
        // Try parsing to avoid sending invalid JSON string
        try {
          // The backend expects an object, not a string. But let's send it as parsed JSON if we can,
          // or just pass the string. The backend does `typeof serviceAccountJson !== 'object'`.
          // So we MUST send a parsed Map.
          payload['serviceAccountJson'] = jsonDecode(_serviceAccountJsonText.trim());
        } catch (e) {
          throw Exception('Invalid Service Account JSON format. Please ensure it is valid JSON.');
        }
      }

      // Simulate step progress while waiting
      final steps = [
        'Validating inputs',
        'Checking for duplicates',
        'Connecting to Firebase project',
        'Seeding Firestore collections',
        'Creating admin auth user',
        'Registering in client registry',
      ];
      var stepIdx = 0;
      final stepTimer = Stream.periodic(const Duration(seconds: 3), (i) => i);
      final sub = stepTimer.listen((_) {
        if (mounted && stepIdx < steps.length - 1) {
          stepIdx++;
          _updateState(() => _provisioningStepIndex = stepIdx);
        }
      });

      final result = await fn
          .httpsCallable('provisionClientInApp',
              options: HttpsCallableOptions(timeout: const Duration(minutes: 5)))
          .call(payload);

      sub.cancel();

      _updateState(() {
        _isProvisioning = false;
        _provisioningStepIndex = steps.length - 1;
        _provisioningResult = Map<String, dynamic>.from(result.data as Map);
      });
    } on FirebaseFunctionsException catch (e) {
      _updateState(() {
        _isProvisioning = false;
        _provisioningError = e.message ?? 'Provisioning failed. Check Cloud Function logs.';
      });
    } catch (e) {
      debugPrint('provisionClientInApp error: $e');
      _updateState(() {
        _isProvisioning = false;
        _provisioningError = 'Provisioning failed. Please verify inputs and try again.';
      });
    }
  }

  Future<void> _pushSubscriptionUpdate(
    String clientId,
    String projectId,
    String tier,
    String industry,
    DateTime expiryDate,
    String status,
    Map<String, dynamic> overrides,
  ) async {
    final colors = context.appColors;
    final nav = Navigator.of(context, rootNavigator: true);
    final scaffoldMsg = ScaffoldMessenger.of(context);
    
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => Center(
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: colors.surfaceRaised,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: colors.primary),
              const SizedBox(height: 16),
              Text(
                'Syncing settings to client...',
                style: TextStyle(color: colors.textPrimary, decoration: TextDecoration.none, fontSize: 16),
              ),
            ],
          ),
        ),
      ),
    );

    try {
      final functions = FirebaseFunctions.instanceFor(region: 'us-central1');
      await functions
          .httpsCallable(
            'updateClientSubscription',
            options: HttpsCallableOptions(
              timeout: const Duration(minutes: 3),
            ),
          )
          .call({
        'projectId': projectId,
        'clientId': clientId,
        'tier': tier,
        'industry': industry,
        'subscriptionExpiresMs': expiryDate.millisecondsSinceEpoch,
        'status': status,
        'customFeatureMap': overrides.isNotEmpty ? overrides : null,
      });

      nav.pop();
      if (mounted) {
        scaffoldMsg.showSnackBar(
          const SnackBar(content: Text('Subscription successfully updated & database synced.')),
        );
      }
    } catch (e) {
      nav.pop();
      if (mounted) {
        showAppErrorDialog(context, e, title: 'Sync Error');
      }
    }
  }

  Future<void> _uploadCertificateJson(String clientId, String projectId) async {
    final textController = TextEditingController();
    final colors = context.appColors;

    final upload = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surfaceRaised,
        title: Text('Upload Service Account JSON (Option B)', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Paste the raw service account JSON file content to connect directly to self-hosted or isolated client databases.',
              style: TextStyle(color: colors.textSecondary),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: textController,
              maxLines: 8,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                hintText: '{\n  "type": "service_account",\n  "project_id": ...\n}',
                hintStyle: TextStyle(color: colors.textMuted),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              if (textController.text.trim().isEmpty) return;
              Navigator.pop(dialogContext, true);
            },
            child: const Text('Save Certificate'),
          ),
        ],
      ),
    );

    if (upload == true) {
      try {
        final jsonContent = textController.text.trim();
        json.decode(jsonContent); // Validate JSON format client-side first

        // Call the secure Cloud Function instead of writing directly to Firestore
        final functions = FirebaseFunctions.instanceFor(region: 'us-central1');
        await functions
            .httpsCallable(
              'uploadServiceAccountKey',
              options: HttpsCallableOptions(
                timeout: const Duration(minutes: 2),
              ),
            )
            .call({
          'clientId': clientId,
          'projectId': projectId,
          'keyJson': jsonContent,
        });

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Service account JSON certificate stored securely in Secret Manager.')),
          );
        }
      } catch (e) {
        debugPrint('uploadServiceAccountKey error: $e');
        if (mounted) {
          showAppErrorDialog(context, Exception('Upload failed. Please verify the JSON certificate and try again.'), title: 'Upload Failed');
        }
      }
    }
  }

  // ─── Local Client Real-time Actions (Original Local panel) ───

  Future<void> _toggleFeature({
    required AppFeatureService service,
    required AppFeatureModule module,
    required bool value,
    String? subFeature,
  }) async {
    final startingRevision = service.revision;
    final isMaster = subFeature == null;
    if (isMaster && value == false) {
      final confirmed = await _confirmMasterDisable(module);
      if (confirmed != true) return;
    }
    if (service.revision != startingRevision) {
      await _showConfigChangedNotice();
      return;
    }

    final busyKey = '${module.key}:${subFeature ?? 'enabled'}';
    setState(() => _busyKeys.add(busyKey));
    try {
      await service.updateFeature(
        module: module.key,
        subFeature: subFeature,
        enabled: value,
      );
    } catch (e) {
      if (mounted) {
        await showAppErrorDialog(context, e, title: 'Notice');
      }
    } finally {
      if (mounted) {
        setState(() => _busyKeys.remove(busyKey));
      }
    }
  }

  Future<bool?> _confirmMasterDisable(AppFeatureModule module) {
    final colors = context.appColors;
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surfaceRaised,
        title: Text(
          'Disable ${module.label}?',
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          'This will hide ${module.label} for all non-dev users immediately. '
          'Existing orders, stock, payroll, reports, and other data will remain untouched.',
          style: TextStyle(color: colors.textSecondary, height: 1.35),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep Enabled'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.danger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Disable Module'),
          ),
        ],
      ),
    );
  }

  Future<void> _applyPreset(
      AppFeatureService service, String presetName) async {
    final startingRevision = service.revision;
    final changes = service.previewPreset(presetName);
    final confirmed = await _showPresetPreview(presetName, changes);
    if (confirmed != true) return;
    if (service.revision != startingRevision) {
      await _showConfigChangedNotice();
      return;
    }

    final busyKey = 'preset:$presetName';
    setState(() => _busyKeys.add(busyKey));
    try {
      await service.applyPreset(presetName);
    } catch (e) {
      if (mounted) {
        await showAppErrorDialog(context, e, title: 'Notice');
      }
    } finally {
      if (mounted) {
        setState(() => _busyKeys.remove(busyKey));
      }
    }
  }

  Future<void> _saveCustomTier(AppFeatureService service) async {
    final startingRevision = service.revision;
    final result = await _showCustomTierDialog(service);
    if (result == null) return;
    if (service.revision != startingRevision) {
      await _showConfigChangedNotice();
      return;
    }
    const busyKey = 'custom-tier-save';
    setState(() => _busyKeys.add(busyKey));
    try {
      await service.saveCustomTier(
        name: result.$1,
        description: result.$2,
      );
    } catch (e) {
      if (mounted) {
        await showAppErrorDialog(context, e, title: 'Notice');
      }
    } finally {
      if (mounted) setState(() => _busyKeys.remove(busyKey));
    }
  }

  Future<void> _editTierTemplate(
    AppFeatureService service,
    String presetName,
  ) async {
    final startingRevision = service.revision;
    final draft = await _showTierTemplateDialog(service, presetName);
    if (draft == null) return;
    if (service.revision != startingRevision) {
      await _showConfigChangedNotice();
      return;
    }
    final changes = AppFeatureService.diffFeatureMaps(
      service.effectivePreset(presetName),
      draft,
    );
    final isActive = service.activeTier == presetName;
    final confirmed = await _showTemplatePreview(
      title: 'Save ${_tierLabel(presetName)} template?',
      body: isActive
          ? 'This tier is currently active. Saving this template will update live app access immediately.'
          : 'This updates the reusable template. It will affect the app the next time this tier is applied.',
      changes: changes,
      confirmLabel: 'Save Template',
      emptyMessage: 'This template already matches your draft.',
    );
    if (confirmed != true) return;

    final busyKey = 'template-save:$presetName';
    setState(() => _busyKeys.add(busyKey));
    try {
      await service.saveTierTemplate(
        presetName: presetName,
        template: draft,
      );
    } catch (e) {
      if (mounted) {
        await showAppErrorDialog(context, e, title: 'Notice');
      }
    } finally {
      if (mounted) setState(() => _busyKeys.remove(busyKey));
    }
  }

  Future<void> _resetTierTemplate(
    AppFeatureService service,
    String presetName,
  ) async {
    final startingRevision = service.revision;
    final changes = AppFeatureService.diffFeatureMaps(
      service.effectivePreset(presetName),
      AppFeatureService.factoryPreset(presetName),
    );
    final isActive = service.activeTier == presetName;
    final confirmed = await _showTemplatePreview(
      title: 'Reset ${_tierLabel(presetName)} template?',
      body: isActive
          ? 'This tier is currently active. Resetting it will restore factory defaults and update live app access immediately.'
          : 'This removes the saved template override and restores the factory default for future use.',
      changes: changes,
      confirmLabel: 'Reset to Factory',
      emptyMessage: service.isTierTemplateCustomized(presetName)
          ? 'Only template metadata will be reset.'
          : 'This template is already using the factory default.',
      danger: true,
    );
    if (confirmed != true) return;
    if (service.revision != startingRevision) {
      await _showConfigChangedNotice();
      return;
    }

    final busyKey = 'template-reset:$presetName';
    setState(() => _busyKeys.add(busyKey));
    try {
      await service.resetTierTemplate(presetName);
    } catch (e) {
      if (mounted) {
        await showAppErrorDialog(context, e, title: 'Notice');
      }
    } finally {
      if (mounted) setState(() => _busyKeys.remove(busyKey));
    }
  }

  Future<void> _loadAuditLogs({bool reset = false}) async {
    if (_auditLoading) return;
    if (reset) {
      setState(() {
        _auditDocs.clear();
        _lastAuditDoc = null;
        _auditEndReached = false;
      });
    }
    if (_auditEndReached) return;

    setState(() => _auditLoading = true);
    try {
      var query = FirebaseFirestore.instance
          .collection('config')
          .doc('app_features')
          .collection('audit_logs')
          .orderBy('timestamp', descending: true)
          .limit(20);

      if (_auditActionFilter != 'all') {
        query = query.where('action', isEqualTo: _auditActionFilter);
      }
      if (_auditModuleFilter != 'all') {
        query = query.where('module', isEqualTo: _auditModuleFilter);
      }
      if (_lastAuditDoc != null) {
        query = query.startAfterDocument(_lastAuditDoc!);
      }

      final snap = await query.get();
      if (snap.docs.isEmpty) {
        if (mounted) setState(() => _auditEndReached = true);
      } else {
        if (mounted) {
          setState(() {
            _auditDocs.addAll(snap.docs as Iterable<QueryDocumentSnapshot<Map<String, dynamic>>>);
            _lastAuditDoc = snap.docs.last;
            if (snap.docs.length < 20) {
              _auditEndReached = true;
            }
          });
        }
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, e, title: 'Logs Error');
      }
    } finally {
      if (mounted) setState(() => _auditLoading = false);
    }
  }

  // ─── UI Renderers ───

  // ─── Registry project ID ────────────────────────────────────────────────────
  // Set at build time via: --dart-define=REGISTRY_PROJECT_ID=your-new-project-id
  // This lets you move to a new root Firebase project without touching any code.
  // The default keeps backward compatibility with the current mddprod project.
  static const _registryProjectId = String.fromEnvironment(
    'REGISTRY_PROJECT_ID',
    defaultValue: 'mddprod-2954f',
  );

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final isSales = userScope.role == 'sales' || userScope.role == 'sales_agent';

    // Check if this is the Registry (SaaS Desk) project or a tenant client site.
    // To migrate to a new root project, rebuild with:
    //   flutter build web --dart-define=REGISTRY_PROJECT_ID=new-project-id
    final currentProjectId = FirebaseFirestore.instance.app.options.projectId;
    final isRegistryProject = currentProjectId == _registryProjectId;

    if (isRegistryProject) {
      if (isSales) {
        return _buildSalesView();
      }
      return _buildDevView();
    } else {
      // Tenant direct access — fallback to local single-project feature controls
      return _buildLocalConsoleView();
    }
  }

  // 1. Sales Agent view
  Widget _buildSalesView() {
    final colors = context.appColors;
    return Container(
      color: colors.pageBackground,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 820),
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: colors.border),
              boxShadow: colors.panelShadow(blur: 24),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colors.primary.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Icon(Icons.rocket_launch, color: colors.primary, size: 28),
                    ),
                    const SizedBox(width: 16),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Client Onboarding Wizard',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 26,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Fill in the client credentials to provision their database instance.',
                          style: TextStyle(color: colors.textSecondary),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 20),
                if (_isProvisioning)
                  _buildProvisioningProgress(colors)
                else if (_provisioningResult != null)
                  _buildOnboardingReport()
                else
                  _buildOnboardingForm(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // 2. Developer Console (SaaS Control list + Push update)
  Widget _buildDevView() {
    final colors = context.appColors;
    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 340,
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border(right: BorderSide(color: colors.border)),
            ),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
                  child: Row(
                    children: [
                      Icon(Icons.tune, color: colors.primary),
                      const SizedBox(width: 12),
                      Text(
                        'Registry Clients',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (val) => setState(() => _searchQuery = val.toLowerCase()),
                    decoration: InputDecoration(
                      hintText: 'Search business or project...',
                      prefixIcon: const Icon(Icons.search),
                      filled: true,
                      fillColor: colors.surfaceSubtle,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: StreamBuilder<QuerySnapshot>(
                    stream: FirebaseFirestore.instance
                        .collection('clients')
                        .orderBy('onboardedAt', descending: true)
                        .limit(_clientLimit)
                        .snapshots(),
                    builder: (context, snapshot) {
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return Center(child: CircularProgressIndicator(color: colors.primary));
                      }
                      if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
                        return Center(child: Text('No registered clients found.', style: TextStyle(color: colors.textMuted)));
                      }

                      final docs = snapshot.data!.docs.where((doc) {
                        final name = (doc['businessName'] ?? '').toString().toLowerCase();
                        final projId = (doc['projectId'] ?? '').toString().toLowerCase();
                        return name.contains(_searchQuery) || projId.contains(_searchQuery);
                      }).toList();

                      return ListView.separated(
                        itemCount: docs.length,
                        separatorBuilder: (_, __) => Divider(color: colors.border, height: 1),
                        itemBuilder: (context, index) {
                          final doc = docs[index];
                          final active = _selectedClient?.id == doc.id;
                          final status = doc['status'] ?? 'active';

                          return ListTile(
                            selected: active,
                            selectedTileColor: colors.primary.withOpacity(0.08),
                            title: Text(
                              doc['businessName'] ?? 'No Name',
                              style: TextStyle(
                                color: active ? colors.primary : colors.textPrimary,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            subtitle: Text(
                              doc['projectId'] ?? '',
                              style: TextStyle(color: colors.textSecondary, fontSize: 12),
                            ),
                            trailing: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: status == 'active' ? Colors.green.withOpacity(0.12) : Colors.red.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                status.toString().toUpperCase(),
                                style: TextStyle(
                                  color: status == 'active' ? Colors.green : Colors.red,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            onTap: () {
                              setState(() {
                                _selectedClient = doc;
                              });
                            },
                          );
                        },
                      );
                    },
                  ),
                ),
                // "Load More" Pagination Button
                if (_searchQuery.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: TextButton.icon(
                      onPressed: () {
                        setState(() {
                          _clientLimit += 50;
                        });
                      },
                      icon: const Icon(Icons.expand_more),
                      label: const Text('Load More Clients'),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size.fromHeight(50),
                    ),
                    onPressed: () => _showOnboardingModal(),
                    icon: const Icon(Icons.add),
                    label: const Text('Onboard Client'),
                  ),
                ),

              ],
            ),
          ),
          Expanded(
            child: _selectedClient == null ? _buildEmptyDashboardState() : _buildClientDetailsEditor(_selectedClient!),
          ),
        ],
      ),
    );
  }

  // 3. Local Single-Client Console (Original AppControl UI)
  Widget _buildLocalConsoleView() {
    final service = context.watch<AppFeatureService>();
    final userScope = context.watch<UserScopeService>();
    final colors = context.appColors;

    if (!userScope.isDevAdmin) {
      return Scaffold(
        backgroundColor: colors.pageBackground,
        body: Center(
          child: Text(
            'This panel is only available to the developer administrator.',
            style: TextStyle(color: colors.textSecondary),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _buildLocalHeader(context, service)),
            if (service.lastError != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                  child: _buildNoticeBanner(
                    icon: Icons.cloud_off,
                    title: service.isUsingCachedFeatures
                        ? 'Using cached feature settings'
                        : 'Workspace config needs attention',
                    body: service.isUsingCachedFeatures
                        ? 'The last saved feature tier is active while the app reconnects.'
                        : 'Feature config could not be read. Retry once your connection is stable.',
                    color: colors.warning,
                  ),
                ),
              ),
            if (service.isOffline)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                  child: _buildNoticeBanner(
                    icon: Icons.wifi_off,
                    title: 'Offline mode',
                    body: 'Feature changes require internet connection.',
                    color: colors.warning,
                  ),
                ),
              ),
            SliverToBoxAdapter(child: _buildLocalPanelSelector(service)),
            if (_selectedPanel == 'logs')
              SliverToBoxAdapter(child: _buildLocalLogsPanel(service))
            else if (_selectedPanel == 'templates')
              SliverToBoxAdapter(child: _buildLocalTemplatesPanel(service))
            else ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                  child: _buildLocalSubscriptionControlCard(context, service),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
                sliver: SliverList.separated(
                  itemCount: service.modules.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 16),
                  itemBuilder: (context, index) {
                    return _buildLocalModuleCard(service, service.modules[index]);
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ─── Local Console Render Sub-functions (Original) ───

  Widget _buildLocalHeader(BuildContext context, AppFeatureService service) {
    final colors = context.appColors;
    final updated = service.lastUpdatedAt == null
        ? 'Not initialized yet'
        : DateFormat('d MMM yyyy, h:mm a').format(service.lastUpdatedAt!);
    final tierLabel = service.activeTier == 'custom'
        ? service.displayTierName
        : _tierLabel(service.activeTier);
    final tierWarnings = service.tierWarnings;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
      child: Container(
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: colors.border),
          boxShadow: colors.panelShadow(),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: colors.primary.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(Icons.tune, color: colors.primary),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Local Feature Control',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Revision ${service.revision} • Last updated by ${service.lastUpdatedBy.isEmpty ? 'system' : service.lastUpdatedBy} • $updated',
                        style: TextStyle(color: colors.textSecondary),
                      ),
                      if (service.lastAppliedPreset.isNotEmpty ||
                          service.customTierBase.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'Last preset: ${service.lastAppliedPreset.isEmpty ? 'none' : _tierLabel(service.lastAppliedPreset)}'
                            '${service.customTierBase.isEmpty ? '' : ' • Custom base: ${_tierLabel(service.customTierBase)}'}',
                            style: TextStyle(
                              color: colors.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: colors.primary.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: colors.primary.withOpacity(0.25),
                    ),
                  ),
                  child: Text(
                    tierLabel,
                    style: TextStyle(
                      color: colors.primary,
                      fontWeight: FontWeight.w900,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            _buildNoticeBanner(
              icon: Icons.warning_amber,
              title: 'Changes apply immediately',
              body:
                  'Feature flags hide app entry points for every connected non-dev user on this database.',
              color: colors.warning,
            ),
            if (tierWarnings.isNotEmpty) ...[
              const SizedBox(height: 12),
              _buildNoticeBanner(
                icon: Icons.info_outline,
                title: 'Custom tier notes',
                body: tierWarnings.join('\n'),
                color: colors.info,
              ),
            ],
            const SizedBox(height: 18),
            Consumer<IndustryContextService>(
              builder: (context, industryContext, _) {
                final current = industryContext.currentIndustry;
                final userScope = context.read<UserScopeService>();
                return Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: colors.border),
                  ),
                  child: Row(
                    children: [
                      Text(
                        '${current.emoji} Business Industry Context:',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: DropdownButtonFormField<IndustryType>(
                          value: current,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            border: OutlineInputBorder(),
                          ),
                          items: IndustryType.values.map((ind) {
                            return DropdownMenuItem(
                              value: ind,
                              child: Text('${ind.emoji} ${ind.label} (${ind.shortLabel})'),
                            );
                          }).toList(),
                          onChanged: industryContext.isSaving
                              ? null
                              : (type) async {
                                  if (type != null && type != current) {
                                    try {
                                      await industryContext.setIndustry(
                                        type,
                                        setBy: userScope.userEmail,
                                        setByUid: userScope.userIdentifier,
                                      );
                                      // Also apply industry preset for active tier
                                      final activeTier = service.activeTier == 'custom'
                                          ? 'elite'
                                          : service.activeTier;
                                      final newPreset = AppFeatureService.industryPreset(type.id, activeTier);
                                      await service.saveTierTemplate(
                                        presetName: activeTier,
                                        template: newPreset,
                                      );
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(
                                            content: Text('✅ Switched industry to ${type.label}. Config updated.'),
                                            backgroundColor: Colors.green,
                                          ),
                                        );
                                      }
                                    } catch (e) {
                                      if (context.mounted) {
                                        showAppErrorDialog(context, e, title: 'Industry Switch Error');
                                      }
                                    }
                                  }
                                },
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                _localPresetButton(service, 'basic'),
                _localPresetButton(service, 'intermediate'),
                _localPresetButton(service, 'elite'),
                OutlinedButton.icon(
                  onPressed: service.isOffline ||
                          service.isSaving ||
                          _isBusy('custom-tier-save')
                      ? null
                      : () => _saveCustomTier(service),
                  icon: _isBusy('custom-tier-save')
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: colors.primary,
                          ),
                        )
                      : const Icon(Icons.edit_note),
                  label: const Text('Save Custom Tier'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _showCompareDialog(service),
                  icon: const Icon(Icons.compare_arrows),
                  label: const Text('Compare Tiers'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _localPresetButton(AppFeatureService service, String preset) {
    final colors = context.appColors;
    final busy = _isBusy('preset:$preset');
    final selected = service.activeTier == preset;
    return ElevatedButton.icon(
      style: ElevatedButton.styleFrom(
        backgroundColor: selected ? colors.primary : colors.surfaceRaised,
        foregroundColor: selected ? colors.onPrimary : colors.textPrimary,
        side: selected ? null : BorderSide(color: colors.border),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      ),
      onPressed: service.isOffline || service.isSaving || busy
          ? null
          : () => _applyPreset(service, preset),
      icon: busy
          ? SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: selected ? colors.onPrimary : colors.primary,
              ),
            )
          : Icon(_presetIcon(preset)),
      label: Text(_presetLabel(preset)),
    );
  }

  Widget _buildLocalPanelSelector(AppFeatureService service) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: colors.border),
        ),
        child: Row(
          children: [
            _localPanelButton('features', 'Features', Icons.tune),
            _localPanelButton('templates', 'Tier Templates', Icons.layers),
            _localPanelButton('logs', 'Logs', Icons.receipt_long),
            const Spacer(),
            Text(
              service.isUsingCachedFeatures
                  ? 'Viewing cached config'
                  : 'Live config',
              style: TextStyle(
                color: service.isUsingCachedFeatures
                    ? colors.warning
                    : colors.success,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
            const SizedBox(width: 10),
          ],
        ),
      ),
    );
  }

  Widget _localPanelButton(String panel, String label, IconData icon) {
    final colors = context.appColors;
    final selected = _selectedPanel == panel;
    return Expanded(
      child: InkWell(
        onTap: () {
          setState(() => _selectedPanel = panel);
          if (panel == 'logs' && _auditDocs.isEmpty) {
            _loadAuditLogs(reset: true);
          }
        },
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: selected ? colors.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 18,
                  color: selected ? colors.onPrimary : colors.textSecondary),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  color: selected ? colors.onPrimary : colors.textPrimary,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocalModuleCard(
    AppFeatureService service,
    AppFeatureModule module,
  ) {
    final colors = context.appColors;
    final industryCtx = context.watch<IndustryContextService>();
    final industry = industryCtx.currentIndustry;

    // --- Industry Capability Guards ---
    if (module.key == 'delivery' && !industry.supportsDelivery) {
      return const SizedBox.shrink();
    }

    final enabled = service.isEnabled(module.key);
    final masterBusy = _isBusy('${module.key}:enabled');
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color:
              enabled ? colors.border : colors.warning.withOpacity(0.45),
        ),
        boxShadow: colors.panelShadow(blur: 18, y: 8),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      module.label,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      module.description,
                      style: TextStyle(color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              if (masterBusy)
                SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colors.primary,
                  ),
                )
              else
                Switch(
                  value: enabled,
                  activeColor: Colors.white,
                  activeTrackColor: colors.primary,
                  inactiveThumbColor: colors.textSecondary,
                  inactiveTrackColor: colors.surfaceSubtle,
                  trackOutlineColor:
                      WidgetStateProperty.resolveWith<Color>((states) {
                    if (states.contains(WidgetState.selected)) {
                      return Colors.transparent;
                    }
                    return colors.border;
                  }),
                  onChanged: service.isOffline || service.isSaving
                      ? null
                      : (value) => _toggleFeature(
                            service: service,
                            module: module,
                            value: value,
                          ),
                ),
            ],
          ),
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 180),
            crossFadeState:
                enabled ? CrossFadeState.showSecond : CrossFadeState.showFirst,
            firstChild: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Row(
                children: [
                  Icon(Icons.visibility_off_outlined,
                      color: colors.textMuted, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Sub-features are preserved and will return when this module is enabled.',
                      style: TextStyle(color: colors.textMuted),
                    ),
                  ),
                ],
              ),
            ),
            secondChild: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final twoColumns = constraints.maxWidth > 720;
                  return Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: module.subFeatures.where((sub) {
                      if ((sub.key == 'kitchen_display' || sub.key == 'kds') && !industry.supportsKDS) return false;
                      if (sub.key == 'delivery_orders' && !industry.supportsDelivery) return false;
                      if (sub.key == 'qr_ordering' && !industry.supportsQrOrdering) return false;
                      if (sub.key == 'table_reservations' && !industry.supportsFloorPlan) return false;
                      if (sub.key == 'floor_management' && !industry.supportsFloorPlan) return false;
                      if (sub.key == 'aggregator_settings' && !industry.supportsAggregators) return false;
                      if (sub.key == 'recipes' && !industry.supportsRecipes) return false;
                      return true;
                    }).map((sub) {
                      final width = twoColumns
                          ? (constraints.maxWidth - 12) / 2
                          : constraints.maxWidth;
                      return SizedBox(
                        width: width,
                        child: _buildLocalSubFeatureTile(service, module, sub),
                      );
                    }).toList(),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocalSubFeatureTile(
    AppFeatureService service,
    AppFeatureModule module,
    AppFeatureSubFeature sub,
  ) {
    final colors = context.appColors;
    final industryCtx = context.watch<IndustryContextService>();
    final industry = industryCtx.currentIndustry;
    
    final enabled = service.isSubFeatureEnabled(module.key, sub.key);
    final busyKey = '${module.key}:${sub.key}';
    final busy = _isBusy(busyKey);
    
    String displayLabel = sub.label;
    if (sub.key == 'kitchen_display' || sub.key == 'kds') displayLabel = industry.kdsLabel;
    if (sub.key == 'table_reservations' || sub.key == 'floor_management' || sub.key == 'table_management') displayLabel = '${industry.tableLabel} Management';
    if (sub.key == 'ingredients') displayLabel = industry.inventoryItemLabelPlural;
    if (sub.key == 'ingredients_recipes') displayLabel = '${industry.inventoryItemLabelPlural} & Recipes';
    
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  displayLabel,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  sub.description,
                  style: TextStyle(color: colors.textMuted, fontSize: 12),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (busy)
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.primary,
              ),
            )
          else
            Switch(
              value: enabled,
              activeColor: Colors.white,
              activeTrackColor: colors.primary,
              inactiveThumbColor: colors.textSecondary,
              inactiveTrackColor: colors.surfaceSubtle,
              trackOutlineColor:
                  WidgetStateProperty.resolveWith<Color>((states) {
                if (states.contains(WidgetState.selected)) {
                  return Colors.transparent;
                }
                return colors.border;
              }),
              onChanged: service.isOffline || service.isSaving
                  ? null
                  : (value) => _toggleFeature(
                        service: service,
                        module: module,
                        subFeature: sub.key,
                        value: value,
                      ),
            ),
        ],
      ),
    );
  }

  Widget _buildLocalTemplatesPanel(AppFeatureService service) {
    final colors = context.appColors;
    final updated = service.tierTemplatesUpdatedAt == null
        ? 'Not edited yet'
        : DateFormat('d MMM yyyy, h:mm a')
            .format(service.tierTemplatesUpdatedAt!);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildNoticeBanner(
            icon: Icons.layers,
            title: 'Editable tier templates',
            body:
                'Basic, Intermediate, and Elite can be customized here.',
            color: colors.info,
          ),
          const SizedBox(height: 12),
          Text(
            'Template revision ${service.tierTemplateRevision} • $updated'
            '${service.tierTemplatesUpdatedBy.isEmpty ? '' : ' • ${service.tierTemplatesUpdatedBy}'}',
            style: TextStyle(
              color: colors.textMuted,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final twoColumns = constraints.maxWidth > 900;
              final cardWidth = twoColumns
                  ? (constraints.maxWidth - 16) / 2
                  : constraints.maxWidth;
              return Wrap(
                spacing: 16,
                runSpacing: 16,
                children: [
                  for (final preset in AppFeatureService.presets.keys)
                    SizedBox(
                      width: cardWidth,
                      child: _buildLocalTierTemplateCard(service, preset),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildLocalTierTemplateCard(
    AppFeatureService service,
    String preset,
  ) {
    final colors = context.appColors;
    final template = service.effectivePreset(preset);
    final customized = service.isTierTemplateCustomized(preset);
    final active = service.activeTier == preset;

    final enabledCount = _enabledFeatureCount(template);
    final totalCount = service.modules.fold<int>(0, (sum, m) => sum + m.subFeatures.length);

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: active ? colors.primary : colors.border,
          width: active ? 2 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(_presetIcon(preset),
                  color: active ? colors.primary : colors.textSecondary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _presetLabel(preset).replaceFirst('Apply ', ''),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              if (customized)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: colors.primary.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: colors.primary.withOpacity(0.2),
                    ),
                  ),
                  child: Text(
                    'Customized',
                    style: TextStyle(
                      color: colors.primary,
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '$enabledCount of $totalCount features enabled in this template.',
            style: TextStyle(color: colors.textSecondary),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: service.isOffline ||
                          service.isSaving ||
                          _isBusy('template-save:$preset') ||
                          _isBusy('template-reset:$preset')
                      ? null
                      : () => _editTierTemplate(service, preset),
                  icon: const Icon(Icons.edit, size: 16),
                  label: const Text('Edit'),
                ),
              ),
              if (customized) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.danger,
                      side: BorderSide(
                        color: colors.danger.withOpacity(0.35),
                      ),
                    ),
                    onPressed: service.isOffline ||
                            service.isSaving ||
                            _isBusy('template-save:$preset') ||
                            _isBusy('template-reset:$preset')
                        ? null
                        : () => _resetTierTemplate(service, preset),
                    icon: const Icon(Icons.restore, size: 16),
                    label: const Text('Reset'),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLocalLogsPanel(AppFeatureService service) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _auditActionFilter,
                  decoration: const InputDecoration(labelText: 'Filter by Action'),
                  items: const [
                    DropdownMenuItem(value: 'all', child: Text('All Actions')),
                    DropdownMenuItem(value: 'toggle_feature', child: Text('Toggle Feature')),
                    DropdownMenuItem(value: 'apply_preset', child: Text('Apply Preset')),
                    DropdownMenuItem(value: 'save_template', child: Text('Save Template')),
                    DropdownMenuItem(value: 'reset_template', child: Text('Reset Template')),
                    DropdownMenuItem(value: 'save_custom_tier', child: Text('Save Custom Tier')),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      setState(() => _auditActionFilter = val);
                      _loadAuditLogs(reset: true);
                    }
                  },
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _auditModuleFilter,
                  decoration: const InputDecoration(labelText: 'Filter by Module'),
                  items: [
                    const DropdownMenuItem(value: 'all', child: Text('All Modules')),
                    ...service.modules.map((m) => DropdownMenuItem(value: m.key, child: Text(m.label))),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      setState(() => _auditModuleFilter = val);
                      _loadAuditLogs(reset: true);
                    }
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          if (_auditDocs.isEmpty && !_auditLoading)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(40),
                child: Text('No audit logs match these filters.', style: TextStyle(color: colors.textMuted)),
              ),
            )
          else ...[
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _auditDocs.length + (_auditEndReached ? 0 : 1),
              separatorBuilder: (_, __) => Divider(color: colors.border),
              itemBuilder: (context, index) {
                if (index == _auditDocs.length) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: OutlinedButton(
                        onPressed: _auditLoading ? null : () => _loadAuditLogs(),
                        child: const Text('Load More Logs'),
                      ),
                    ),
                  );
                }
                final doc = _auditDocs[index];
                final data = doc.data();
                final timestamp = (data['timestamp'] as Timestamp?)?.toDate();
                final timeStr = timestamp == null
                    ? 'unknown'
                    : DateFormat('d MMM yyyy, h:mm a').format(timestamp);
                return ListTile(
                  title: Text(data['action'] ?? 'action', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold)),
                  subtitle: Text('By ${data['updatedBy'] ?? 'system'} • $timeStr', style: TextStyle(color: colors.textSecondary)),
                  trailing: Text(data['module'] ?? '', style: TextStyle(color: colors.textMuted)),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLocalSubscriptionControlCard(
    BuildContext context,
    AppFeatureService service,
  ) {
    final colors = context.appColors;
    final remains = service.subscriptionDaysRemaining;
    final active = !service.isSubscriptionExpired;

    Color badgeColor = colors.success;
    String badgeText = 'ACTIVE';
    if (!active) {
      badgeColor = colors.danger;
      badgeText = 'EXPIRED';
    } else if (remains != null && remains <= 7) {
      badgeColor = colors.warning;
      badgeText = 'EXPIRING SOON';
    }

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: badgeColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: badgeColor.withOpacity(0.35)),
            ),
            child: Text(
              badgeText,
              style: TextStyle(
                color: badgeColor,
                fontWeight: FontWeight.w900,
                fontSize: 10,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              remains == null
                  ? 'Infinite subscription'
                  : '$remains days remaining on subscription',
              style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  // ─── SaaS Registry View UI Helpers ───

  // ─── 4-Step Wizard ────────────────────────────────────────────────────────

  Widget _buildOnboardingForm() {
    final colors = context.appColors;
    // Route to whichever step we're on
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildWizardStepIndicator(colors),
        const SizedBox(height: 24),
        if (_wizardStep == 0) _buildStep0FirebaseProject(colors)
        else if (_wizardStep == 1) _buildStep1BusinessProfile(colors)
        else if (_wizardStep == 2) _buildStep2Plan(colors)
        else _buildStep3ReviewProvision(colors),
      ],
    );
  }

  Widget _buildWizardStepIndicator(dynamic colors) {
    const steps = ['Firebase Project', 'Business Info', 'Plan', 'Provision'];
    return Row(
      children: List.generate(steps.length, (i) {
        final active   = i == _wizardStep;
        final done     = i < _wizardStep;
        return Expanded(
          child: Row(
            children: [
              Expanded(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(
                    color: active
                        ? colors.primary
                        : done
                            ? colors.success.withOpacity(0.15)
                            : colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: active
                          ? colors.primary
                          : done
                              ? colors.success.withOpacity(0.4)
                              : colors.border,
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        done ? Icons.check_circle : _stepIcon(i),
                        size: 15,
                        color: active
                            ? Colors.white
                            : done
                                ? colors.success
                                : colors.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        steps[i],
                        style: TextStyle(
                          color: active ? Colors.white : done ? colors.success : colors.textMuted,
                          fontWeight: active ? FontWeight.w900 : FontWeight.w600,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (i < steps.length - 1)
                Container(width: 8, height: 2, color: colors.border),
            ],
          ),
        );
      }),
    );
  }

  IconData _stepIcon(int i) {
    switch (i) {
      case 0: return Icons.cloud_circle_outlined;
      case 1: return Icons.business_outlined;
      case 2: return Icons.card_membership_outlined;
      default: return Icons.rocket_launch_outlined;
    }
  }

  // ── Step 0: Firebase Project ────────────────────────────────────────────────
  Widget _buildStep0FirebaseProject(dynamic colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Account mode selector
        _buildFormSectionHeader('Firebase Account Mode', Icons.cloud_circle),
        const SizedBox(height: 14),
        _buildAccountModeCard(
          colors: colors,
          mode: 'same_account',
          icon: Icons.verified_user,
          iconColor: const Color(0xFF4A90E2),
          title: 'Same Google Account',
          subtitle: 'Project is in your Firebase account. Pick from the dropdown below.',
        ),
        const SizedBox(height: 10),
        _buildAccountModeCard(
          colors: colors,
          mode: 'editor_added',
          icon: Icons.person_add,
          iconColor: const Color(0xFFEFA827),
          title: 'I\'m added as Editor/Owner',
          subtitle: 'Client\'s Firebase project. Go to their Firebase Console → Project Settings → IAM → add mddprod-2954f@appspot.gserviceaccount.com as Editor.',
        ),
        const SizedBox(height: 10),
        _buildAccountModeCard(
          colors: colors,
          mode: 'json_key',
          icon: Icons.vpn_key,
          iconColor: const Color(0xFFE05B5B),
          title: 'Client provided Service Account JSON',
          subtitle: 'Client generated a service account key from their Firebase project and shared it with you.',
        ),
        const SizedBox(height: 24),

        // Dynamic input based on mode
        if (_accountMode == 'same_account') ..._buildSameAccountInputs(colors),
        if (_accountMode == 'editor_added') ..._buildEditorAddedInputs(colors),
        if (_accountMode == 'json_key')     ..._buildJsonKeyInputs(colors),

        // Verify access button
        const SizedBox(height: 20),
        _buildVerifyAccessRow(colors),

        // Navigation
        const SizedBox(height: 28),
        _buildWizardNav(
          colors,
          onNext: () {
            if (!_projectAccessVerified && _effectiveProjectId.isNotEmpty) {
              // Allow them to proceed so they can use the CLI tool at the end
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text('Proceeding without backend verification. You can use the CLI tool at the end.'),
                duration: Duration(seconds: 3),
              ));
            }
            _updateState(() => _wizardStep = 1);
          },
        ),
      ],
    );
  }

  Widget _buildAccountModeCard({
    required dynamic colors,
    required String mode,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
  }) {
    final selected = _accountMode == mode;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => _updateState(() {
        _accountMode = mode;
        _projectAccessVerified = false;
        _accessVerifyError = '';
      }),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: selected ? colors.primary.withOpacity(0.07) : colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? colors.primary : colors.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: iconColor.withOpacity(0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 3),
                  Text(subtitle, style: TextStyle(color: colors.textSecondary, fontSize: 12, height: 1.3)),
                ],
              ),
            ),
            Radio<String>(
              value: mode,
              groupValue: _accountMode,
              activeColor: colors.primary,
              onChanged: (v) => _updateState(() {
                _accountMode = v!;
                _projectAccessVerified = false;
                _accessVerifyError = '';
              }),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildSameAccountInputs(dynamic colors) {
    return [
      _buildFormSectionHeader('Select or Type Firebase Project', Icons.list),
      const SizedBox(height: 12),
      Row(
        children: [
          Expanded(
            child: _firebaseProjectsList.isEmpty
                ? Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: colors.surfaceSubtle,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.border),
                    ),
                    child: Text(
                      _loadingProjects
                          ? 'Loading your Firebase projects...'
                          : 'Click \'Load Projects\' or type your Project ID directly below.',
                      style: TextStyle(color: colors.textMuted),
                    ),
                  )
                : DropdownButtonFormField<String>(
                    value: _selectedDropdownProjectId.isEmpty ? null : _selectedDropdownProjectId,
                    decoration: InputDecoration(
                      labelText: 'Select Firebase Project',
                      prefixIcon: const Icon(Icons.cloud_circle),
                      hintText: 'Select from dropdown',
                      filled: true,
                      fillColor: colors.surfaceSubtle,
                    ),
                    isExpanded: true,
                    items: _firebaseProjectsList
                        .map((p) => DropdownMenuItem(
                              value: p['projectId'],
                              child: Text(
                                '${p['displayName']} (${p['projectId']})',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    onChanged: (val) => _updateState(() {
                      _selectedDropdownProjectId = val ?? '';
                      _projectAccessVerified = false;
                      _accessVerifyError = '';
                    }),
                  ),
          ),
          const SizedBox(width: 12),
          ElevatedButton.icon(
            onPressed: _loadingProjects ? null : _loadFirebaseProjects,
            icon: _loadingProjects
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.refresh, size: 18),
            label: Text(_loadingProjects ? 'Loading...' : 'Load Projects'),
            style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14)),
          ),
        ],
      ),
      const SizedBox(height: 14),
      TextFormField(
        controller: _projectIdController,
        decoration: const InputDecoration(
          labelText: 'Or Type Firebase Project ID Directly',
          hintText: 'e.g. zayka-myrestaurant-prod',
          prefixIcon: Icon(Icons.edit_note),
        ),
        onChanged: (_) => _updateState(() {
          _selectedDropdownProjectId = ''; // Clear dropdown selection when typing manually
          _projectAccessVerified = false;
          _accessVerifyError = '';
        }),
      ),
    ];
  }

  List<Widget> _buildEditorAddedInputs(dynamic colors) {
    return [
      _buildFormSectionHeader('Firebase Project ID', Icons.cloud_circle),
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFEFA827).withOpacity(0.09),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFEFA827).withOpacity(0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline, color: Color(0xFFEFA827), size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Before clicking "Verify Access", make sure you have added mddprod-2954f@appspot.gserviceaccount.com as Editor or Owner in the client\'s Firebase Console → Project Settings → IAM & Admin.',
                style: TextStyle(color: colors.textSecondary, fontSize: 12, height: 1.4),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      TextFormField(
        controller: _projectIdController,
        decoration: const InputDecoration(
          labelText: 'Firebase Project ID',
          hintText: 'e.g. client-restaurant-prod',
          prefixIcon: Icon(Icons.cloud_circle_outlined),
        ),
        onChanged: (_) => _updateState(() { _projectAccessVerified = false; _accessVerifyError = ''; }),
      ),
    ];
  }

  List<Widget> _buildJsonKeyInputs(dynamic colors) {
    // Try to auto-extract project_id from pasted JSON
    String? detectedProjectId;
    if (_serviceAccountJsonText.trim().isNotEmpty) {
      try {
        final decoded = json.decode(_serviceAccountJsonText.trim());
        detectedProjectId = decoded['project_id']?.toString();
      } catch (_) {}
    }

    return [
      _buildFormSectionHeader('Service Account JSON', Icons.vpn_key),
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFE05B5B).withOpacity(0.07),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFE05B5B).withOpacity(0.3)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.security, color: Color(0xFFE05B5B), size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'In the client\'s Firebase Console → Project Settings → Service accounts → Generate new private key. Paste the downloaded JSON here.',
                style: TextStyle(color: colors.textSecondary, fontSize: 12, height: 1.4),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      TextField(
        maxLines: 7,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
        decoration: InputDecoration(
          labelText: 'Service Account JSON',
          hintText: '{\n  "type": "service_account",\n  "project_id": "...",\n  ...\n}',
          hintStyle: TextStyle(color: colors.textMuted),
          border: const OutlineInputBorder(),
          filled: true,
          fillColor: colors.surfaceSubtle,
        ),
        onChanged: (val) => _updateState(() {
          _serviceAccountJsonText = val;
          _projectAccessVerified = false;
          _accessVerifyError = '';
        }),
      ),
      if (detectedProjectId != null) ...[  
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: colors.success.withOpacity(0.1),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.success.withOpacity(0.35)),
          ),
          child: Row(
            children: [
              Icon(Icons.check_circle_outline, color: colors.success, size: 16),
              const SizedBox(width: 8),
              Text('Detected project: $detectedProjectId', style: TextStyle(color: colors.success, fontWeight: FontWeight.w700, fontSize: 13)),
            ],
          ),
        ),
      ],
    ];
  }

  Widget _buildVerifyAccessRow(dynamic colors) {
    return Row(
      children: [
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: _projectAccessVerified
                ? Container(
                    key: const ValueKey('verified'),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: colors.success.withOpacity(0.10),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.success.withOpacity(0.4)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.verified, color: colors.success, size: 20),
                        const SizedBox(width: 10),
                        Text('Project access verified! Ready to proceed.', style: TextStyle(color: colors.success, fontWeight: FontWeight.w700)),
                      ],
                    ),
                  )
                : _accessVerifyError.isNotEmpty
                    ? Container(
                        key: const ValueKey('error'),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          color: colors.danger.withOpacity(0.09),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: colors.danger.withOpacity(0.4)),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.error_outline, color: colors.danger, size: 20),
                            const SizedBox(width: 10),
                            Expanded(child: Text(_accessVerifyError, style: TextStyle(color: colors.danger, fontSize: 12, height: 1.35))),
                          ],
                        ),
                      )
                    : Container(
                        key: const ValueKey('idle'),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          color: colors.surfaceSubtle,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: colors.border),
                        ),
                        child: Text('Click "Verify Access" to test connection before provisioning.', style: TextStyle(color: colors.textMuted, fontSize: 12)),
                      ),
          ),
        ),
        const SizedBox(width: 12),
        ElevatedButton.icon(
          onPressed: _verifyingAccess ? null : _verifyProjectAccess,
          style: ElevatedButton.styleFrom(
            backgroundColor: _projectAccessVerified ? colors.success : colors.primary,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          ),
          icon: _verifyingAccess
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : Icon(_projectAccessVerified ? Icons.check : Icons.wifi_tethering, size: 18),
          label: Text(_verifyingAccess ? 'Verifying...' : _projectAccessVerified ? 'Verified ✓' : 'Verify Access'),
        ),
      ],
    );
  }

  // ── Step 1: Business Profile ────────────────────────────────────────────────
  Widget _buildStep1BusinessProfile(dynamic colors) {
    return Form(
      key: _step1Key,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Business
          _buildFormSectionHeader('Business Details', Icons.business),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: TextFormField(
              controller: _businessNameController,
              decoration: const InputDecoration(labelText: 'Business Name *', hintText: 'e.g. Pizza Kings', prefixIcon: Icon(Icons.storefront)),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
            )),
            if (_accountMode != 'same_account') ...[  
              const SizedBox(width: 16),
              Expanded(child: TextFormField(
                controller: _projectIdController,
                decoration: const InputDecoration(labelText: 'Firebase Project ID *', hintText: 'e.g. client-prod', prefixIcon: Icon(Icons.cloud_circle)),
                validator: (v) {
                  if (v == null || v.trim().isEmpty) return 'Required';
                  if (!RegExp(r'^[a-z0-9-]{6,30}$').hasMatch(v.trim())) return '6-30 chars, lowercase, hyphens only';
                  return null;
                },
                enabled: _accountMode != 'editor_added', // auto-filled from project ID field on step 0
              )),
            ],
            if (_accountMode == 'same_account') ...[  
              const SizedBox(width: 16),
              Expanded(child: InputDecorator(
                decoration: const InputDecoration(labelText: 'Firebase Project ID', prefixIcon: Icon(Icons.cloud_circle_outlined)),
                child: Text(_selectedDropdownProjectId, style: const TextStyle(fontWeight: FontWeight.w600)),
              )),
            ],
          ]),
          const SizedBox(height: 16),
          // Owner
          _buildFormSectionHeader('Owner / Admin', Icons.person),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: TextFormField(
              controller: _adminNameController,
              decoration: const InputDecoration(labelText: 'Owner Full Name *', prefixIcon: Icon(Icons.person_outline)),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
            )),
            const SizedBox(width: 16),
            Expanded(child: TextFormField(
              controller: _adminEmailController,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Owner Email *', prefixIcon: Icon(Icons.mail_outline)),
              validator: (v) {
                if (v == null || v.trim().isEmpty) return 'Required';
                final ok = RegExp(r'^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$');
                return ok.hasMatch(v.trim()) ? null : 'Invalid email';
              },
            )),
          ]),
          const SizedBox(height: 16),
          TextFormField(
            controller: _adminPhoneController,
            decoration: const InputDecoration(labelText: 'Owner Phone (Optional)', hintText: 'e.g. +97455001122', prefixIcon: Icon(Icons.phone)),
          ),
          const SizedBox(height: 24),
          // Branch
          _buildFormSectionHeader('First Branch', Icons.store),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: TextFormField(
              controller: _branchNameController,
              decoration: const InputDecoration(labelText: 'Branch Name *', hintText: 'Main Branch', prefixIcon: Icon(Icons.store)),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
            )),
            const SizedBox(width: 16),
            Expanded(child: TextFormField(
              controller: _branchCityController,
              decoration: const InputDecoration(labelText: 'City', hintText: 'e.g. Doha', prefixIcon: Icon(Icons.location_city)),
            )),
            const SizedBox(width: 16),
            Expanded(child: DropdownButtonFormField<String>(
              value: _branchCountry,
              decoration: const InputDecoration(labelText: 'Country', prefixIcon: Icon(Icons.flag)),
              items: const [
                DropdownMenuItem(value: 'QA', child: Text('🇶🇦 Qatar')),
                DropdownMenuItem(value: 'AE', child: Text('🇦🇪 UAE')),
                DropdownMenuItem(value: 'SA', child: Text('🇸🇦 Saudi Arabia')),
                DropdownMenuItem(value: 'KW', child: Text('🇰🇼 Kuwait')),
                DropdownMenuItem(value: 'BH', child: Text('🇧🇭 Bahrain')),
                DropdownMenuItem(value: 'OM', child: Text('🇴🇲 Oman')),
                DropdownMenuItem(value: 'EG', child: Text('🇪🇬 Egypt')),
                DropdownMenuItem(value: 'IN', child: Text('🇮🇳 India')),
                DropdownMenuItem(value: 'US', child: Text('🇺🇸 USA')),
                DropdownMenuItem(value: 'GB', child: Text('🇬🇧 UK')),
              ],
              onChanged: (v) => _updateState(() => _branchCountry = v ?? 'QA'),
            )),
          ]),
          const SizedBox(height: 28),
          _buildWizardNav(colors,
            onBack: () => _updateState(() => _wizardStep = 0),
            onNext: () {
              if (_step1Key.currentState!.validate()) _updateState(() => _wizardStep = 2);
            },
          ),
        ],
      ),
    );
  }

  // ── Step 2: Plan & Subscription ────────────────────────────────────────────
  Widget _buildStep2Plan(dynamic colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildFormSectionHeader('Subscription Plan', Icons.card_membership),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(child: DropdownButtonFormField<String>(
            value: _selectedTier,
            decoration: const InputDecoration(labelText: 'Feature Tier', prefixIcon: Icon(Icons.layers)),
            items: const [
              DropdownMenuItem(value: 'basic',        child: Text('⭐ Basic')),
              DropdownMenuItem(value: 'intermediate', child: Text('⭐⭐ Intermediate (Plus)')),
              DropdownMenuItem(value: 'elite',        child: Text('⭐⭐⭐ Elite (All Features)')),
            ],
            onChanged: (v) => _updateState(() => _selectedTier = v ?? 'elite'),
          )),
          const SizedBox(width: 16),
          Expanded(child: DropdownButtonFormField<int>(
            value: _selectedDurationDays,
            decoration: const InputDecoration(labelText: 'Subscription Duration', prefixIcon: Icon(Icons.date_range)),
            items: const [
              DropdownMenuItem(value: 30,  child: Text('30 Days — Trial')),
              DropdownMenuItem(value: 90,  child: Text('90 Days — Quarterly')),
              DropdownMenuItem(value: 180, child: Text('180 Days — Semi-Annual')),
              DropdownMenuItem(value: 365, child: Text('365 Days — Annual')),
              DropdownMenuItem(value: 730, child: Text('730 Days — Biennial')),
            ],
            onChanged: (v) => _updateState(() => _selectedDurationDays = v ?? 365),
          )),
          const SizedBox(width: 16),
          Expanded(child: DropdownButtonFormField<String>(
            value: _selectedCurrency,
            decoration: const InputDecoration(labelText: 'Currency', prefixIcon: Icon(Icons.payments_outlined)),
            items: const [
              DropdownMenuItem(value: 'QAR', child: Text('QAR — Qatari Riyal')),
              DropdownMenuItem(value: 'AED', child: Text('AED — UAE Dirham')),
              DropdownMenuItem(value: 'SAR', child: Text('SAR — Saudi Riyal')),
              DropdownMenuItem(value: 'KWD', child: Text('KWD — Kuwaiti Dinar')),
              DropdownMenuItem(value: 'BHD', child: Text('BHD — Bahraini Dinar')),
              DropdownMenuItem(value: 'OMR', child: Text('OMR — Omani Rial')),
              DropdownMenuItem(value: 'USD', child: Text('USD — US Dollar')),
              DropdownMenuItem(value: 'EUR', child: Text('EUR — Euro')),
              DropdownMenuItem(value: 'GBP', child: Text('GBP — British Pound')),
              DropdownMenuItem(value: 'INR', child: Text('INR — Indian Rupee')),
              DropdownMenuItem(value: 'EGP', child: Text('EGP — Egyptian Pound')),
            ],
            onChanged: (v) => _updateState(() => _selectedCurrency = v ?? 'QAR'),
          )),
        ]),
        const SizedBox(height: 16),
        DropdownButtonFormField<IndustryType>(
          value: _selectedIndustry,
          decoration: const InputDecoration(
            labelText: 'Business Industry Type',
            prefixIcon: Icon(Icons.storefront_outlined),
            helperText: 'Controls UI terminology and preset feature defaults for this business.',
          ),
          items: IndustryType.values.map((industry) {
            return DropdownMenuItem(
              value: industry,
              child: Text('${industry.emoji} ${industry.label}'),
            );
          }).toList(),
          onChanged: (val) => _updateState(() => _selectedIndustry = val ?? IndustryType.food),
        ),
        const SizedBox(height: 16),
        // Tier feature chips
        _buildTierFeatureChips(colors),
          const SizedBox(height: 16),
          Container(
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.border),
            ),
            child: SwitchListTile(
              title: const Text('Enable Delivery & Riders'),
              subtitle: const Text('Provision delivery rider management and Sendit integration for this client.'),
              value: _enableRiders,
              onChanged: (val) => _updateState(() => _enableRiders = val),
              activeColor: colors.primary,
            ),
          ),
        const SizedBox(height: 16),
        TextFormField(
          controller: _recaptchaController,
          decoration: const InputDecoration(
            labelText: 'reCAPTCHA v3 Site Key (Optional)',
            hintText: 'Enables Firebase App Check — get from Google reCAPTCHA Admin Console',
            prefixIcon: Icon(Icons.security),
          ),
        ),
        const SizedBox(height: 28),
        _buildWizardNav(colors,
          onBack: () => _updateState(() => _wizardStep = 1),
          onNext: () => _updateState(() => _wizardStep = 3),
        ),
      ],
    );
  }

  Widget _buildTierFeatureChips(dynamic colors) {
    final Map<String, List<String>> tierFeatures = {
      'basic':        ['POS Terminal', 'Kitchen Display', 'Delivery', 'Order History', 'Basic Stock', 'Sales Report', 'Staff'],
      'intermediate': ['POS Terminal', 'QR Ordering', 'Floor Mgmt (limited)', 'Waste Tracking', 'Purchase Orders', 'Payroll', 'Wallet', 'Promotions', '+ more'],
      'elite':        ['All Features', 'AI Insights', 'Central Kitchen', 'Operations Reports', 'Advanced Analytics', 'All Integrations', '...everything'],
    };
    final features = tierFeatures[_selectedTier] ?? [];
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: features.map((f) => Chip(
        label: Text(f, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
        backgroundColor: colors.primary.withOpacity(0.08),
        side: BorderSide(color: colors.primary.withOpacity(0.2)),
        padding: const EdgeInsets.symmetric(horizontal: 6),
      )).toList(),
    );
  }

  // ── Step 3: Review & Provision ──────────────────────────────────────────────
  Widget _buildStep3ReviewProvision(dynamic colors) {
    if (_isProvisioning) return _buildProvisioningProgress(colors);
    if (_provisioningResult != null) return _buildOnboardingReport();
    if (_provisioningError.isNotEmpty) return _buildProvisioningError(colors);
    return _buildReviewCard(colors);
  }

  Widget _buildReviewCard(dynamic colors) {
    final pid = _effectiveProjectId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildFormSectionHeader('Review & Confirm', Icons.fact_check),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            children: [
              _buildReviewRow(colors, 'Firebase Project', pid, Colors.blue),
              _buildReviewRow(colors, 'Account Mode',     _accountModeLabel(), Colors.purple),
              _buildReviewRow(colors, 'Business Name',    _businessNameController.text.trim(), Colors.orange),
              _buildReviewRow(colors, 'Owner Email',      _adminEmailController.text.trim(), Colors.teal),
              _buildReviewRow(colors, 'Branch',           '${_branchNameController.text.trim()} — ${_branchCityController.text.trim()}, $_branchCountry', Colors.green),
              _buildReviewRow(colors, 'Tier',             _selectedTier.toUpperCase(), Colors.indigo),
              _buildReviewRow(colors, 'Subscription',     '$_selectedDurationDays days ($_selectedCurrency)', Colors.cyan),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.warning.withOpacity(0.09),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.warning.withOpacity(0.4)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, color: colors.warning, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Provisioning will: seed 13 Firestore collections, create the admin Firebase Auth user, and register the client in the master registry. '  
                  'After success, you\'ll see a one-time CLI command to deploy security rules.',
                  style: TextStyle(color: colors.textSecondary, fontSize: 12, height: 1.4),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            OutlinedButton.icon(
              onPressed: () => _updateState(() => _wizardStep = 2),
              icon: const Icon(Icons.arrow_back, size: 16),
              label: const Text('Back'),
            ),
            SizedBox(
              height: 52,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _startProvisioning,
                icon: const Icon(Icons.rocket_launch, size: 20),
                label: const Text('Provision Client Database', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildReviewRow(dynamic colors, String label, String value, Color accent) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: accent, shape: BoxShape.circle)),
          const SizedBox(width: 12),
          SizedBox(width: 130, child: Text(label, style: TextStyle(color: colors.textSecondary, fontSize: 13))),
          Expanded(child: Text(value, style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w700, fontSize: 13))),
        ],
      ),
    );
  }

  String _accountModeLabel() {
    switch (_accountMode) {
      case 'same_account': return 'Same Google Account';
      case 'editor_added': return 'Editor/Owner Added';
      case 'json_key':     return 'Service Account JSON Key';
      default:             return _accountMode;
    }
  }

  Widget _buildProvisioningProgress(dynamic colors) {
    const steps = [
      'Validating inputs',
      'Checking for duplicates in registry',
      'Connecting to Firebase project',
      'Seeding 13 Firestore collections',
      'Creating admin Firebase Auth user',
      'Registering in master client registry',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(
              width: 22, height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: colors.primary),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                'Provisioning in progress — this takes 30–90 seconds...',
                style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 15),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        LinearProgressIndicator(
          value: (_provisioningStepIndex + 1) / steps.length,
          backgroundColor: colors.border,
          color: colors.primary,
          borderRadius: BorderRadius.circular(4),
          minHeight: 6,
        ),
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            children: List.generate(steps.length, (i) {
              final done    = i < _provisioningStepIndex;
              final current = i == _provisioningStepIndex;
              final pending = i > _provisioningStepIndex;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      child: done
                          ? Icon(Icons.check_circle, color: colors.success, size: 20, key: ValueKey('done$i'))
                          : current
                              ? SizedBox(
                                  key: ValueKey('spin$i'),
                                  width: 20, height: 20,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: colors.primary),
                                )
                              : Icon(Icons.radio_button_unchecked, color: colors.border, size: 20, key: ValueKey('pend$i')),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      steps[i],
                      style: TextStyle(
                        color: done ? colors.success : current ? colors.textPrimary : colors.textMuted,
                        fontWeight: current ? FontWeight.w700 : FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ),
        ),
      ],
    );
  }

  Widget _buildProvisioningError(dynamic colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: colors.danger.withOpacity(0.08),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colors.danger.withOpacity(0.4)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.error_outline, color: colors.danger, size: 24),
                  const SizedBox(width: 12),
                  Text('Provisioning Failed', style: TextStyle(color: colors.danger, fontWeight: FontWeight.w900, fontSize: 17)),
                ],
              ),
              const SizedBox(height: 12),
              Text(_provisioningError, style: TextStyle(color: colors.textSecondary, height: 1.4)),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: () => _updateState(() { _wizardStep = 0; _provisioningError = ''; }),
              icon: const Icon(Icons.restart_alt),
              label: const Text('Start Over'),
            ),
            const SizedBox(width: 12),
            ElevatedButton.icon(
              onPressed: () => _updateState(() { _provisioningError = ''; _wizardStep = 3; }),
              icon: const Icon(Icons.refresh),
              label: const Text('Try Again'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildWizardNav(dynamic colors, { VoidCallback? onBack, VoidCallback? onNext }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        if (onBack != null)
          OutlinedButton.icon(
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back, size: 16),
            label: const Text('Back'),
          )
        else
          const SizedBox(),
        if (onNext != null)
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            ),
            onPressed: onNext,
            icon: const Icon(Icons.arrow_forward, size: 16),
            label: const Text('Next', style: TextStyle(fontWeight: FontWeight.bold)),
          )
        else
          const SizedBox(),
      ],
    );
  }

  // Onboarding wizard helpers
  Widget _buildFormSectionHeader(String title, IconData icon) {
    final colors = context.appColors;
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: colors.primary.withOpacity(0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, color: colors.primary, size: 18),
        ),
        const SizedBox(width: 12),
        Text(
          title,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  Widget _buildOnboardingReport() {
    final colors = context.appColors;
    final res = _provisioningResult!;
    final String? resetLink = res['passwordResetLink']?.toString();
    final String cliCommand = res['postProvisionCliCommand'] ?? '';

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: colors.success.withOpacity(0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.success.withOpacity(0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.check_circle, color: colors.success, size: 28),
              const SizedBox(width: 12),
              Text(
                'Onboarding Successful!',
                style: TextStyle(color: colors.success, fontSize: 20, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 20),
          _buildReportRow('Client ID', res['clientId'] ?? ''),
          _buildReportRow('Project ID', res['projectId'] ?? ''),
          _buildReportRow('Branch ID', res['branchId'] ?? ''),
          _buildReportRow('Subscription Expiry', res['subscriptionEndDate'] ?? ''),
          const SizedBox(height: 20),
          
          if (resetLink != null && resetLink.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.warning.withOpacity(0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.warning.withOpacity(0.5)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.key, color: colors.warning, size: 20),
                      const SizedBox(width: 8),
                      Text(
                        'Admin Password Setup Link',
                        style: TextStyle(
                          color: colors.warning,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Share this link securely with the new admin. It lets them set their own password. Expires in 1 hour.',
                    style: TextStyle(color: colors.textSecondary, fontSize: 12, height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: colors.surfaceSubtle,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            resetLink,
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.copy, size: 18),
                          tooltip: 'Copy reset link',
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: resetLink));
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Password setup link copied to clipboard')),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
          ],

          if (cliCommand.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.primary.withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.primary.withOpacity(0.35)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.terminal, color: colors.primary, size: 20),
                      const SizedBox(width: 8),
                      Text(
                        'One-Time Post-Provision Step',
                        style: TextStyle(
                          color: colors.primary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Run this command in your local terminal to deploy Firestore security rules and indexes to the client\'s project:',
                    style: TextStyle(color: colors.textSecondary, fontSize: 12, height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: SelectableText(
                            cliCommand,
                            style: const TextStyle(
                              color: Colors.greenAccent,
                              fontFamily: 'monospace',
                              fontSize: 11,
                              height: 1.4,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          icon: const Icon(Icons.copy, color: Colors.greenAccent, size: 18),
                          tooltip: 'Copy command',
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: cliCommand));
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('CLI command copied to clipboard')),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
          ],

          const Divider(),
          const SizedBox(height: 16),
          Center(
            child: Wrap(
              spacing: 16,
              runSpacing: 16,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: () {
                    final buffer = StringBuffer();
                    buffer.writeln('Zayka Client Credentials');
                    buffer.writeln('------------------------');
                    buffer.writeln('Client ID: ${res['clientId']}');
                    buffer.writeln('Project ID: ${res['projectId']}');
                    buffer.writeln('Branch ID: ${res['branchId']}');
                    if (resetLink != null && resetLink.isNotEmpty) {
                      buffer.writeln('Password Setup Link: $resetLink');
                    }
                    if (cliCommand.isNotEmpty) {
                      buffer.writeln('Rules Deploy Command: $cliCommand');
                    }
                    Clipboard.setData(ClipboardData(text: buffer.toString()));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('All credentials copied to clipboard')),
                    );
                  },
                  icon: const Icon(Icons.copy_all),
                  label: const Text('Copy All Credentials'),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.primary,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () {
                    _updateState(() {
                      _provisioningResult = null;
                      _wizardStep = 0;
                    });
                  },
                  icon: const Icon(Icons.add),
                  label: const Text('Onboard Another Client', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReportRow(String label, String value) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(label, style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold)),
          ),
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    value,
                    style: TextStyle(color: colors.textPrimary, fontFamily: label == 'Client ID' ? 'monospace' : null),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.copy, size: 16),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: value));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('$label copied to clipboard')),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyDashboardState() {
    final colors = context.appColors;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: colors.primary.withOpacity(0.08),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.tune, size: 64, color: colors.primary),
          ),
          const SizedBox(height: 20),
          Text(
            'Select Client to Edit Settings',
            style: TextStyle(color: colors.textPrimary, fontSize: 20, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            'Select a database client from the sidebar, or onboard a new client database.',
            style: TextStyle(color: colors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildClientDetailsEditor(DocumentSnapshot doc) {
    final colors = context.appColors;
    final data = doc.data() as Map<String, dynamic>;

    final String clientId = data['clientId'] ?? '';
    final String projectId = data['projectId'] ?? '';
    final String businessName = data['businessName'] ?? '';
    final String status = data['status'] ?? 'active';
    final String tier = data['tier'] ?? 'elite';
    final String industryStr = data['industry'] ?? 'food';
    final Timestamp? expiryTs = data['subscriptionExpires'];
    final DateTime expiryDate = expiryTs?.toDate() ?? DateTime.now().add(const Duration(days: 365));
    final Map<String, dynamic> customOverrides = 
        data['customFeatureOverrides'] != null ? Map<String, dynamic>.from(data['customFeatureOverrides']) : {};

    return SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      businessName,
                      style: TextStyle(color: colors.textPrimary, fontSize: 28, fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Client ID: $clientId | Project ID: $projectId',
                      style: TextStyle(color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: () => _uploadCertificateJson(clientId, projectId),
                icon: const Icon(Icons.vpn_key),
                label: const Text('Service Account (Option B)'),
              ),
            ],
          ),
          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 20),
          
          _ClientSettingsCard(
            initialTier: tier,
            initialIndustry: industryStr,
            initialExpiry: expiryDate,
            initialStatus: status,
            initialOverrides: customOverrides,
            onSave: (selectedTier, selectedIndustry, selectedExpiry, selectedStatus, selectedOverrides) {
              _pushSubscriptionUpdate(clientId, projectId, selectedTier, selectedIndustry, selectedExpiry, selectedStatus, selectedOverrides);
            },
          ),
        ],
      ),
    );
  }

  /// Resets all wizard fields and opens the onboarding modal.
  void _showOnboardingModal() {
    // Reset all Step 0 state
    _accountMode              = 'same_account';
    _firebaseProjectsList     = [];
    _selectedDropdownProjectId= '';
    _serviceAccountJsonText   = '';
    _projectAccessVerified    = false;
    _accessVerifyError        = '';
    // Reset Step 1
    _projectIdController.clear();
    _businessNameController.clear();
    _adminNameController.clear();
    _adminEmailController.clear();
    _adminPhoneController.clear();
    _branchNameController.text = 'Main Branch';
    _branchCityController.text = 'Doha';
    _clientAddressController.clear();
    _clientWebsiteController.clear();
    _branchCountry = 'QA';
    // Reset Step 2
    _recaptchaController.clear();
    _selectedTier         = 'elite';
    _selectedIndustry     = IndustryType.food;
    _enableRiders         = true;
    _selectedDurationDays = 365;
    _selectedCurrency     = 'QAR';
    // Reset Step 3
    _wizardStep           = 0;
    _isProvisioning       = false;
    _provisioningStepIndex= 0;
    _provisioningResult   = null;
    _provisioningError    = '';

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final colors = context.appColors;
        return Dialog(
          backgroundColor: colors.surfaceRaised,
          insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
          child: ConstrainedBox(
            constraints: ResponsiveHelper.dialogConstraints(
              dialogContext,
              maxWidth: 900,
              maxHeight: 780,
              insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
            ),
            child: StatefulBuilder(
              builder: (ctx, setModalState) {
                _modalSetState = setModalState;
                return Column(
                  children: [
                    // Header
                    Container(
                      padding: const EdgeInsets.fromLTRB(28, 22, 16, 16),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: colors.border)),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: colors.primary.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(Icons.rocket_launch, color: colors.primary, size: 22),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Provision New Client', style: TextStyle(color: colors.textPrimary, fontSize: 20, fontWeight: FontWeight.w900)),
                                Text('Industry-grade in-app database provisioning', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
                              ],
                            ),
                          ),
                          if (!_isProvisioning)
                            IconButton(
                              icon: Icon(Icons.close, color: colors.textSecondary),
                              onPressed: () {
                                _modalSetState = null;
                                Navigator.pop(dialogContext);
                              },
                            ),
                        ],
                      ),
                    ),
                    // Body
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(28),
                        child: _buildOnboardingForm(),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    ).then((_) {
      _modalSetState = null;
    });
  }

  // ─── Utility String Label Mappers (Original) ───

  String _tierLabel(String tier) {
    switch (tier.trim().toLowerCase()) {
      case 'basic':
        return 'Zayka Basic';
      case 'intermediate':
        return 'Zayka Plus';
      case 'elite':
        return 'Zayka Elite';
      case 'custom':
        return 'Custom Plan';
      default:
        return tier.toUpperCase();
    }
  }

  IconData _presetIcon(String preset) {
    switch (preset) {
      case 'basic':
        return Icons.star_border;
      case 'intermediate':
        return Icons.star_half;
      case 'elite':
        return Icons.star;
      default:
        return Icons.layers;
    }
  }

  String _presetLabel(String preset) {
    switch (preset) {
      case 'basic':
        return 'Apply Basic';
      case 'intermediate':
        return 'Apply Plus';
      case 'elite':
        return 'Apply Elite';
      default:
        return 'Apply $preset';
    }
  }

  int _enabledFeatureCount(Map<String, dynamic> features) {
    int count = 0;
    features.forEach((key, value) {
      if (value is Map) {
        value.forEach((subKey, subVal) {
          if (subVal == true) count++;
        });
      }
    });
    return count;
  }

  Future<void> _showConfigChangedNotice() {
    return showAppErrorDialog(
      context,
      Exception(
        'Feature settings changed in another tab or device. Review the latest config and try again.',
      ),
      title: 'Notice',
    );
  }

  Future<bool?> _showPresetPreview(
    String presetName,
    List<AppFeatureChange> changes,
  ) {
    final colors = context.appColors;
    final prettyName = _presetLabel(presetName);
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surfaceRaised,
        title: Text(
          'Apply $prettyName?',
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: SizedBox(
          width: 520,
          child: changes.isEmpty
              ? Text(
                  'No changes are needed. The current feature map already matches this preset.',
                  style: TextStyle(color: colors.textSecondary),
                )
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 360),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: changes.length,
                    separatorBuilder: (_, __) => Divider(color: colors.border),
                    itemBuilder: (_, index) {
                      final change = changes[index];
                      final label = change.subFeature == null
                          ? '${change.module}.enabled'
                          : '${change.module}.${change.subFeature}';
                      return Row(
                        children: [
                          Expanded(
                            child: Text(
                              label,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Text(
                            '${change.oldValue ? 'ON' : 'OFF'} → ${change.newValue ? 'ON' : 'OFF'}',
                            style: TextStyle(
                              color: change.newValue
                                  ? colors.success
                                  : colors.danger,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Apply Preset'),
          ),
        ],
      ),
    );
  }

  Future<void> _showCompareDialog(AppFeatureService service) async {
    final colors = context.appColors;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surfaceRaised,
        title: Text(
          'Compare Current Tier',
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: SizedBox(
          width: 640,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: AppFeatureService.presets.keys.map((preset) {
              final changes = service.previewPreset(preset);
              final enabledCount = _enabledFeatureCount(
                service.effectivePreset(preset),
              );
              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: colors.border),
                ),
                child: Row(
                  children: [
                    Icon(_presetIcon(preset), color: colors.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _presetLabel(preset).replaceFirst('Apply ', ''),
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${changes.length} change(s) from current • $enabledCount enabled feature switches',
                            style: TextStyle(color: colors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: changes.isEmpty
                          ? null
                          : () {
                              Navigator.of(dialogContext).pop();
                              _applyPreset(service, preset);
                            },
                      child: const Text('Review'),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<(String, String)?> _showCustomTierDialog(
    AppFeatureService service,
  ) async {
    final colors = context.appColors;
    final nameController = TextEditingController(
      text: service.customTierName.trim().isEmpty
          ? 'Custom Tier'
          : service.customTierName.trim(),
    );
    final descriptionController = TextEditingController(
      text: service.customTierDescription,
    );
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surfaceRaised,
        title: Text(
          'Save Custom Tier',
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                maxLength: 60,
                decoration: const InputDecoration(
                  labelText: 'Custom tier name',
                  hintText: 'Example: Zayka Pro Custom',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descriptionController,
                minLines: 2,
                maxLines: 4,
                maxLength: 240,
                decoration: const InputDecoration(
                  labelText: 'Description',
                  hintText: 'Optional note for this client tier',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final name = nameController.text.trim();
              if (name.isEmpty) return;
              Navigator.of(dialogContext).pop(
                (name, descriptionController.text.trim()),
              );
            },
            child: const Text('Save Custom Tier'),
          ),
        ],
      ),
    );
    nameController.dispose();
    descriptionController.dispose();
    return result;
  }

  Future<Map<String, dynamic>?> _showTierTemplateDialog(
    AppFeatureService service,
    String presetName,
  ) async {
    final colors = context.appColors;
    var draft = AppFeatureService.normalizeFeatureMap(
      service.effectivePreset(presetName),
    );

    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          void setFeature(
            AppFeatureModule module,
            bool value, {
            String? subFeature,
          }) {
            final moduleMap =
                Map<String, dynamic>.from(draft[module.key] as Map);
            if (subFeature == null) {
              moduleMap['enabled'] = value;
              for (final sub in module.subFeatures) {
                moduleMap[sub.key] = value;
              }
            } else {
              moduleMap[subFeature] = value;
            }
            draft = Map<String, dynamic>.from(draft)..[module.key] = moduleMap;
            setDialogState(() {});
          }

          return AlertDialog(
            backgroundColor: colors.surfaceRaised,
            title: Text(
              'Edit ${_tierLabel(presetName)} Template',
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w900,
              ),
            ),
            content: SizedBox(
              width: 760,
              height: 620,
              child: Column(
                children: [
                  _buildNoticeBanner(
                    icon: Icons.layers,
                    title: 'Template editor',
                    body:
                        'These switches define what this tier enables when applied.',
                    color: colors.info,
                  ),
                  const SizedBox(height: 14),
                  Expanded(
                    child: ListView.separated(
                      itemCount: service.modules.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (_, index) {
                        final module = service.modules[index];
                        final moduleMap =
                            Map<String, dynamic>.from(draft[module.key] as Map);
                        final moduleEnabled = moduleMap['enabled'] == true;
                        return Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: colors.surface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: colors.border),
                          ),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          module.label,
                                          style: TextStyle(
                                            color: colors.textPrimary,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          module.description,
                                          style: TextStyle(
                                            color: colors.textSecondary,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Switch(
                                    value: moduleEnabled,
                                    onChanged: (value) =>
                                        setFeature(module, value),
                                  ),
                                ],
                              ),
                              if (moduleEnabled) ...[
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 10,
                                  children: [
                                    for (final sub in module.subFeatures)
                                      Container(
                                        width: 330,
                                        padding: const EdgeInsets.all(12),
                                        decoration: BoxDecoration(
                                          color: colors.surfaceSubtle,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border:
                                              Border.all(color: colors.border),
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    sub.label,
                                                    style: TextStyle(
                                                      color: colors.textPrimary,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    sub.description,
                                                    maxLines: 2,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      color: colors.textMuted,
                                                      fontSize: 11,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            Switch(
                                              value: moduleMap[sub.key] == true,
                                              onChanged: (value) => setFeature(
                                                module,
                                                value,
                                                subFeature: sub.key,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              ElevatedButton.icon(
                icon: const Icon(Icons.save),
                label: const Text('Review & Save'),
                onPressed: () {
                  final errors = AppFeatureService.validatePresetMap(draft);
                  if (errors.isNotEmpty) {
                    showAppErrorDialog(
                      dialogContext,
                      Exception('Template is invalid: ${errors.join(', ')}'),
                      title: 'Notice',
                    );
                    return;
                  }
                  Navigator.of(dialogContext).pop(draft);
                },
              ),
            ],
          );
        },
      ),
    );
  }

  Future<bool?> _showTemplatePreview({
    required String title,
    required String body,
    required List<AppFeatureChange> changes,
    required String confirmLabel,
    required String emptyMessage,
    bool danger = false,
  }) {
    final colors = context.appColors;
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surfaceRaised,
        title: Text(
          title,
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: SizedBox(
          width: 560,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(body, style: TextStyle(color: colors.textSecondary)),
              const SizedBox(height: 14),
              if (changes.isEmpty)
                Text(emptyMessage, style: TextStyle(color: colors.textMuted))
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 360),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: changes.length,
                    separatorBuilder: (_, __) => Divider(color: colors.border),
                    itemBuilder: (_, index) {
                      final change = changes[index];
                      final label = change.subFeature == null
                          ? '${change.module}.enabled'
                          : '${change.module}.${change.subFeature}';
                      return Row(
                        children: [
                          Expanded(
                            child: Text(
                              label,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Text(
                            '${change.oldValue ? 'ON' : 'OFF'} -> ${change.newValue ? 'ON' : 'OFF'}',
                            style: TextStyle(
                              color: change.newValue
                                  ? colors.success
                                  : colors.danger,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: danger
                ? ElevatedButton.styleFrom(
                    backgroundColor: colors.danger,
                    foregroundColor: Colors.white,
                  )
                : null,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  Widget _buildNoticeBanner({
    required IconData icon,
    required String title,
    required String body,
    required Color color,
  }) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  body,
                  style: TextStyle(color: colors.textSecondary, height: 1.3),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// Stateful client settings control widget
class _ClientSettingsCard extends StatefulWidget {
  final String initialTier;
  final String initialIndustry;
  final DateTime initialExpiry;
  final String initialStatus;
  final Map<String, dynamic> initialOverrides;
  final Function(String tier, String industry, DateTime expiry, String status, Map<String, dynamic> overrides) onSave;

  const _ClientSettingsCard({
    required this.initialTier,
    required this.initialIndustry,
    required this.initialExpiry,
    required this.initialStatus,
    required this.initialOverrides,
    required this.onSave,
  });

  @override
  State<_ClientSettingsCard> createState() => _ClientSettingsCardState();
}

class _ClientSettingsCardState extends State<_ClientSettingsCard> {
  late String _tier;
  late String _industry;
  late DateTime _expiry;
  late String _status;
  late Map<String, dynamic> _overrides;

  static const Map<String, List<String>> _featureModules = {
    'pos': ['qr_ordering','floor_management','table_reservations','kitchen_display','bulk_orders','delivery_orders','split_billing','cash_register'],
    'orders': ['order_history','manual_assignment'],
    'delivery': ['riders','manual_assignment','sendit_integration'],
    'inventory': ['stock_management','waste_tracking','stocktake','central_kitchen','actual_vs_theoretical','global_stock_visibility'],
    'supply_chain': ['purchase_orders','suppliers','ingredients','recipes'],
    'finance': ['expenses','payroll','wallet'],
    'promotions': ['coupons','combo_meals','promo_sales','customer_outreach'],
    'reports': ['sales_report','finance_report','operations_report'],
    'human_resources': ['staff_management','attendance','leave_management'],
    'settings': ['aggregator_settings','theme_settings','timing_management','branch_management','menu_management','table_management','ingredients_recipes'],
    'ai': ['ask_qore','ai_insights','ai_reorder','ai_trending'],
  };

  @override
  void initState() {
    super.initState();
    _tier = widget.initialTier;
    _industry = widget.initialIndustry;
    _expiry = widget.initialExpiry;
    _status = widget.initialStatus;
    _overrides = Map<String, dynamic>.from(widget.initialOverrides);
  }

  @override
  void didUpdateWidget(covariant _ClientSettingsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTier != widget.initialTier ||
        oldWidget.initialIndustry != widget.initialIndustry ||
        oldWidget.initialExpiry != widget.initialExpiry ||
        oldWidget.initialStatus != widget.initialStatus) {
      setState(() {
        _tier = widget.initialTier;
        _industry = widget.initialIndustry;
        _expiry = widget.initialExpiry;
        _status = widget.initialStatus;
        _overrides = Map<String, dynamic>.from(widget.initialOverrides);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Subscription & Settings Control', style: TextStyle(color: colors.textPrimary, fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 20),
          Text('Industry Type', style: TextStyle(color: colors.textSecondary, fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          IndustryPickerWidget(
            selected: IndustryTypeExtension.fromId(_industry),
            onChanged: (val) => setState(() => _industry = val.id),
            compact: true,
            showCapabilities: true,
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _tier,
                  decoration: const InputDecoration(labelText: 'Feature Tier'),
                  items: const [
                    DropdownMenuItem(value: 'basic', child: Text('Basic Tier')),
                    DropdownMenuItem(value: 'intermediate', child: Text('Intermediate Tier')),
                    DropdownMenuItem(value: 'elite', child: Text('Elite Tier')),
                  ],
                  onChanged: (val) => setState(() => _tier = val ?? 'elite'),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _status,
                  decoration: const InputDecoration(labelText: 'Client Status'),
                  items: const [
                    DropdownMenuItem(value: 'active', child: Text('Active')),
                    DropdownMenuItem(value: 'trial', child: Text('Trial Mode')),
                    DropdownMenuItem(value: 'suspended', child: Text('Suspended')),
                    DropdownMenuItem(value: 'cancelled', child: Text('Cancelled')),
                  ],
                  onChanged: (val) => setState(() => _status = val ?? 'active'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: InputDatePickerFormField(
                  initialDate: _expiry,
                  firstDate: DateTime.now().subtract(const Duration(days: 365)),
                  lastDate: DateTime.now().add(const Duration(days: 3650)),
                  onDateSubmitted: (date) => setState(() => _expiry = date),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: TextButton.icon(
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _expiry,
                      firstDate: DateTime.now().subtract(const Duration(days: 365)),
                      lastDate: DateTime.now().add(const Duration(days: 3650)),
                    );
                    if (picked != null) {
                      setState(() => _expiry = picked);
                    }
                  },
                  icon: const Icon(Icons.calendar_today),
                  label: Text('Select Expiry: ${DateFormat('yyyy-MM-dd').format(_expiry)}'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          ExpansionTile(
            title: Text('Advanced Feature Overrides', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold)),
            subtitle: Text('Manually toggle specific features on or off regardless of the base tier.', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
            children: _featureModules.entries.map((module) {
              return ExpansionTile(
                title: Text(module.key.toUpperCase(), style: TextStyle(color: colors.textPrimary)),
                children: module.value.map((subFeature) {
                  final overrideMap = _overrides[module.key] as Map<String, dynamic>?;
                  final overrideValue = overrideMap?[subFeature] as bool?;
                  return SwitchListTile(
                    title: Text(subFeature.replaceAll('_', ' ')),
                    subtitle: Text(overrideValue == null ? 'Inherits from tier' : (overrideValue ? 'Forced ON' : 'Forced OFF')),
                    value: overrideValue ?? false,
                    onChanged: (val) {
                      setState(() {
                        if (_overrides[module.key] == null) _overrides[module.key] = <String, dynamic>{};
                        if (overrideValue == null) {
                          _overrides[module.key][subFeature] = true;
                        } else if (overrideValue == true) {
                          _overrides[module.key][subFeature] = false;
                        } else {
                          // cycle back to null
                          _overrides[module.key].remove(subFeature);
                          if ((_overrides[module.key] as Map).isEmpty) {
                            _overrides.remove(module.key);
                          }
                        }
                      });
                    },
                    secondary: IconButton(
                      icon: Icon(Icons.clear, color: overrideValue == null ? Colors.transparent : colors.primary),
                      onPressed: overrideValue == null ? null : () {
                        setState(() {
                          _overrides[module.key]?.remove(subFeature);
                          if ((_overrides[module.key] as Map).isEmpty) {
                            _overrides.remove(module.key);
                          }
                        });
                      },
                    ),
                  );
                }).toList(),
              );
            }).toList(),
          ),
          const SizedBox(height: 28),
          Center(
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(minimumSize: const Size(260, 50)),
              onPressed: () async {
                final confirmed = await showDialog<bool>(
                  context: context,
                  builder: (dialogContext) {
                    final colors = context.appColors;
                    return AlertDialog(
                      backgroundColor: colors.surfaceRaised,
                      title: Text(
                        'Push Settings Changes?',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      content: const Text(
                        'Are you sure you want to push these subscription and feature changes to the client database? This will immediately update access for all active users.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(dialogContext).pop(false),
                          child: const Text('Cancel'),
                        ),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: colors.primary,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => Navigator.of(dialogContext).pop(true),
                          child: const Text('Confirm Push'),
                        ),
                      ],
                    );
                  },
                );
                if (confirmed == true) {
                  widget.onSave(_tier, _industry, _expiry, _status, _overrides);
                }
              },
              icon: const Icon(Icons.sync),
              label: const Text('Push Changes to Client Database'),
            ),
          ),
        ],
      ),
    );
  }
}
