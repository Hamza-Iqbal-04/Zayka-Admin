import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../main.dart';
import '../../services/core/app_feature_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/web_download.dart';

class AppControlPanelScreen extends StatefulWidget {
  const AppControlPanelScreen({super.key});

  @override
  State<AppControlPanelScreen> createState() => _AppControlPanelScreenState();
}

class _AppControlPanelScreenState extends State<AppControlPanelScreen> {
  final Set<String> _busyKeys = {};
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> _auditDocs = [];
  String _selectedPanel = 'features';
  String _auditActionFilter = 'all';
  String _auditModuleFilter = 'all';
  DocumentSnapshot<Map<String, dynamic>>? _lastAuditDoc;
  bool _auditLoading = false;
  bool _auditEndReached = false;

  bool _isBusy(String key) => _busyKeys.contains(key);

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
                    icon: Icons.layers_rounded,
                    title: 'Template editor',
                    body:
                        'These switches define what this tier enables when applied. Existing business data is not deleted by template changes.',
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
                icon: const Icon(Icons.save_rounded),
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

  Future<void> _showConfigChangedNotice() {
    return showAppErrorDialog(
      context,
      Exception(
        'Feature settings changed in another tab or device. Review the latest config and try again.',
      ),
      title: 'Notice',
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

  @override
  Widget build(BuildContext context) {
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
            SliverToBoxAdapter(child: _buildHeader(context, service)),
            if (service.lastError != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                  child: _buildNoticeBanner(
                    icon: Icons.cloud_off_rounded,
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
                    icon: Icons.wifi_off_rounded,
                    title: 'Offline mode',
                    body: 'Feature changes require internet connection.',
                    color: colors.warning,
                  ),
                ),
              ),
            SliverToBoxAdapter(child: _buildPanelSelector(service)),
            if (_selectedPanel == 'logs')
              SliverToBoxAdapter(child: _buildLogsPanel(service))
            else if (_selectedPanel == 'templates')
              SliverToBoxAdapter(child: _buildTierTemplatesPanel(service))
            else ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                  child: _buildSubscriptionControlCard(context, service),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
                sliver: SliverList.separated(
                  itemCount: service.modules.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 16),
                  itemBuilder: (context, index) {
                    return _buildModuleCard(service, service.modules[index]);
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, AppFeatureService service) {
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
                    color: colors.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(Icons.tune_rounded, color: colors.primary),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Zayka Feature Control',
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
                    color: colors.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: colors.primary.withValues(alpha: 0.25),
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
              icon: Icons.warning_amber_rounded,
              title: 'Changes apply immediately',
              body:
                  'Feature flags hide app entry points for every connected non-dev user. Business data is never deleted by toggles.',
              color: colors.warning,
            ),
            if (tierWarnings.isNotEmpty) ...[
              const SizedBox(height: 12),
              _buildNoticeBanner(
                icon: Icons.info_outline_rounded,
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
                _presetButton(service, 'basic'),
                _presetButton(service, 'intermediate'),
                _presetButton(service, 'elite'),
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
                      : const Icon(Icons.edit_note_rounded),
                  label: const Text('Save Custom Tier'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _showCompareDialog(service),
                  icon: const Icon(Icons.compare_arrows_rounded),
                  label: const Text('Compare Tiers'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _presetButton(AppFeatureService service, String preset) {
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

  Widget _buildPanelSelector(AppFeatureService service) {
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
            _panelButton('features', 'Features', Icons.tune_rounded),
            _panelButton('templates', 'Tier Templates', Icons.layers_rounded),
            _panelButton('logs', 'Logs', Icons.receipt_long_rounded),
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

  Widget _panelButton(String panel, String label, IconData icon) {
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
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.35)),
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

  Widget _buildModuleCard(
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
              enabled ? colors.border : colors.warning.withValues(alpha: 0.45),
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
                        child: _buildSubFeatureTile(service, module, sub),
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

  Widget _buildSubFeatureTile(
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

  Widget _buildTierTemplatesPanel(AppFeatureService service) {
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
            icon: Icons.layers_rounded,
            title: 'Editable tier templates',
            body:
                'Basic, Intermediate, and Elite can be customized here. Applying a tier uses its saved template. Custom remains a one-off live override.',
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
                      child: _buildTierTemplateCard(service, preset),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildTierTemplateCard(
    AppFeatureService service,
    String preset,
  ) {
    final colors = context.appColors;
    final template = service.effectivePreset(preset);
    final customized = service.isTierTemplateCustomized(preset);
    final active = service.activeTier == preset;
    final saving = _isBusy('template-save:$preset');
    final resetting = _isBusy('template-reset:$preset');
    final applying = _isBusy('preset:$preset');
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color:
              active ? colors.primary.withValues(alpha: 0.45) : colors.border,
        ),
        boxShadow: colors.panelShadow(blur: 18, y: 8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(_presetIcon(preset), color: colors.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _tierLabel(preset),
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${_enabledFeatureCount(template)} enabled switches',
                      style: TextStyle(color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              _statusPill(
                customized ? 'Customized' : 'Factory',
                customized ? colors.warning : colors.success,
              ),
            ],
          ),
          if (active) ...[
            const SizedBox(height: 12),
            _statusPill('Currently active', colors.primary),
          ],
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              ElevatedButton.icon(
                onPressed: service.isOffline || service.isSaving || saving
                    ? null
                    : () => _editTierTemplate(service, preset),
                icon: saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.edit_rounded),
                label: const Text('Edit Template'),
              ),
              OutlinedButton.icon(
                onPressed: service.isOffline || service.isSaving || applying
                    ? null
                    : () => _applyPreset(service, preset),
                icon: applying
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.playlist_add_check_rounded),
                label: const Text('Apply Tier'),
              ),
              OutlinedButton.icon(
                onPressed: service.isOffline || service.isSaving || resetting
                    ? null
                    : () => _resetTierTemplate(service, preset),
                icon: resetting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.restore_rounded),
                label: const Text('Reset to Factory'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statusPill(String label, Color color) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.32)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: colors.textPrimary,
          fontSize: 12,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }

  Widget _buildLogsPanel(AppFeatureService service) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildAuditLogCard(),
          const SizedBox(height: 16),
          _buildDiagnosticsCard(service),
        ],
      ),
    );
  }

  Widget _buildAuditLogCard() {
    final colors = context.appColors;
    final filteredDocs = _filteredAuditDocs();
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 18, y: 8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.history_rounded, color: colors.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Feature Audit History',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: _auditDocs.isEmpty ? null : _exportAuditCsv,
                icon: const Icon(Icons.download_rounded),
                label: const Text('Export CSV'),
              ),
              const SizedBox(width: 10),
              ElevatedButton.icon(
                onPressed:
                    _auditLoading ? null : () => _loadAuditLogs(reset: true),
                icon: _auditLoading
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.onPrimary,
                        ),
                      )
                    : const Icon(Icons.refresh_rounded),
                label: const Text('Refresh'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildAuditFilters(),
          const SizedBox(height: 14),
          if (_auditLoading && _auditDocs.isEmpty)
            const SizedBox(
              height: 96,
              child: Center(child: CircularProgressIndicator()),
            )
          else if (filteredDocs.isEmpty)
            _buildEmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'No audit logs loaded',
              body:
                  'Refresh logs or clear filters. Feature changes will appear here after the first write.',
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: filteredDocs.length,
              separatorBuilder: (_, __) => Divider(color: colors.border),
              itemBuilder: (_, index) => _buildAuditRow(filteredDocs[index]),
            ),
          const SizedBox(height: 14),
          Row(
            children: [
              Text(
                '${filteredDocs.length} visible • ${_auditDocs.length} loaded',
                style: TextStyle(color: colors.textMuted, fontSize: 12),
              ),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: _auditLoading || _auditEndReached
                    ? null
                    : () => _loadAuditLogs(),
                icon: const Icon(Icons.expand_more_rounded),
                label: Text(_auditEndReached ? 'End Reached' : 'Load More'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAuditFilters() {
    final colors = context.appColors;
    final actions = const [
      'all',
      'toggle',
      'preset_apply',
      'custom_tier_save',
      'custom_tier_rename',
      'metadata_update',
    ];
    final modules = [
      'all',
      ...AppFeatureService.featureModules.map((module) => module.key),
    ];
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        _filterDropdown(
          label: 'Action',
          value: _auditActionFilter,
          values: actions,
          onChanged: (value) =>
              setState(() => _auditActionFilter = value ?? 'all'),
        ),
        _filterDropdown(
          label: 'Module',
          value: _auditModuleFilter,
          values: modules,
          onChanged: (value) =>
              setState(() => _auditModuleFilter = value ?? 'all'),
        ),
        TextButton.icon(
          onPressed: () {
            setState(() {
              _auditActionFilter = 'all';
              _auditModuleFilter = 'all';
            });
          },
          icon: const Icon(Icons.filter_alt_off_rounded),
          label: const Text('Clear Filters'),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: colors.info.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.info.withValues(alpha: 0.25)),
          ),
          child: Text(
            'Logs are dev-only and never appear in the user notification bell.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }

  Widget _filterDropdown({
    required String label,
    required String value,
    required List<String> values,
    required ValueChanged<String?> onChanged,
  }) {
    final colors = context.appColors;
    return SizedBox(
      width: 220,
      child: DropdownButtonFormField<String>(
        value: values.contains(value) ? value : 'all',
        decoration: InputDecoration(labelText: label),
        dropdownColor: colors.surfaceRaised,
        items: values
            .map(
              (item) => DropdownMenuItem(
                value: item,
                child: Text(_titleize(item)),
              ),
            )
            .toList(),
        onChanged: onChanged,
      ),
    );
  }

  Widget _buildAuditRow(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final colors = context.appColors;
    final data = doc.data();
    final action = _stringValue(data['action'], fallback: 'unknown');
    final changedBy = _stringValue(data['changedBy'], fallback: 'unknown');
    final changedAt = _dateValue(data['changedAt']);
    final summary = _stringValue(
      data['changesSummary'],
      fallback: _fallbackChangeSummary(data),
    );
    final revisionBefore = _intValue(data['revisionBefore']);
    final revisionAfter = _intValue(data['revisionAfter']);
    final tierBefore = _stringValue(data['activeTierBefore'], fallback: '-');
    final tierAfter = _stringValue(data['activeTierAfter'], fallback: '-');
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(_auditIcon(action), color: colors.primary, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _titleize(action),
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    _smallPill('Rev $revisionBefore → $revisionAfter'),
                    if (tierBefore != tierAfter)
                      _smallPill(
                          '${_titleize(tierBefore)} → ${_titleize(tierAfter)}'),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  summary,
                  style: TextStyle(color: colors.textSecondary, height: 1.3),
                ),
                const SizedBox(height: 5),
                Text(
                  '$changedBy • ${changedAt == null ? 'Unknown time' : DateFormat('d MMM, h:mm a').format(changedAt)}',
                  style: TextStyle(color: colors.textMuted, fontSize: 12),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Copy log details',
            onPressed: () => _copyAuditLog(data),
            icon: Icon(Icons.copy_rounded, color: colors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _smallPill(String text) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors.border),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: colors.textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _buildDiagnosticsCard(AppFeatureService service) {
    final colors = context.appColors;
    return ValueListenableBuilder<int>(
      valueListenable: service.diagnosticRevision,
      builder: (context, _, __) {
        final logs = service.diagnosticLogs;
        return Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: colors.border),
            boxShadow: colors.panelShadow(blur: 18, y: 8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.terminal_rounded, color: colors.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Local Feature Diagnostics',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  Text(
                    '${logs.length} event(s)',
                    style: TextStyle(color: colors.textMuted, fontSize: 12),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (logs.isEmpty)
                _buildEmptyState(
                  icon: Icons.terminal_outlined,
                  title: 'No diagnostics yet',
                  body:
                      'Feature-service cache, listener, and write events appear here.',
                )
              else
                ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: logs.take(30).length,
                  separatorBuilder: (_, __) => Divider(color: colors.border),
                  itemBuilder: (_, index) {
                    final log = logs[index];
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            _diagnosticIcon(log.level),
                            color: _diagnosticColor(log.level),
                            size: 18,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  log.message,
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                if (log.details.trim().isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Text(
                                      log.details,
                                      style: TextStyle(
                                        color: colors.textSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                const SizedBox(height: 3),
                                Text(
                                  DateFormat('d MMM, h:mm:ss a')
                                      .format(log.timestamp),
                                  style: TextStyle(
                                    color: colors.textMuted,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildEmptyState({
    required IconData icon,
    required String title,
    required String body,
  }) {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        children: [
          Icon(icon, color: colors.textMuted, size: 30),
          const SizedBox(height: 8),
          Text(
            title,
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            body,
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textSecondary),
          ),
        ],
      ),
    );
  }

  Future<void> _loadAuditLogs({bool reset = false}) async {
    if (_auditLoading) return;
    setState(() => _auditLoading = true);
    try {
      Query<Map<String, dynamic>> query = FirebaseFirestore.instance
          .collection(AppFeatureService.auditCollection)
          .orderBy('changedAt', descending: true)
          .limit(50);
      if (!reset && _lastAuditDoc != null) {
        query = query.startAfterDocument(_lastAuditDoc!);
      }
      final snap = await query.get();
      if (!mounted) return;
      setState(() {
        if (reset) {
          _auditDocs.clear();
          _auditEndReached = false;
        }
        _auditDocs.addAll(snap.docs);
        if (snap.docs.isNotEmpty) {
          _lastAuditDoc = snap.docs.last;
        }
        if (snap.docs.length < 50) {
          _auditEndReached = true;
        }
      });
    } catch (e) {
      if (mounted) {
        await showAppErrorDialog(
          context,
          Exception('Could not load feature audit logs. $e'),
          title: 'Notice',
        );
      }
    } finally {
      if (mounted) setState(() => _auditLoading = false);
    }
  }

  List<QueryDocumentSnapshot<Map<String, dynamic>>> _filteredAuditDocs() {
    return _auditDocs.where((doc) {
      final data = doc.data();
      final action = _stringValue(data['action']).toLowerCase();
      final module = _stringValue(data['module']).toLowerCase();
      final actionMatch =
          _auditActionFilter == 'all' || action == _auditActionFilter;
      final moduleMatch =
          _auditModuleFilter == 'all' || module == _auditModuleFilter;
      return actionMatch && moduleMatch;
    }).toList();
  }

  Future<void> _copyAuditLog(Map<String, dynamic> data) async {
    await Clipboard.setData(
      ClipboardData(text: const JsonEncoder.withIndent('  ').convert(data)),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Feature log copied.')),
    );
  }

  void _exportAuditCsv() {
    final rows = <List<dynamic>>[
      [
        'changed_at',
        'changed_by',
        'action',
        'module',
        'revision_before',
        'revision_after',
        'active_tier_before',
        'active_tier_after',
        'changed_count',
        'summary',
      ],
      for (final doc in _filteredAuditDocs())
        [
          _dateValue(doc.data()['changedAt'])?.toIso8601String() ?? '',
          _stringValue(doc.data()['changedBy']),
          _stringValue(doc.data()['action']),
          _stringValue(doc.data()['module']),
          _intValue(doc.data()['revisionBefore']),
          _intValue(doc.data()['revisionAfter']),
          _stringValue(doc.data()['activeTierBefore']),
          _stringValue(doc.data()['activeTierAfter']),
          _intValue(doc.data()['changedCount']),
          _stringValue(doc.data()['changesSummary'],
              fallback: _fallbackChangeSummary(doc.data())),
        ],
    ];
    final csv = const ListToCsvConverter().convert(rows);
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    downloadCsvBytes(utf8.encode(csv), 'app_feature_audit_$stamp.csv');
  }

  String _fallbackChangeSummary(Map<String, dynamic> data) {
    final changes = data['changes'];
    if (changes is! Iterable) return 'Feature metadata updated';
    final labels = changes.take(8).map((entry) {
      if (entry is! Map) return 'Unknown change';
      final module = _stringValue(entry['module'], fallback: 'unknown');
      final sub = _stringValue(entry['subFeature']);
      final oldValue = entry['oldValue'] == true;
      final newValue = entry['newValue'] == true;
      return '${sub.isEmpty ? '$module.enabled' : '$module.$sub'} ${oldValue ? 'ON' : 'OFF'} -> ${newValue ? 'ON' : 'OFF'}';
    }).toList();
    return labels.isEmpty ? 'Feature metadata updated' : labels.join(', ');
  }

  int _enabledFeatureCount(Map<String, dynamic> raw) {
    var count = 0;
    for (final module in AppFeatureService.featureModules) {
      final moduleMap = raw[module.key];
      if (moduleMap is! Map) continue;
      if (moduleMap['enabled'] == true) count++;
      for (final sub in module.subFeatures) {
        if (moduleMap[sub.key] == true) count++;
      }
    }
    return count;
  }

  DateTime? _dateValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    return DateTime.tryParse(value?.toString() ?? '');
  }

  int _intValue(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  String _stringValue(dynamic value, {String fallback = ''}) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? fallback : text;
  }

  IconData _auditIcon(String action) {
    return switch (action) {
      'preset_apply' => Icons.layers_rounded,
      'tier_template_save' || 'tier_template_reset' => Icons.layers_rounded,
      'custom_tier_save' || 'custom_tier_rename' => Icons.edit_note_rounded,
      'toggle' => Icons.toggle_on_rounded,
      _ => Icons.receipt_long_rounded,
    };
  }

  IconData _diagnosticIcon(String level) {
    return switch (level) {
      'error' => Icons.error_outline_rounded,
      'warning' => Icons.warning_amber_rounded,
      _ => Icons.info_outline_rounded,
    };
  }

  Color _diagnosticColor(String level) {
    final colors = context.appColors;
    return switch (level) {
      'error' => colors.danger,
      'warning' => colors.warning,
      _ => colors.info,
    };
  }

  String _titleize(String value) {
    final text = value.trim();
    if (text.isEmpty) return 'All';
    return text
        .split('_')
        .where((part) => part.isNotEmpty)
        .map((part) => part[0].toUpperCase() + part.substring(1))
        .join(' ');
  }

  String _presetLabel(String preset) {
    switch (preset) {
      case 'basic':
        return 'Apply Basic';
      case 'intermediate':
        return 'Apply Intermediate';
      case 'elite':
        return 'Apply Elite';
      default:
        return 'Apply ${preset.trim()}';
    }
  }

  String _tierLabel(String tier) {
    switch (tier) {
      case 'basic':
        return 'Basic Tier';
      case 'intermediate':
        return 'Intermediate Tier';
      case 'elite':
        return 'Elite Tier';
      default:
        return 'Custom Tier';
    }
  }

  IconData _presetIcon(String preset) {
    switch (preset) {
      case 'basic':
        return Icons.layers_outlined;
      case 'intermediate':
        return Icons.workspace_premium_outlined;
      case 'elite':
        return Icons.diamond_outlined;
      default:
        return Icons.tune_rounded;
    }
  }

  Widget _buildSubscriptionControlCard(
    BuildContext context,
    AppFeatureService service,
  ) {
    final colors = context.appColors;
    final hasDate = service.subscriptionEndDate != null;
    final isExpired = service.isSubscriptionExpired;
    final isExpiringSoon = service.isSubscriptionExpiringSoon;

    Color statusColor;
    String statusText;
    IconData statusIcon;

    if (!hasDate) {
      statusColor = colors.success;
      statusText = 'Active (Unlimited)';
      statusIcon = Icons.all_inclusive_rounded;
    } else if (isExpired) {
      statusColor = colors.danger;
      statusText = 'Expired';
      statusIcon = Icons.error_outline_rounded;
    } else if (isExpiringSoon) {
      statusColor = colors.warning;
      statusText = 'Expiring Soon';
      statusIcon = Icons.warning_amber_rounded;
    } else {
      statusColor = colors.success;
      statusText = 'Active';
      statusIcon = Icons.check_circle_outline_rounded;
    }

    final dateText = hasDate
        ? DateFormat('d MMM yyyy').format(service.subscriptionEndDate!)
        : 'None (Lifetime Plan)';

    final daysRemaining = service.subscriptionDaysRemaining;
    final daysText = daysRemaining != null
        ? '$daysRemaining day(s) remaining'
        : 'Unlimited access';

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 16, y: 6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(statusIcon, color: statusColor, size: 22),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'Client Subscription Status',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: statusColor.withValues(alpha: 0.35),
                          width: 1,
                        ),
                      ),
                      child: Text(
                        statusText.toUpperCase(),
                        style: TextStyle(
                          color: statusColor,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'End Date: $dateText • $daysText',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Changing the subscription end date simulates the expiring warnings or lockouts instantly across the system.',
                  style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 11.5,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () => _manageSubscriptionDialog(context, service),
            icon: const Icon(Icons.calendar_month_rounded, size: 16),
            label: const Text(
              'Manage License',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _manageSubscriptionDialog(
    BuildContext context,
    AppFeatureService service,
  ) async {
    final colors = context.appColors;
    DateTime? selectedDate = service.subscriptionEndDate;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final hasDate = selectedDate != null;
            final readableDate = hasDate
                ? DateFormat('d MMMM yyyy').format(selectedDate!)
                : 'Lifetime / No Expiration';

            return AlertDialog(
              backgroundColor: colors.surfaceRaised,
              title: Text(
                'Manage Client Subscription',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w900,
                ),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Define the license end date for the active tenant. A warning banner will trigger 7 days before, and total access will block immediately after this date.',
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 13,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 20),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.border),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.calendar_today_rounded,
                          color: colors.primary,
                          size: 20,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Subscription End Date',
                                style: TextStyle(
                                  color: colors.textMuted,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                readableDate,
                                style: TextStyle(
                                  color: colors.textPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: () async {
                            final picked = await showDatePicker(
                              context: context,
                              initialDate: selectedDate ??
                                  DateTime.now().add(const Duration(days: 30)),
                              firstDate: DateTime.now()
                                  .subtract(const Duration(days: 365)),
                              lastDate: DateTime.now()
                                  .add(const Duration(days: 3650)),
                            );
                            if (picked != null) {
                              setDialogState(() {
                                // Set to 23:59:59 of the selected date so it doesn't expire prematurely at midnight
                                selectedDate = DateTime(picked.year,
                                    picked.month, picked.day, 23, 59, 59);
                              });
                            }
                          },
                          child: const Text('Change'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (hasDate)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: colors.danger,
                        ),
                        onPressed: () {
                          setDialogState(() {
                            selectedDate = null;
                          });
                        },
                        icon: const Icon(Icons.remove_circle_outline_rounded,
                            size: 16),
                        label: const Text('Remove Expiration (Lifetime)'),
                      ),
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.primary,
                    foregroundColor: colors.onPrimary,
                  ),
                  onPressed: () async {
                    Navigator.of(dialogContext).pop();
                    const busyKey = 'subscription-update';
                    setState(() => _busyKeys.add(busyKey));
                    try {
                      await service.updateSubscriptionEndDate(selectedDate);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content:
                              Text('Subscription settings saved successfully!'),
                          backgroundColor: Colors.green,
                        ),
                      );
                    } catch (e) {
                      if (!context.mounted) return;
                      showAppErrorDialog(
                        context,
                        e,
                        title: 'Subscription Error',
                      );
                    } finally {
                      if (mounted) {
                        setState(() => _busyKeys.remove(busyKey));
                      }
                    }
                  },
                  child: const Text('Save Settings'),
                ),
              ],
            );
          },
        );
      },
    );
  }
}
