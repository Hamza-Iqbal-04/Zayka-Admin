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
import '../../theme/app_theme_tokens.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../settings/TermsAndConditionsScreen.dart';
import '../../Models/industry_model.dart';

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

  // Onboarding Wizard state
  final _formKey = GlobalKey<FormState>();
  final _projectIdController = TextEditingController();
  final _businessNameController = TextEditingController();
  final _adminNameController = TextEditingController();
  final _adminEmailController = TextEditingController();
  final _adminPhoneController = TextEditingController();
  final _recaptchaController = TextEditingController();
  final _clientWebsiteController = TextEditingController();
  final _clientAddressController = TextEditingController();
  final _branchNameController = TextEditingController(text: 'Main Branch');
  bool _acceptedTerms = false;

  String _selectedTier = 'elite';
  IndustryType _selectedIndustry = IndustryType.food;
  int _selectedDurationDays = 365;
  String _selectedCurrency = 'QAR';
  String _branchCity = 'Doha';
  String _branchCountry = 'QA';
  bool _enableRiders = true;

  bool _isProvisioning = false;
  List<String> _provisioningLogs = [];
  Map<String, dynamic>? _provisioningResult;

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
    super.dispose();
  }

  // ─── SaaS Registry Cloud Call Actions ───

  Future<void> _startProvisioning() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isProvisioning = true;
      _provisioningLogs = ['Starting provisioning sequence...'];
      _provisioningResult = null;
    });

    try {
      final functions = FirebaseFunctions.instanceFor(region: 'us-central1');
      final result = await functions
          .httpsCallable(
            'onboardClient',
            options: HttpsCallableOptions(
              timeout: const Duration(minutes: 8),
            ),
          )
          .call({
        'projectId': _projectIdController.text.trim().toLowerCase(),
        'name': _businessNameController.text.trim(),
        'adminEmail': _adminEmailController.text.trim(),
        'adminName': _adminNameController.text.trim(),
        'adminPhone': _adminPhoneController.text.trim(),
        'tier': _selectedTier,
        'industry': _selectedIndustry.id,
        'enableRiders': _enableRiders,
        'subscriptionDays': _selectedDurationDays,
        'branchCity': _branchCity,
        'branchCountry': _branchCountry,
        'currency': _selectedCurrency,
        'recaptchaKey': _recaptchaController.text.trim(),
        'website': _clientWebsiteController.text.trim(),
        'address': _clientAddressController.text.trim(),
        'branchName': _branchNameController.text.trim(),
      });

      final Map<String, dynamic> responseData = Map<String, dynamic>.from(result.data);
      setState(() {
        _provisioningLogs.add('Client provisioned successfully!');
        _provisioningResult = responseData;
        _isProvisioning = false;
      });

      // ─── Full form reset after success ───
      // Fix #10: reset every field so the next onboarding starts completely clean
      _projectIdController.clear();
      _businessNameController.clear();
      _adminNameController.clear();
      _adminEmailController.clear();
      _adminPhoneController.clear();
      _recaptchaController.clear();
      _clientWebsiteController.clear();
      _clientAddressController.clear();
      _branchNameController.text = 'Main Branch';
      setState(() {
        _acceptedTerms        = false;
        _selectedTier         = 'elite';
        _selectedIndustry     = IndustryType.food;
        _selectedDurationDays = 365;
        _selectedCurrency     = 'QAR';
        _branchCity           = 'Doha';
        _branchCountry        = 'QA';
        _enableRiders         = true;
      });
    } catch (e) {
      setState(() {
        _isProvisioning = false;
        _provisioningLogs.add('Onboarding failed: $e');
      });
      if (mounted) {
        showAppErrorDialog(context, e, title: 'Provisioning Error');
      }
    }
  }

  Future<void> _pushSubscriptionUpdate(
    String clientId,
    String projectId,
    String tier,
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
        'subscriptionExpiresMs': expiryDate.millisecondsSinceEpoch,
        'status': status,
        'customFeatureMap': overrides.isNotEmpty ? overrides : null,
      });

      nav.pop();
      scaffoldMsg.showSnackBar(
        const SnackBar(content: Text('Subscription successfully updated & database synced.')),
      );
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
        if (mounted) {
          showAppErrorDialog(context, Exception('Upload failed: $e'), title: 'Upload Failed');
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
        setState(() => _auditEndReached = true);
      } else {
        setState(() {
          _auditDocs.addAll(snap.docs as Iterable<QueryDocumentSnapshot<Map<String, dynamic>>>);
          _lastAuditDoc = snap.docs.last;
          if (snap.docs.length < 20) {
            _auditEndReached = true;
          }
        });
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, e, title: 'Logs Error');
      }
    } finally {
      setState(() => _auditLoading = false);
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
                  _buildProvisioningProgress()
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
                    children: module.subFeatures.map((sub) {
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
    final enabled = service.isSubFeatureEnabled(module.key, sub.key);
    final busyKey = '${module.key}:${sub.key}';
    final busy = _isBusy(busyKey);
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
                  sub.label,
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

  Widget _buildOnboardingForm() {
    final colors = context.appColors;

    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section 1: Business Profile
          _buildFormSectionHeader('1. Business Profile', Icons.business),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _businessNameController,
                  decoration: const InputDecoration(
                    labelText: 'Business Name',
                    hintText: 'e.g. Zayka Restaurant & Cafe',
                    prefixIcon: Icon(Icons.storefront),
                  ),
                  validator: (val) => val == null || val.trim().isEmpty ? 'Please enter business name' : null,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: TextFormField(
                  controller: _projectIdController,
                  decoration: const InputDecoration(
                    labelText: 'Firebase Project ID',
                    hintText: 'e.g. zayka-alrayyan-prod',
                    prefixIcon: Icon(Icons.cloud_circle),
                  ),
                  validator: (val) {
                    if (val == null || val.trim().isEmpty) return 'Please enter project ID';
                    if (!RegExp(r'^[a-z0-9-]{6,30}$').hasMatch(val.trim())) {
                      return 'Must be lowercase, 6-30 characters, and hyphens only';
                    }
                    return null;
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _clientWebsiteController,
                  decoration: const InputDecoration(
                    labelText: 'Client Website (Optional)',
                    hintText: 'e.g. www.clientcafe.com',
                    prefixIcon: Icon(Icons.language),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: TextFormField(
                  controller: _clientAddressController,
                  decoration: const InputDecoration(
                    labelText: 'Physical Address (Optional)',
                    hintText: 'e.g. Al Rayyan, Doha, Qatar',
                    prefixIcon: Icon(Icons.location_on),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 28),

          // Section 2: Owner Profile
          _buildFormSectionHeader('2. Owner Profile', Icons.person),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _adminNameController,
                  decoration: const InputDecoration(
                    labelText: 'Owner Admin Name',
                    hintText: 'e.g. Jatin Singh',
                    prefixIcon: Icon(Icons.person_outline),
                  ),
                  validator: (val) => val == null || val.trim().isEmpty ? 'Please enter owner name' : null,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: TextFormField(
                  controller: _adminEmailController,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Owner Admin Email',
                    hintText: 'e.g. admin@zayka.com',
                    prefixIcon: Icon(Icons.mail_outline),
                  ),
                  validator: (val) {
                    if (val == null || val.trim().isEmpty) return 'Please enter admin email';
                    // Fix #3: Proper email format validation
                    final emailRegex = RegExp(
                      r'^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$',
                    );
                    if (!emailRegex.hasMatch(val.trim())) {
                      return 'Please enter a valid email address';
                    }
                    return null;
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _adminPhoneController,
                  decoration: const InputDecoration(
                    labelText: 'Owner Phone Number (Optional)',
                    hintText: 'e.g. +97455667788',
                    prefixIcon: Icon(Icons.phone_iphone),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _selectedCurrency,
                  decoration: const InputDecoration(
                    labelText: 'Local Currency',
                    prefixIcon: Icon(Icons.payments_outlined),
                  ),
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
                  onChanged: (val) => setState(() => _selectedCurrency = val ?? 'QAR'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 28),

          // Section 3: Subscription Plan Details
          _buildFormSectionHeader('3. Plan & Configuration', Icons.card_membership),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _selectedTier,
                  decoration: const InputDecoration(
                    labelText: 'Subscription Tier Preset',
                    prefixIcon: Icon(Icons.card_membership),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'basic', child: Text('Basic Tier')),
                    DropdownMenuItem(value: 'intermediate', child: Text('Intermediate Tier')),
                    DropdownMenuItem(value: 'elite', child: Text('Elite Tier')),
                  ],
                  onChanged: (val) => setState(() => _selectedTier = val ?? 'elite'),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: DropdownButtonFormField<int>(
                  value: _selectedDurationDays,
                  decoration: const InputDecoration(
                    labelText: 'Subscription Duration',
                    prefixIcon: Icon(Icons.date_range),
                  ),
                  items: const [
                    DropdownMenuItem(value: 30, child: Text('Trial - 30 Days')),
                    DropdownMenuItem(value: 90, child: Text('Quarterly - 90 Days')),
                    DropdownMenuItem(value: 180, child: Text('Semi-Annual - 180 Days')),
                    DropdownMenuItem(value: 365, child: Text('Annual - 365 Days')),
                    DropdownMenuItem(value: 730, child: Text('Biennial - 730 Days')),
                  ],
                  onChanged: (val) => setState(() => _selectedDurationDays = val ?? 365),
                ),
              ),
            ],
          ),
          if (_selectedTier == 'basic') ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<IndustryType>(
                    value: _selectedIndustry,
                    decoration: const InputDecoration(
                      labelText: 'Business Industry (Basic Tier Only)',
                      prefixIcon: Icon(Icons.storefront_outlined),
                      helperText: 'Determines pre-configured features and labels.',
                    ),
                    items: IndustryType.values.map((industry) {
                      return DropdownMenuItem(
                        value: industry,
                        child: Text(industry.label),
                      );
                    }).toList(),
                    onChanged: (val) => setState(() => _selectedIndustry = val ?? IndustryType.food),
                  ),
                ),
              ],
            ),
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
                onChanged: (val) => setState(() => _enableRiders = val),
                activeColor: colors.primary,
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _recaptchaController,
                  decoration: const InputDecoration(
                    labelText: 'reCAPTCHA Site Key (Optional)',
                    hintText: 'Enter site key to enable security features',
                    prefixIcon: Icon(Icons.security),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: TextFormField(
                  controller: _branchNameController,
                  decoration: const InputDecoration(
                    labelText: 'Branch Name',
                    hintText: 'e.g. Main Branch',
                    prefixIcon: Icon(Icons.store),
                  ),
                  validator: (val) => val == null || val.trim().isEmpty ? 'Please enter a branch name' : null,
                ),
              ),
            ],
          ),
          const SizedBox(height: 28),

          // Section 4: Legal / Terms
          _buildFormSectionHeader('4. Verification & Agreement', Icons.gavel),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.border),
            ),
            child: CheckboxListTile(
              value: _acceptedTerms,
              onChanged: (val) => setState(() => _acceptedTerms = val ?? false),
              title: Row(
                children: [
                  Text(
                    'I confirm the client accepts the ',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  InkWell(
                    onTap: () {
                      showDialog(
                        context: context,
                        builder: (context) => Dialog(
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                          clipBehavior: Clip.antiAlias,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 800, maxHeight: 800),
                            child: const TermsAndConditionsScreen(),
                          ),
                        ),
                      );
                    },
                    child: Text(
                      'Zayka Platform Agreement',
                      style: TextStyle(
                        color: colors.primary,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                ],
              ),
              subtitle: Text(
                'By checking this box, you confirm that you have presented the Terms and Conditions to the client and they have formally accepted them.',
                style: TextStyle(color: colors.textSecondary, fontSize: 12),
              ),
              activeColor: colors.primary,
              controlAffinity: ListTileControlAffinity.leading,
            ),
          ),
          const SizedBox(height: 36),

          Center(
            child: SizedBox(
              width: 340,
              height: 54,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _acceptedTerms ? colors.primary : Colors.grey,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _acceptedTerms ? _startProvisioning : null,
                icon: const Icon(Icons.rocket_launch),
                label: const Text('Provision Client Database', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
              ),
            ),
          ),
        ],
      ),
    );
  }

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

  Widget _buildProvisioningProgress() {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: colors.primary),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  'Provisioning client database setup... This may take up to 30 seconds.',
                  style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const LinearProgressIndicator(),
          const SizedBox(height: 20),
          Text('Activity Log:', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Container(
            height: 180,
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(8),
            ),
            child: ListView.builder(
              itemCount: _provisioningLogs.length,
              itemBuilder: (context, index) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    _provisioningLogs[index],
                    style: const TextStyle(fontFamily: 'monospace', color: Colors.greenAccent, fontSize: 12),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOnboardingReport() {
    final colors = context.appColors;
    final res = _provisioningResult!;
    final String? resetLink = res['passwordResetLink']?.toString();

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
          // ─── Password Reset Link ───────────────────────────────────────────
          // Fix #11: Show the Firebase reset link instead of a temp password.
          // This link lets the client admin set their own password securely.
          if (resetLink != null && resetLink.isNotEmpty) ...
            [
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
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11,
                              ),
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
                                const SnackBar(
                                  content: Text('Password setup link copied to clipboard'),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ]
          else ...
            [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.warning.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, color: colors.warning, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'No reset link generated. Ask the client admin to use "Forgot Password" on the login screen to set their password.',
                        style: TextStyle(color: colors.textSecondary, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
          const Divider(),
          const SizedBox(height: 16),
          Text(
            'Copy and store the Client ID and reset link before closing this window.',
            style: TextStyle(color: colors.textSecondary, fontSize: 13, height: 1.35),
          ),
          const SizedBox(height: 24),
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
                    setState(() {
                      _provisioningResult = null;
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
            initialExpiry: expiryDate,
            initialStatus: status,
            initialOverrides: customOverrides,
            onSave: (selectedTier, selectedExpiry, selectedStatus, selectedOverrides) {
              _pushSubscriptionUpdate(clientId, projectId, selectedTier, selectedExpiry, selectedStatus, selectedOverrides);
            },
          ),
        ],
      ),
    );
  }

  // Fix #4: Reset all form fields before opening the modal so stale data never carries over
  void _showOnboardingModal() {
    _projectIdController.clear();
    _businessNameController.clear();
    _adminNameController.clear();
    _adminEmailController.clear();
    _adminPhoneController.clear();
    _recaptchaController.clear();
    _clientWebsiteController.clear();
    _clientAddressController.clear();
    _branchNameController.text = 'Main Branch';
    setState(() {
      _acceptedTerms        = false;
      _selectedTier         = 'elite';
      _selectedDurationDays = 365;
      _selectedCurrency     = 'QAR';
      _branchCity           = 'Doha';
      _branchCountry        = 'QA';
      _provisioningResult   = null;
      _provisioningLogs     = [];
    });
    showDialog(
      context: context,
      builder: (dialogContext) {
        final colors = context.appColors;
        return Dialog(
          backgroundColor: colors.surfaceRaised,
          insetPadding: const EdgeInsets.all(40),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Provision New Client', style: TextStyle(color: colors.textPrimary, fontSize: 24, fontWeight: FontWeight.bold)),
                        IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(dialogContext)),
                      ],
                    ),
                    const SizedBox(height: 20),
                    _buildOnboardingForm(),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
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
  final DateTime initialExpiry;
  final String initialStatus;
  final Map<String, dynamic> initialOverrides;
  final Function(String tier, DateTime expiry, String status, Map<String, dynamic> overrides) onSave;

  const _ClientSettingsCard({
    required this.initialTier,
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
    _expiry = widget.initialExpiry;
    _status = widget.initialStatus;
    _overrides = Map<String, dynamic>.from(widget.initialOverrides);
  }

  @override
  void didUpdateWidget(covariant _ClientSettingsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTier != widget.initialTier ||
        oldWidget.initialExpiry != widget.initialExpiry ||
        oldWidget.initialStatus != widget.initialStatus) {
      setState(() {
        _tier = widget.initialTier;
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
                  widget.onSave(_tier, _expiry, _status, _overrides);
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
