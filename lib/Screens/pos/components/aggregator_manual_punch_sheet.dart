// lib/Screens/pos/components/aggregator_manual_punch_sheet.dart
// Industry-grade manual aggregator order punching dialog for POSPaymentDialog.
// Supports Talabat, Snoonu, Rafeeq, Keeta, Sendit, and any custom configured
// aggregator, with:
//   - Auto-loading per-platform dish prices from menu_items.channelPrices
//   - Per-item manual unit price override (preserving original POS price & COGS)
//   - Optional platform discount (invoice-total reconciliation)
//   - External order ID with live 24h duplicate-order check (when online)
//   - Delivery vs Self-Pickup toggle + Aggregator Rider vs Own Rider toggle
//   - Optional customer name/phone/address + kitchen notes
//   - Live commission / rider fee / net receivable preview (with manager override)
//   - Zero cash-drawer kick & zero snackbars (inline banners only)

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../constants.dart';
import '../../../services/aggregators/aggregator_service.dart';
import '../../../services/pos/pos_models.dart';
import '../../../services/pos/pos_money.dart';
import '../../../theme/app_theme_tokens.dart';

class AggregatorManualPunchSheet extends StatefulWidget {
  final List<PosCartItem> cartItems;
  final List<String> branchIds;
  final double existingOrderDiscountPercent;
  final String existingNotes;
  final String existingCustomerName;
  final String existingCustomerPhone;
  final String existingDeliveryAddress;
  final double existingDeliveryFee;
  final bool canOverrideCommission;

  const AggregatorManualPunchSheet({
    super.key,
    required this.cartItems,
    required this.branchIds,
    this.existingOrderDiscountPercent = 0.0,
    this.existingNotes = '',
    this.existingCustomerName = '',
    this.existingCustomerPhone = '',
    this.existingDeliveryAddress = '',
    this.existingDeliveryFee = 0.0,
    this.canOverrideCommission = false,
  });

  static Future<PosPayment?> show(
    BuildContext context, {
    required List<PosCartItem> cartItems,
    required List<String> branchIds,
    double existingOrderDiscountPercent = 0.0,
    String existingNotes = '',
    String existingCustomerName = '',
    String existingCustomerPhone = '',
    String existingDeliveryAddress = '',
    double existingDeliveryFee = 0.0,
    bool canOverrideCommission = false,
  }) {
    return showDialog<PosPayment>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AggregatorManualPunchSheet(
        cartItems: cartItems,
        branchIds: branchIds,
        existingOrderDiscountPercent: existingOrderDiscountPercent,
        existingNotes: existingNotes,
        existingCustomerName: existingCustomerName,
        existingCustomerPhone: existingCustomerPhone,
        existingDeliveryAddress: existingDeliveryAddress,
        existingDeliveryFee: existingDeliveryFee,
        canOverrideCommission: canOverrideCommission,
      ),
    );
  }

  @override
  State<AggregatorManualPunchSheet> createState() =>
      _AggregatorManualPunchSheetState();
}

class _AggregatorManualPunchSheetState
    extends State<AggregatorManualPunchSheet> {
  final _externalIdCtrl = TextEditingController();
  final _customerNameCtrl = TextEditingController();
  final _customerPhoneCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _deliveryFeeCtrl = TextEditingController();
  final _platformDiscountCtrl = TextEditingController();
  final _commissionPctCtrl = TextEditingController();

  final Map<String, TextEditingController> _itemPriceCtrls = {};
  final Map<String, Map<String, double>> _fetchedChannelPrices = {};
  final Map<String, Map<String, double>> _fetchedChannelCommissions = {};
  final Map<String, double> _manualItemOverrides = {};

  List<AggregatorConfig> _configs = const [];
  bool _loadingConfigs = true;
  bool _offlineFallback = false;
  String _selectedSourceKey = 'talabat';
  String _fulfillmentType = 'delivery'; // 'delivery' | 'pickup'
  String _riderMode = AggregatorService.riderModeAggregator;
  bool _autoApplyChannelPrices = true;
  bool _commissionOverridden = false;
  bool _checkingDuplicate = false;
  bool _duplicateFound = false;
  String? _duplicateMessage;
  bool _duplicateAcknowledged = false;
  String? _inlineError;
  Timer? _dupCheckDebounce;

  @override
  void initState() {
    super.initState();
    if (widget.existingCustomerName.isNotEmpty &&
        widget.existingCustomerName.toLowerCase() != 'walk-in customer') {
      _customerNameCtrl.text = widget.existingCustomerName;
    }
    _customerPhoneCtrl.text = widget.existingCustomerPhone;
    _addressCtrl.text = widget.existingDeliveryAddress;
    _notesCtrl.text = widget.existingNotes;
    _deliveryFeeCtrl.text = widget.existingDeliveryFee > 0
        ? widget.existingDeliveryFee.toStringAsFixed(2)
        : '';
    _platformDiscountCtrl.text = '';
    for (final item in widget.cartItems) {
      _itemPriceCtrls[item.lineId] = TextEditingController(
        text: item.price.toStringAsFixed(2),
      );
    }
    _loadConfigsAndMissingChannelPrices();
  }

  @override
  void dispose() {
    _dupCheckDebounce?.cancel();
    _externalIdCtrl.dispose();
    _customerNameCtrl.dispose();
    _customerPhoneCtrl.dispose();
    _addressCtrl.dispose();
    _notesCtrl.dispose();
    _deliveryFeeCtrl.dispose();
    _platformDiscountCtrl.dispose();
    _commissionPctCtrl.dispose();
    for (final ctrl in _itemPriceCtrls.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  String get _primaryBranchId =>
      widget.branchIds.isNotEmpty ? widget.branchIds.first.trim() : '';

  Future<void> _loadConfigsAndMissingChannelPrices() async {
    try {
      final allConfigs = await AggregatorService()
          .getConfigsOnce()
          .timeout(const Duration(seconds: 5));
      final usable = allConfigs.where((c) {
        if (!c.isActive) return false;
        if (_primaryBranchId.isNotEmpty && c.branchRates.isNotEmpty) {
          final rate = c.branchRates[_primaryBranchId];
          if (rate != null && !rate.isEnabled) return false;
        }
        return true;
      }).toList();
      if (!mounted) return;
      setState(() {
        _configs = usable.isNotEmpty ? usable : allConfigs;
        _offlineFallback = _configs.isEmpty;
        if (_configs.isNotEmpty) {
          final hasSelected = _configs.any(
            (c) =>
                AggregatorService.normalizeSource(c.sourceKey) ==
                _selectedSourceKey,
          );
          if (!hasSelected) {
            _selectedSourceKey =
                AggregatorService.normalizeSource(_configs.first.sourceKey);
          }
        }
        _loadingConfigs = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _offlineFallback = true;
        _loadingConfigs = false;
      });
    }

    // Backfill channelPrices and channelCommissions for any cart items loaded
    // from legacy orders that didn't carry them on the PosCartItem snapshot.
    final missingIds = widget.cartItems
        .where((i) =>
            (i.channelPrices.isEmpty || i.channelCommissions.isEmpty) &&
            i.productId.trim().isNotEmpty)
        .map((i) => i.productId.trim())
        .toSet();
    if (missingIds.isNotEmpty) {
      await Future.wait(missingIds.map((pid) async {
        try {
          final snap = await FirebaseFirestore.instance
              .collection(AppConstants.collectionMenuItems)
              .doc(pid)
              .get()
              .timeout(const Duration(seconds: 4));
          if (snap.exists && snap.data() != null) {
            final parsedPrices =
                PosCartItem.parseChannelPrices(snap.data()!['channelPrices']);
            if (parsedPrices.isNotEmpty) {
              _fetchedChannelPrices[pid] = parsedPrices;
            }
            final parsedComms = PosCartItem.parseChannelCommissions(
              snap.data()!['channelCommissions'],
            );
            if (parsedComms.isNotEmpty) {
              _fetchedChannelCommissions[pid] = parsedComms;
            }
          }
        } catch (_) {
          // Graceful offline fallback — keep base POS price & platform rate
        }
      }));
    }

    if (!mounted) return;
    _applyPlatformDefaults(resetManualOverrides: false);
  }

  List<({String sourceKey, String name, AggregatorConfig? config})>
      get _platformOptions {
    if (_configs.isNotEmpty) {
      return _configs
          .map((c) => (
                sourceKey: AggregatorService.normalizeSource(c.sourceKey),
                name: c.name,
                config: c,
              ))
          .toList(growable: false);
    }
    return AggregatorService.defaultAggregatorNames.entries
        .map((e) => (
              sourceKey: e.key,
              name: e.value,
              config: null as AggregatorConfig?,
            ))
        .toList(growable: false);
  }

  AggregatorConfig? get _selectedConfig {
    return AggregatorService.resolveConfigForSource(
      _selectedSourceKey,
      _configs,
      includeInactive: true,
    );
  }

  AggregatorBranchRate? get _selectedBranchRate {
    final cfg = _selectedConfig;
    if (cfg == null || _primaryBranchId.isEmpty) return null;
    final rate = cfg.branchRates[_primaryBranchId];
    return (rate != null && rate.isEnabled) ? rate : null;
  }

  String get _selectedDisplayName => AggregatorService.displayNameForSource(
        _selectedSourceKey,
        configs: _configs,
      );

  double? _autoChannelPriceFor(PosCartItem item, String sourceKey) {
    final direct = item.priceForChannel(sourceKey);
    if (direct != null && direct > 0) return direct;
    final fetched = _fetchedChannelPrices[item.productId.trim()];
    if (fetched != null && fetched.isNotEmpty) {
      final probe = item.copyWith(channelPrices: fetched);
      return probe.priceForChannel(sourceKey);
    }
    return null;
  }

  double? _dishCommissionOverrideFor(PosCartItem item, String sourceKey) {
    final direct = item.commissionForChannel(sourceKey);
    if (direct != null) return direct;
    final fetched = _fetchedChannelCommissions[item.productId.trim()];
    if (fetched != null && fetched.isNotEmpty) {
      final probe = item.copyWith(channelCommissions: fetched);
      return probe.commissionForChannel(sourceKey);
    }
    return null;
  }

  ({double percent, String sourceLabel, bool hasDishOverride, bool configured})
      _resolveOrderCommissionMeta(List<PosCartItem> effectiveItems) {
    final cfg = _selectedConfig;
    final rate = _selectedBranchRate;
    final hasBranchRate = rate != null && rate.hasAnyRate;
    final basePlatformPct =
        hasBranchRate ? rate.commissionPercent : (cfg?.commissionPercent ?? 0.0);
    final baseSourceLabel = hasBranchRate
        ? 'Branch Rate'
        : (cfg != null ? 'Aggregator Settings' : 'Not set in Settings');

    if (_commissionOverridden && widget.canOverrideCommission) {
      return (
        percent: _parseDouble(_commissionPctCtrl.text).clamp(0.0, 100.0),
        sourceLabel: 'Manual Override',
        hasDishOverride: false,
        configured: true,
      );
    }

    bool anyDishOverride = false;
    double weightedTotal = 0.0;
    double weightedComm = 0.0;
    for (final item in effectiveItems) {
      final lineTotal = item.subtotal;
      if (lineTotal <= 0) continue;
      final dishOverride = _dishCommissionOverrideFor(item, _selectedSourceKey);
      if (dishOverride != null) anyDishOverride = true;
      final pct = dishOverride ?? basePlatformPct;
      weightedTotal += lineTotal;
      weightedComm += lineTotal * pct;
    }
    if (anyDishOverride && weightedTotal > 0) {
      return (
        percent: (weightedComm / weightedTotal).clamp(0.0, 100.0),
        sourceLabel: 'Dish Override',
        hasDishOverride: true,
        configured: true,
      );
    }
    return (
      percent: basePlatformPct,
      sourceLabel: baseSourceLabel,
      hasDishOverride: false,
      configured: hasBranchRate || (cfg != null && cfg.commissionPercent > 0),
    );
  }

  void _applyPlatformDefaults({required bool resetManualOverrides}) {
    final cfg = _selectedConfig;
    final rate = _selectedBranchRate;
    final defaultRider = AggregatorService.normalizeRiderMode(
      rate?.riderMode ?? cfg?.riderMode ?? AggregatorService.riderModeAggregator,
    );

    setState(() {
      _riderMode = defaultRider;
      if (resetManualOverrides) {
        _manualItemOverrides.clear();
      }
      for (final item in widget.cartItems) {
        if (_manualItemOverrides.containsKey(item.lineId)) continue;
        final autoPrice = _autoApplyChannelPrices
            ? _autoChannelPriceFor(item, _selectedSourceKey)
            : null;
        final effective = autoPrice ?? item.price;
        final ctrl = _itemPriceCtrls[item.lineId];
        if (ctrl != null) {
          ctrl.text = effective.toStringAsFixed(2);
        }
      }
      if (!_commissionOverridden) {
        final effectiveItems = _buildEffectiveItems(onFlags: (_, __) {});
        final commMeta = _resolveOrderCommissionMeta(effectiveItems);
        _commissionPctCtrl.text = commMeta.percent.toStringAsFixed(1);
      }
    });
    _scheduleDuplicateCheck();
  }

  void _scheduleDuplicateCheck() {
    _dupCheckDebounce?.cancel();
    final extId = _externalIdCtrl.text.trim();
    if (extId.isEmpty || _primaryBranchId.isEmpty) {
      if (_duplicateFound || _duplicateMessage != null) {
        setState(() {
          _duplicateFound = false;
          _duplicateMessage = null;
          _duplicateAcknowledged = false;
        });
      }
      return;
    }
    _dupCheckDebounce = Timer(const Duration(milliseconds: 400), () {
      _checkDuplicateExternalId(extId);
    });
  }

  Future<void> _checkDuplicateExternalId(String extId) async {
    if (!mounted) return;
    setState(() {
      _checkingDuplicate = true;
      _duplicateFound = false;
      _duplicateMessage = null;
      _duplicateAcknowledged = false;
    });
    try {
      final since = DateTime.now().subtract(const Duration(hours: 24));
      final snap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .where('branchIds', arrayContains: _primaryBranchId)
          .where('aggregatorExternalOrderId', isEqualTo: extId)
          .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(since))
          .limit(3)
          .get()
          .timeout(const Duration(seconds: 4));
      if (!mounted || _externalIdCtrl.text.trim() != extId) return;
      final dup = snap.docs.where((d) {
        final data = d.data();
        final s = AggregatorService.sourceFromOrder(data);
        final status = (data['status'] ?? '').toString().toLowerCase();
        return s == _selectedSourceKey && status != 'cancelled';
      }).toList();
      if (dup.isNotEmpty) {
        setState(() {
          _duplicateFound = true;
          _duplicateMessage =
              'Possible duplicate: $_selectedDisplayName order #$extId was already punched in the last 24h.';
        });
      }
    } catch (_) {
      // Skip duplicate check cleanly offline or when index isn't present.
    } finally {
      if (mounted) setState(() => _checkingDuplicate = false);
    }
  }

  double _parseDouble(String raw) {
    final parsed = double.tryParse(raw.replaceAll(',', '').trim());
    if (parsed == null || !parsed.isFinite || parsed < 0) return 0.0;
    return parsed;
  }

  List<PosCartItem> _buildEffectiveItems({
    required void Function(bool usedAuto, bool usedManual) onFlags,
  }) {
    bool usedAuto = false;
    bool usedManual = false;
    final list = <PosCartItem>[];
    for (final item in widget.cartItems) {
      final autoPrice = _autoApplyChannelPrices
          ? _autoChannelPriceFor(item, _selectedSourceKey)
          : null;
      final manualPrice = _manualItemOverrides[item.lineId];
      double effectivePrice = item.price;
      String priceSource = 'pos_base';
      if (manualPrice != null) {
        effectivePrice = PosMoney.fromDouble(manualPrice).toDouble();
        priceSource = 'manual_override';
        usedManual = true;
      } else if (autoPrice != null && autoPrice > 0) {
        effectivePrice = autoPrice;
        priceSource = 'channel_auto';
        usedAuto = true;
      }
      final fetchedPrices = _fetchedChannelPrices[item.productId.trim()];
      final fetchedComms = _fetchedChannelCommissions[item.productId.trim()];
      list.add(item.copyWith(
        price: effectivePrice,
        channelPrices:
            item.channelPrices.isNotEmpty ? item.channelPrices : fetchedPrices,
        channelCommissions: item.channelCommissions.isNotEmpty
            ? item.channelCommissions
            : fetchedComms,
        originalPosPrice: item.price,
        priceSource: priceSource,
      ));
    }
    onFlags(usedAuto, usedManual);
    return list;
  }

  ({
    List<PosCartItem> items,
    double subtotal,
    double discount,
    double exclusiveTax,
    double deliveryFee,
    double grossTotal,
    AggregatorOrderCharge charge,
    bool usedAuto,
    bool usedManual,
  }) _computePreview() {
    bool usedAuto = false;
    bool usedManual = false;
    final items = _buildEffectiveItems(
      onFlags: (a, m) {
        usedAuto = a;
        usedManual = m;
      },
    );
    final sub = items.fold<PosMoney>(
      PosMoney.zero(),
      (acc, i) => acc + PosMoney.fromDouble(i.subtotal),
    );
    final orderPctDisc = widget.existingOrderDiscountPercent > 0
        ? PosMoney.fromDouble(
            sub.toDouble() * (widget.existingOrderDiscountPercent / 100),
          )
        : PosMoney.zero();
    final manualPlatformDisc =
        PosMoney.fromDouble(_parseDouble(_platformDiscountCtrl.text));
    final totalDisc = (orderPctDisc + manualPlatformDisc).toDouble() >
            sub.toDouble()
        ? sub
        : (orderPctDisc + manualPlatformDisc);
    final netAfterDisc = (sub - totalDisc).clampZero();
    final ratio = sub.isPositive
        ? (netAfterDisc.toDouble() / sub.toDouble()).clamp(0.0, 1.0)
        : 1.0;
    final rawExclTax = items.fold<PosMoney>(
      PosMoney.zero(),
      (acc, i) => !i.isTaxInclusive && i.taxPercent > 0
          ? acc + PosMoney.fromDouble(i.lineTaxAmount)
          : acc,
    );
    final exclTax = PosMoney.fromDouble(rawExclTax.toDouble() * ratio);
    final deliveryFee = _fulfillmentType == 'delivery'
        ? PosMoney.fromDouble(_parseDouble(_deliveryFeeCtrl.text))
        : PosMoney.zero();
    final grossTotal = (netAfterDisc + exclTax + deliveryFee).clampZero();

    final cfg = _selectedConfig;
    final commMeta = _resolveOrderCommissionMeta(items);
    final commissionPct = commMeta.percent;

    final effectiveRiderMode = _fulfillmentType == 'pickup'
        ? AggregatorService.riderModeAggregator
        : _riderMode;

    final charge = AggregatorService.calculateOrderCharge(
      {
        'totalAmount': grossTotal.toDouble(),
        'source': _selectedSourceKey,
        'isAggregatorOrder': true,
        'aggregatorName': _selectedDisplayName,
        'aggregatorRiderMode': effectiveRiderMode,
        'usingAggregatorRider':
            effectiveRiderMode == AggregatorService.riderModeAggregator,
        'aggregatorCommissionPercent': commissionPct,
        if (_fulfillmentType == 'pickup') 'aggregatorRiderFee': 0.0,
        if (_fulfillmentType == 'pickup') 'riderRatePerDelivery': 0.0,
        if (widget.branchIds.isNotEmpty) 'branchIds': widget.branchIds,
      },
      config: cfg,
      configs: _configs,
    );

    return (
      items: items,
      subtotal: sub.toDouble(),
      discount: totalDisc.toDouble(),
      exclusiveTax: exclTax.toDouble(),
      deliveryFee: deliveryFee.toDouble(),
      grossTotal: grossTotal.toDouble(),
      charge: charge,
      usedAuto: usedAuto,
      usedManual: usedManual,
    );
  }

  void _confirm() {
    final preview = _computePreview();
    if (preview.grossTotal <= 0) {
      setState(() {
        _inlineError =
            'Order total must be greater than zero. Adjust dish prices or platform discount.';
      });
      return;
    }
    if (_duplicateFound && !_duplicateAcknowledged) {
      setState(() {
        _inlineError =
            'This external order ID appears already punched. Confirm the duplicate checkbox to proceed.';
      });
      return;
    }
    final defaultName = '$_selectedDisplayName Customer';
    final effectiveRiderMode = _fulfillmentType == 'pickup'
        ? AggregatorService.riderModeAggregator
        : _riderMode;
    final details = PosAggregatorPaymentDetails(
      sourceKey: _selectedSourceKey,
      displayName: _selectedDisplayName,
      aggregatorId: _selectedConfig?.id ?? _selectedSourceKey,
      riderMode: effectiveRiderMode,
      fulfillmentType: _fulfillmentType,
      externalOrderId: _externalIdCtrl.text.trim(),
      customerName: _customerNameCtrl.text.trim().isNotEmpty
          ? _customerNameCtrl.text.trim()
          : defaultName,
      customerPhone: _customerPhoneCtrl.text.trim(),
      deliveryAddress: _addressCtrl.text.trim(),
      kitchenNotes: _notesCtrl.text.trim(),
      deliveryFee: preview.deliveryFee,
      platformDiscount: _parseDouble(_platformDiscountCtrl.text),
      commissionPercent: preview.charge.commissionPercent,
      commissionAmount: preview.charge.commissionPercentAmount,
      fixedCommission: preview.charge.commissionPerOrderAmount,
      aggregatorRiderFee: preview.charge.aggregatorRiderFee,
      ownRiderCost: preview.charge.ownRiderCost,
      totalDeduction: preview.charge.totalAggregatorDeduction,
      grossOrderAmount: preview.grossTotal,
      netReceivable: preview.charge.netReceivableFromAggregator,
      netAfterOwnRiderCost: preview.charge.netAfterOwnRiderCost,
      overriddenItems: preview.items,
      usedChannelAutoPrice: preview.usedAuto,
      usedManualPriceOverride: preview.usedManual,
      commissionOverridden: _commissionOverridden,
      duplicateAcknowledged: _duplicateAcknowledged,
    );

    final extTag = details.externalOrderId.isNotEmpty
        ? ' #${details.externalOrderId}'
        : '';
    final payment = PosPayment(
      method: details.sourceKey,
      label: '${details.displayName}$extTag',
      amount: preview.grossTotal,
      change: 0.0,
      appliedAmount: preview.grossTotal,
      taxAmount: preview.exclusiveTax > 0 ? preview.exclusiveTax : null,
      aggregatorDetails: details,
    );
    Navigator.of(context).pop(payment);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final preview = _computePreview();
    final curr = AppConstants.currencySymbol.trim();

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: colors.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820, maxHeight: 760),
        child: Column(
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF6F00).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.hub_rounded,
                      color: Color(0xFFFF6F00),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Manual Aggregator Order',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: colors.textPrimary,
                          ),
                        ),
                        Text(
                          'Auto-loads platform dish prices, commissions & analytics attribution. Excluded from cash drawer.',
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: colors.border),

            // Body
            Expanded(
              child: _loadingConfigs
                  ? const Center(child: CircularProgressIndicator())
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_offlineFallback)
                            _banner(
                              colors.warning,
                              'Using default aggregator list (offline or unconfigured). Verify commission % before saving.',
                              Icons.cloud_off_rounded,
                            ),
                          if (_inlineError != null)
                            _banner(
                              colors.danger,
                              _inlineError!,
                              Icons.error_outline_rounded,
                            ),

                          // 1. Platform selector
                          Text(
                            'Platform',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: colors.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: _platformOptions.map((opt) {
                              final selected =
                                  opt.sourceKey == _selectedSourceKey;
                              return ChoiceChip(
                                label: Text(opt.name),
                                selected: selected,
                                selectedColor: const Color(0xFFFF6F00)
                                    .withValues(alpha: 0.16),
                                labelStyle: TextStyle(
                                  fontWeight: selected
                                      ? FontWeight.w800
                                      : FontWeight.w600,
                                  color: selected
                                      ? const Color(0xFFD84315)
                                      : colors.textPrimary,
                                ),
                                onSelected: (_) {
                                  _selectedSourceKey = opt.sourceKey;
                                  _commissionOverridden = false;
                                  _inlineError = null;
                                  _applyPlatformDefaults(
                                      resetManualOverrides: true);
                                },
                              );
                            }).toList(),
                          ),

                          const SizedBox(height: 16),

                          // 2. External ID + Fulfillment + Rider Mode
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 5,
                                child: TextField(
                                  controller: _externalIdCtrl,
                                  onChanged: (_) {
                                    _inlineError = null;
                                    _scheduleDuplicateCheck();
                                  },
                                  decoration: InputDecoration(
                                    labelText:
                                        '$_selectedDisplayName Order # (optional)',
                                    hintText: 'e.g. 8842 or TLB-1234',
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    isDense: true,
                                    suffixIcon: _checkingDuplicate
                                        ? const Padding(
                                            padding: EdgeInsets.all(10),
                                            child: SizedBox(
                                              width: 14,
                                              height: 14,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2),
                                            ),
                                          )
                                        : null,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                flex: 3,
                                child: SegmentedButton<String>(
                                  segments: const [
                                    ButtonSegment(
                                      value: 'delivery',
                                      label: Text('Delivery'),
                                      icon: Icon(Icons.delivery_dining_rounded,
                                          size: 16),
                                    ),
                                    ButtonSegment(
                                      value: 'pickup',
                                      label: Text('Pickup'),
                                      icon: Icon(Icons.storefront_rounded,
                                          size: 16),
                                    ),
                                  ],
                                  selected: {_fulfillmentType},
                                  onSelectionChanged: (val) => setState(
                                    () => _fulfillmentType = val.first,
                                  ),
                                ),
                              ),
                            ],
                          ),

                          if (_duplicateFound && _duplicateMessage != null) ...[
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: colors.warning.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: colors.warning.withValues(alpha: 0.4),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Checkbox(
                                    value: _duplicateAcknowledged,
                                    onChanged: (v) => setState(() {
                                      _duplicateAcknowledged = v == true;
                                      _inlineError = null;
                                    }),
                                  ),
                                  Expanded(
                                    child: Text(
                                      '$_duplicateMessage Check to confirm this is a separate order.',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: colors.textPrimary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          if (_fulfillmentType == 'delivery') ...[
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Text(
                                  'Rider Mode:',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: colors.textSecondary,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                ChoiceChip(
                                  label: Text('$_selectedDisplayName Rider'),
                                  selected: _riderMode ==
                                      AggregatorService.riderModeAggregator,
                                  onSelected: (_) => setState(() => _riderMode =
                                      AggregatorService.riderModeAggregator),
                                ),
                                const SizedBox(width: 8),
                                ChoiceChip(
                                  label: const Text('Own Rider'),
                                  selected: _riderMode ==
                                      AggregatorService.riderModeOwn,
                                  onSelected: (_) => setState(() => _riderMode =
                                      AggregatorService.riderModeOwn),
                                ),
                              ],
                            ),
                          ],

                          const SizedBox(height: 16),

                          // 3. Dish Pricing & Overrides
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Dish Prices ($_selectedDisplayName)',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    color: colors.textPrimary,
                                  ),
                                ),
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Auto channel prices',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: colors.textMuted,
                                    ),
                                  ),
                                  Switch(
                                    value: _autoApplyChannelPrices,
                                    onChanged: (v) {
                                      _autoApplyChannelPrices = v;
                                      _applyPlatformDefaults(
                                          resetManualOverrides: false);
                                    },
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: colors.border),
                            ),
                            child: Column(
                              children: widget.cartItems.map((item) {
                                final autoPrice = _autoChannelPriceFor(
                                    item, _selectedSourceKey);
                                final isManual = _manualItemOverrides
                                    .containsKey(item.lineId);
                                final badgeText = isManual
                                    ? 'Override'
                                    : (autoPrice != null &&
                                            _autoApplyChannelPrices
                                        ? 'Auto ($_selectedDisplayName)'
                                        : 'POS Base');
                                final badgeColor = isManual
                                    ? const Color(0xFF7C3AED)
                                    : (autoPrice != null &&
                                            _autoApplyChannelPrices
                                        ? const Color(0xFF059669)
                                        : colors.textMuted);

                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 8),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '${item.quantity}× ${item.name}',
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w700,
                                                color: colors.textPrimary,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            const SizedBox(height: 2),
                                            Row(
                                              children: [
                                                Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 6,
                                                      vertical: 1.5),
                                                  decoration: BoxDecoration(
                                                    color: badgeColor
                                                        .withValues(
                                                            alpha: 0.12),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            5),
                                                  ),
                                                  child: Text(
                                                    badgeText,
                                                    style: TextStyle(
                                                      fontSize: 10,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: badgeColor,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 6),
                                                Text(
                                                  'POS: $curr ${item.price.toStringAsFixed(2)}',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: colors.textMuted,
                                                  ),
                                                ),
                                                Builder(builder: (_) {
                                                  final currentVal = _parseDouble(
                                                    _itemPriceCtrls[item.lineId]
                                                            ?.text ??
                                                        '',
                                                  );
                                                  final dishComm =
                                                      _dishCommissionOverrideFor(
                                                          item,
                                                          _selectedSourceKey);
                                                  final parts = <String>[];
                                                  if (item.price > 0 &&
                                                      currentVal > 0 &&
                                                      (currentVal - item.price)
                                                              .abs() >=
                                                          0.01) {
                                                    final mp =
                                                        ((currentVal - item.price) /
                                                                item.price) *
                                                            100;
                                                    parts.add(
                                                        '${mp >= 0 ? '+' : ''}${mp.toStringAsFixed(1)}%');
                                                  }
                                                  if (dishComm != null) {
                                                    parts.add(
                                                        'Comm ${dishComm.toStringAsFixed(1)}% (Dish)');
                                                  }
                                                  if (parts.isEmpty) {
                                                    return const SizedBox
                                                        .shrink();
                                                  }
                                                  return Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                            left: 6),
                                                    child: Text(
                                                      '• ${parts.join(' • ')}',
                                                      style: TextStyle(
                                                        fontSize: 10.5,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: badgeColor,
                                                      ),
                                                    ),
                                                  );
                                                }),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      SizedBox(
                                        width: 106,
                                        child: TextField(
                                          controller:
                                              _itemPriceCtrls[item.lineId],
                                          keyboardType: const TextInputType
                                              .numberWithOptions(decimal: true),
                                          inputFormatters: [
                                            FilteringTextInputFormatter.allow(
                                                RegExp(r'^\d*\.?\d{0,3}')),
                                          ],
                                          textAlign: TextAlign.right,
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w800,
                                          ),
                                          decoration: InputDecoration(
                                            isDense: true,
                                            prefixText: '$curr ',
                                            border: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                                    horizontal: 8, vertical: 8),
                                          ),
                                          onChanged: (val) {
                                            final parsed = _parseDouble(val);
                                            setState(() {
                                              _manualItemOverrides[
                                                  item.lineId] = parsed;
                                              _inlineError = null;
                                            });
                                          },
                                        ),
                                      ),
                                      if (isManual)
                                        IconButton(
                                          tooltip: 'Reset to auto/POS price',
                                          icon: const Icon(
                                              Icons.restart_alt_rounded,
                                              size: 18),
                                          onPressed: () {
                                            setState(() {
                                              _manualItemOverrides
                                                  .remove(item.lineId);
                                              final resetPrice =
                                                  (_autoApplyChannelPrices
                                                          ? autoPrice
                                                          : null) ??
                                                      item.price;
                                              _itemPriceCtrls[item.lineId]
                                                      ?.text =
                                                  resetPrice.toStringAsFixed(2);
                                            });
                                          },
                                        ),
                                    ],
                                  ),
                                );
                              }).toList(),
                            ),
                          ),

                          const SizedBox(height: 14),

                          // 4. Adjustments & Optional Customer Info
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _platformDiscountCtrl,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                          decimal: true),
                                  onChanged: (_) => setState(() {}),
                                  decoration: InputDecoration(
                                    labelText:
                                        'Platform Discount ($curr, optional)',
                                    isDense: true,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                ),
                              ),
                              if (_fulfillmentType == 'delivery') ...[
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    controller: _deliveryFeeCtrl,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                            decimal: true),
                                    onChanged: (_) => setState(() {}),
                                    decoration: InputDecoration(
                                      labelText: 'Delivery Fee ($curr, optional)',
                                      isDense: true,
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                              if (widget.canOverrideCommission) ...[
                                const SizedBox(width: 10),
                                SizedBox(
                                  width: 165,
                                  child: TextField(
                                    controller: _commissionPctCtrl,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                            decimal: true),
                                    onChanged: (_) => setState(
                                        () => _commissionOverridden = true),
                                    decoration: InputDecoration(
                                      labelText: 'Comm. %',
                                      helperText: _resolveOrderCommissionMeta(
                                        preview.items,
                                      ).sourceLabel,
                                      isDense: true,
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),

                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _customerNameCtrl,
                                  decoration: InputDecoration(
                                    labelText: 'Customer Name (optional)',
                                    hintText: '$_selectedDisplayName Customer',
                                    isDense: true,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: _customerPhoneCtrl,
                                  keyboardType: TextInputType.phone,
                                  decoration: InputDecoration(
                                    labelText: 'Customer Phone (optional)',
                                    isDense: true,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          if (_fulfillmentType == 'delivery') ...[
                            TextField(
                              controller: _addressCtrl,
                              decoration: InputDecoration(
                                labelText: 'Delivery Address (optional)',
                                isDense: true,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                          ],
                          TextField(
                            controller: _notesCtrl,
                            decoration: InputDecoration(
                              labelText: 'Kitchen / Cutlery Notes (optional)',
                              isDense: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),

                          const SizedBox(height: 16),

                          // 5. Financial & Analytics Preview
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: colors.surfaceSubtle,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: colors.border),
                            ),
                            child: Column(
                              children: [
                                _summaryLine(
                                  'Dish Subtotal',
                                  '$curr ${preview.subtotal.toStringAsFixed(2)}',
                                  colors,
                                ),
                                if (preview.discount > 0)
                                  _summaryLine(
                                    'Discounts',
                                    '-$curr ${preview.discount.toStringAsFixed(2)}',
                                    colors,
                                    color: colors.danger,
                                  ),
                                if (preview.exclusiveTax > 0)
                                  _summaryLine(
                                    'Tax / VAT',
                                    '$curr ${preview.exclusiveTax.toStringAsFixed(2)}',
                                    colors,
                                  ),
                                if (preview.deliveryFee > 0)
                                  _summaryLine(
                                    'Delivery Fee',
                                    '$curr ${preview.deliveryFee.toStringAsFixed(2)}',
                                    colors,
                                  ),
                                Divider(height: 14, color: colors.border),
                                _summaryLine(
                                  'Gross Order Total ($_selectedDisplayName)',
                                  '$curr ${preview.grossTotal.toStringAsFixed(2)}',
                                  colors,
                                  bold: true,
                                ),
                                if (preview.charge.totalAggregatorDeduction > 0)
                                  _summaryLine(
                                    '- Commission (${preview.charge.commissionPercent.toStringAsFixed(1)}% + fixed/rider)',
                                    '-$curr ${preview.charge.totalAggregatorDeduction.toStringAsFixed(2)}',
                                    colors,
                                    color: colors.danger,
                                  ),
                                _summaryLine(
                                  'Net Receivable from $_selectedDisplayName',
                                  '$curr ${preview.charge.netReceivableFromAggregator.toStringAsFixed(2)}',
                                  colors,
                                  bold: true,
                                  color: const Color(0xFF059669),
                                ),
                                if (preview.charge.ownRiderCost > 0)
                                  _summaryLine(
                                    'Own Rider Cost (Separate)',
                                    '$curr ${preview.charge.ownRiderCost.toStringAsFixed(2)}',
                                    colors,
                                    color: colors.textMuted,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
            ),

            // Footer
            Divider(height: 1, color: colors.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Logs as $_selectedDisplayName • Goes straight to KDS & prints KOT • Cash drawer stays closed',
                      style: TextStyle(fontSize: 11.5, color: colors.textMuted),
                    ),
                  ),
                  const SizedBox(width: 12),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: _loadingConfigs ? null : _confirm,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFF6F00),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: const Icon(Icons.check_circle_outline_rounded,
                        size: 18),
                    label: Text(
                      'Punch $_selectedDisplayName Order',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _banner(Color color, String message, IconData icon) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 17, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryLine(
    String label,
    String value,
    AppThemeColors colors, {
    bool bold = false,
    Color? color,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: bold ? 13 : 12,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
                color: bold ? colors.textPrimary : colors.textSecondary,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: bold ? 13.5 : 12.5,
              fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
              color: color ?? colors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}
