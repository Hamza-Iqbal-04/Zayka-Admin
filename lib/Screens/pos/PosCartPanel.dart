// lib/Screens/pos/PosCartPanel.dart
// Cart panel widget for the POS screen (right side)

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../constants.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/CancellationDialog.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../services/pos/pos_firestore_mutation_service.dart';
import '../../services/pos/pos_order_query_service.dart';
import '../../services/pos/pos_order_settings_service.dart';
import '../../services/pos/pos_service.dart';
import '../../services/pos/pos_models.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/critical_modal_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../Widgets/PrintingService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../services/print/printer_config_service.dart';
import '../../Widgets/pos_touch_keyboard.dart';
import 'pos_payment_dialog.dart';
import 'components/BulkOrderDialog.dart';
import 'components/cash_drawer_close_guard.dart';
import 'components/delivery_details_modal.dart';
import 'force_clear_pin_dialog.dart';
import '../../services/core/industry_context_service.dart';
import '../../Models/industry_model.dart';
import '../../services/pos/reservation_model.dart';
import '../../services/pos/reservation_service.dart';
import 'components/reserved_table_action_dialog.dart';
import '../management/table_data_utils.dart';

class _CartQuantityFlushRegistry {
  // EC-CART-1 FIX: Instance/scope isolated flush registry
  static final Map<String, Set<VoidCallback>> _scopedFlushers = <String, Set<VoidCallback>>{};

  static void register(VoidCallback flusher, {String scope = 'default'}) {
    _scopedFlushers.putIfAbsent(scope, () => <VoidCallback>{}).add(flusher);
  }

  static void unregister(VoidCallback flusher, {String scope = 'default'}) {
    _scopedFlushers[scope]?.remove(flusher);
  }

  static void flushAll({String? scope}) {
    if (scope != null) {
      final flushers = _scopedFlushers[scope];
      if (flushers != null) {
        for (final flusher in List<VoidCallback>.from(flushers)) {
          flusher();
        }
      }
    } else {
      for (final set in _scopedFlushers.values) {
        for (final flusher in List<VoidCallback>.from(set)) {
          flusher();
        }
      }
    }
  }

  static void clearScope(String scope) {
    _scopedFlushers.remove(scope);
  }
}

class PosCartPanel extends StatefulWidget {
  final VoidCallback onOrderSubmit;
  final VoidCallback onPaymentTap;
  final bool isSubmittingOrder;

  const PosCartPanel({
    super.key,
    required this.onOrderSubmit,
    required this.onPaymentTap,
    this.isSubmittingOrder = false,
  });

  @override
  State<PosCartPanel> createState() => _PosCartPanelState();
}

class _PosCartPanelState extends State<PosCartPanel> {
  bool _isProcessingDeletion = false;
  final ScrollController _cartScrollController = ScrollController();
  final ScrollController _emptyCartScrollController = ScrollController();
  final TextEditingController _pagerController = TextEditingController();

  void _onPosOrderSettingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    PosOrderSettingsService.instance.addListener(_onPosOrderSettingsChanged);
    unawaited(PosOrderSettingsService.instance.ensureLoaded());
  }

  @override
  void dispose() {
    PosOrderSettingsService.instance.removeListener(_onPosOrderSettingsChanged);
    _cartScrollController.dispose();
    _emptyCartScrollController.dispose();
    _pagerController.dispose();
    _CartQuantityFlushRegistry.clearScope('default');
    super.dispose();
  }

  void _setLoading(bool loading) {
    if (mounted) setState(() => _isProcessingDeletion = loading);
  }

  @override
  Widget build(BuildContext context) {
    final pos = context.watch<PosService>();
    final colors = context.appColors;
    final wantedPager = pos.pagerNumber ?? '';
    if (_pagerController.text != wantedPager) {
      _pagerController.value = TextEditingValue(
        text: wantedPager,
        selection: TextSelection.collapsed(offset: wantedPager.length),
      );
    }
    final hasOngoingOrders =
        pos.isAppendMode || pos.ongoingOrders.isNotEmpty;
    final hasItems = !pos.isEmpty || hasOngoingOrders;

    return Stack(
      children: [
        Container(
          color: Colors.transparent,
          child: Column(
            children: [
              // ── Unified Scrollable Area: Order Type, Customer/Table Info, Cart Items, Order Summary ──
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    if (!hasItems) {
                      return Scrollbar(
                        controller: _emptyCartScrollController,
                        thumbVisibility: true,
                        interactive: true,
                        thickness: 10,
                        radius: const Radius.circular(8),
                        child: SingleChildScrollView(
                          controller: _emptyCartScrollController,
                          primary: false,
                          child: ConstrainedBox(
                            constraints:
                                BoxConstraints(minHeight: constraints.maxHeight),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _buildOrderTypeSelector(context, pos),
                                    const Divider(height: 1),
                                    _buildCustomerInfo(context, pos),
                                    const Divider(height: 1),
                                  ],
                                ),
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 32),
                                  child: pos.isLoadingTableContext
                                      ? const Center(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              CircularProgressIndicator(
                                                color: Color(0xFF8AB4F8),
                                              ),
                                              SizedBox(height: 12),
                                              Text(
                                                'Loading table orders...',
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  color: Colors.grey,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ],
                                          ),
                                        )
                                      : _buildEmptyCart(),
                                ),
                                const SizedBox(height: 8),
                              ],
                            ),
                          ),
                        ),
                      );
                    }

                    return Scrollbar(
                      controller: _cartScrollController,
                      thumbVisibility: true,
                      interactive: true,
                      thickness: 10,
                      radius: const Radius.circular(8),
                      child: ListView(
                        controller: _cartScrollController,
                        primary: false,
                        padding: EdgeInsets.zero,
                        children: [
                          // ── Order Type Selector ──
                          _buildOrderTypeSelector(context, pos),
                          const Divider(height: 1),

                          // ── Table / Customer Info + Clear Cart ──
                          _buildCustomerInfo(context, pos),
                          const Divider(height: 1),

                          // ── Cart Header with item count ──
                          _buildCartHeader(context, pos),

                          // ── Cart Items (Partitioned) ──
                          ..._buildPartitionedCartItemWidgets(context, pos),

                          // ── Order Summary ──
                          _buildOrderSummary(pos),
                        ],
                      ),
                    );
                  },
                ),
              ),

              // ── Action Buttons (Fixed at Bottom) ──
              _buildActionButtons(context, pos),
            ],
          ),
        ),
        if (widget.isSubmittingOrder || _isProcessingDeletion)
          Positioned.fill(
            child: Container(
              color: colors.surface.withValues(alpha: 0.74),
              child: Center(
                child: CircularProgressIndicator(
                  color:
                      widget.isSubmittingOrder ? colors.primary : colors.danger,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildOrderTypeSelector(BuildContext context, PosService pos) {
    final colors = context.appColors;
    final industry = context.watch<IndustryContextService>().currentIndustry;
    
    // Filter order types by industry
    List<PosOrderType> orderTypes;
    switch (industry) {
      case IndustryType.food:
        orderTypes = [PosOrderType.dineIn, PosOrderType.takeaway, PosOrderType.delivery];
        break;
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        orderTypes = [PosOrderType.walkIn, PosOrderType.delivery];
        break;
      case IndustryType.garage:
        orderTypes = [PosOrderType.walkIn, PosOrderType.jobCard, PosOrderType.appointment];
        break;
      case IndustryType.salon:
        orderTypes = [PosOrderType.walkIn, PosOrderType.appointment];
        break;
      case IndustryType.pharmacy:
        orderTypes = [PosOrderType.walkIn, PosOrderType.prescription, PosOrderType.delivery];
        break;
      // EC-CART-2 FIX: Safe fallback default case for industry enum
      // ignore: unreachable_switch_default
      default:
        orderTypes = [PosOrderType.dineIn, PosOrderType.takeaway, PosOrderType.delivery];
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colors.border),
        ),
        child: Row(
          children: orderTypes.map((type) {
            final isSelected = pos.orderType == type;
            IconData icon = Icons.receipt_long;
            switch (type) {
              case PosOrderType.dineIn:
                icon = Icons.restaurant;
                break;
              case PosOrderType.takeaway:
                icon = Icons.takeout_dining;
                break;
              case PosOrderType.delivery:
                icon = Icons.delivery_dining;
                break;
              case PosOrderType.walkIn:
                icon = Icons.directions_walk;
                break;
              case PosOrderType.appointment:
                icon = Icons.calendar_today;
                break;
              case PosOrderType.jobCard:
                icon = Icons.build;
                break;
              case PosOrderType.homeVisit:
                icon = Icons.home;
                break;
              case PosOrderType.prescription:
                icon = Icons.medical_services;
                break;
            }

            return Expanded(
              child: _OrderTypeSegment(
                label: type.displayName,
                icon: icon,
                isSelected: isSelected,
                enabled: !widget.isSubmittingOrder && !pos.isBusy,
                onTap: () {
                  pos.setOrderType(type);
                  // EC-CART-4 FIX: Immediate feedback when switching to dineIn without a table
                  if (type == PosOrderType.dineIn && pos.selectedTableId == null) {
                    ScaffoldMessenger.of(context).hideCurrentSnackBar();
                    /* snackbar suppressed in POS */
                  }
                },
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  String _activeOrderNumbersSummary(PosService pos) {
    final labels = <String>[];
    for (final doc in pos.ongoingOrders) {
      final raw = doc.data();
      final map = raw is Map<String, dynamic>
          ? raw
          : (raw is Map ? Map<String, dynamic>.from(raw) : null);
      final numLabel = OrderNumberHelper.formatShortFromOrder(
        map,
        orderId: doc.id,
      );
      if (numLabel.isNotEmpty && !labels.contains('#$numLabel')) {
        labels.add('#$numLabel');
      }
    }
    if (labels.isEmpty && pos.existingOrderId != null) {
      final fallback = OrderNumberHelper.formatShortNumber(
        null,
        fallbackId: pos.existingOrderId,
      );
      if (fallback.isNotEmpty) labels.add('#$fallback');
    }
    return labels.join(', ');
  }

  // ── Cart Header with item count and clear button ──
  Widget _buildCartHeader(BuildContext context, PosService pos) {
    final colors = context.appColors;
    final hasOngoingOrders =
        pos.isAppendMode || pos.ongoingOrders.isNotEmpty;
    final orderNumsLabel = _activeOrderNumbersSummary(pos);
    final contextLabel = pos.orderType == PosOrderType.dineIn
        ? (pos.selectedTableName ??
            (pos.pagerNumber != null && pos.pagerNumber!.isNotEmpty
                ? 'Pager #${pos.pagerNumber}'
                : 'Dine-In Counter'))
        : pos.orderType.displayName;
    final bannerText = orderNumsLabel.isNotEmpty
        ? 'Order $orderNumsLabel · $contextLabel'
        : 'Adding to existing order on $contextLabel';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Append / Ongoing order banner
        if (hasOngoingOrders)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: Colors.amber.withValues(alpha: 0.15),
            child: Row(
              children: [
                Icon(Icons.playlist_add, size: 16, color: Colors.amber[800]),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    bannerText,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.amber[900],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                // Cancel Order button for append mode
                TextButton.icon(
                  onPressed: () => _confirmCancelOngoingOrder(context, pos),
                  icon: const Icon(Icons.cancel_outlined,
                      size: 14, color: Colors.red),
                  label: const Text(
                    'Cancel Order',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.red),
                  ),
                  style: TextButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    backgroundColor: Colors.red.withValues(alpha: 0.1),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6)),
                  ),
                ),
              ],
            ),
          ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          color: colors.surfaceSubtle,
          child: Row(
            children: [
              Text(
                'Cart',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${pos.itemCount} items',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: colors.primary,
                  ),
                ),
              ),
              const Spacer(),
              // Clear cart button with confirmation
              InkWell(
                onTap: () => _showClearCartConfirmation(context, pos),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.delete_sweep,
                          size: 14, color: Colors.red[400]),
                      const SizedBox(width: 4),
                      Text(
                        'Clear',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Colors.red[400],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _showClearCartConfirmation(BuildContext context, PosService pos) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.delete_sweep, color: Colors.red),
            ),
            const SizedBox(width: 12),
            const Text('Clear Cart?'),
          ],
        ),
        content: Text(
          'Remove all ${pos.itemCount} items from the cart? This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            onPressed: () {
              if (pos.selectedTableId != null) {
                pos.clearCartItemsOnly();
              } else {
                pos.clearCart();
              }
              Navigator.pop(ctx);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: Text('Clear All',
                style: TextStyle(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF303134)
                        : Colors.white)),
          ),
        ],
      ),
    );
  }

  Widget _buildCustomerInfo(BuildContext context, PosService pos) {
    final bool hasDeliveryAddress =
        pos.deliveryAddress != null && pos.deliveryAddress!.trim().isNotEmpty;
    final bool hasDeliveryPhone =
        pos.customerPhone != null && pos.customerPhone!.trim().isNotEmpty;
    final bool isDeliveryComplete = hasDeliveryAddress && hasDeliveryPhone;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stackDineInControls =
              pos.orderType == PosOrderType.dineIn && constraints.maxWidth < 400;

          final nonDeliveryCustomerRow = <Widget>[
            Icon(Icons.person_outline, size: 18, color: Colors.grey[600]),
            const SizedBox(width: 8),
            Expanded(
              child: GestureDetector(
                onTap: () => _showCustomerDialog(context, pos),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      pos.customerName,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).textTheme.bodyLarge?.color,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if ((pos.customerPhone ?? '').isNotEmpty ||
                        (pos.customerEmail ?? '').isNotEmpty)
                      Text(
                        [
                          if ((pos.customerPhone ?? '').isNotEmpty)
                            pos.customerPhone!,
                          if ((pos.customerEmail ?? '').isNotEmpty)
                            pos.customerEmail!,
                        ].join(' · '),
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey[600],
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ),
            if (pos.customerName != 'Walk-in Customer' ||
                (pos.customerPhone ?? '').trim().isNotEmpty ||
                (pos.customerEmail ?? '').trim().isNotEmpty)
              IconButton(
                icon: Icon(Icons.close_rounded,
                    size: 18, color: Colors.red[400]),
                onPressed: () => pos.clearCustomer(),
                tooltip: 'Clear Customer',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              ),
            IconButton(
              icon: Icon(Icons.edit_note_rounded,
                  size: 18, color: Colors.blue[400]),
              onPressed: () => _showCustomerDialog(context, pos),
              tooltip: 'Edit Customer & Discount',
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            ),
          ];

          final settings = PosOrderSettingsService.instance;
          final branchMode =
              settings.resolveDineInServiceMode(pos.activeBranchId);
          final isCounterOnlyBranch =
              branchMode == DineInServiceMode.counterService;
          final isHybridBranch = branchMode == DineInServiceMode.hybrid;
          final showPagerField =
              settings.shouldShowPagerField(pos.activeBranchId);

          final Widget tableSelectorButton = isCounterOnlyBranch
              ? (showPagerField
                  ? Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0EA5E9).withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color:
                              const Color(0xFF0EA5E9).withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.vibration_rounded,
                              size: 16, color: Color(0xFF0284C7)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: TextField(
                              controller: _pagerController,
                              maxLength: 20,
                              onChanged: pos.setPagerNumber,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                              decoration: const InputDecoration(
                                isDense: true,
                                counterText: '',
                                border: InputBorder.none,
                                hintText: 'Buzzer / Tent # (optional)',
                                hintStyle: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                          if ((pos.pagerNumber ?? '').isNotEmpty)
                            GestureDetector(
                              onTap: () {
                                _pagerController.clear();
                                pos.setPagerNumber(null);
                              },
                              child: const Icon(Icons.close_rounded,
                                  size: 16, color: Color(0xFF0284C7)),
                            ),
                        ],
                      ),
                    )
                  : Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0EA5E9).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color:
                              const Color(0xFF0EA5E9).withValues(alpha: 0.3),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.confirmation_number_rounded,
                              size: 15, color: Color(0xFF0284C7)),
                          SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              'Dine-In • Counter / Token',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF0284C7),
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ))
              : InkWell(
                  onTap: () => _showTableSelector(context, pos),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: pos.selectedTableId != null
                          ? Colors.red.withValues(alpha: 0.1)
                          : (isHybridBranch
                              ? const Color(0xFF0EA5E9).withValues(alpha: 0.08)
                              : Colors.orange.withValues(alpha: 0.1)),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: pos.selectedTableId != null
                            ? Colors.red.withValues(alpha: 0.3)
                            : (isHybridBranch
                                ? const Color(0xFF0EA5E9)
                                    .withValues(alpha: 0.3)
                                : Colors.orange.withValues(alpha: 0.3)),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.table_bar,
                          size: pos.selectedTableId != null ? 16 : 14,
                          color: pos.selectedTableId != null
                              ? Colors.red
                              : (isHybridBranch
                                  ? const Color(0xFF0284C7)
                                  : Colors.orange),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            pos.selectedTableName != null
                                ? 'Taking Order for ${pos.selectedTableName}${pos.guestCount != null && pos.guestCount! > 0 ? ' (${pos.guestCount} Guests)' : ''}'
                                : (isHybridBranch
                                    ? 'Table (Optional) • Counter'
                                    : 'Select Table'),
                            style: TextStyle(
                              fontSize: pos.selectedTableId != null ? 13 : 12,
                              fontWeight: FontWeight.bold,
                              color: pos.selectedTableId != null
                                  ? Colors.red
                                  : (isHybridBranch
                                      ? const Color(0xFF0284C7)
                                      : Colors.orange),
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                );

          final Widget? hybridPagerChip = (isHybridBranch &&
                  showPagerField &&
                  pos.selectedTableId == null)
              ? SizedBox(
                  width: 132,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0EA5E9).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: const Color(0xFF0EA5E9).withValues(alpha: 0.3),
                      ),
                    ),
                    child: TextField(
                      controller: _pagerController,
                      maxLength: 20,
                      onChanged: pos.setPagerNumber,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w700),
                      decoration: const InputDecoration(
                        isDense: true,
                        counterText: '',
                        border: InputBorder.none,
                        hintText: 'Pager #',
                        hintStyle: TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ),
                )
              : null;

          final tableChangeButton =
              (!isCounterOnlyBranch && pos.selectedTableId != null)
                  ? Tooltip(
                      message: 'Change Table',
                      child: InkWell(
                        onTap: () => _showTableChangeDialog(context, pos),
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 7),
                          decoration: BoxDecoration(
                            color: Colors.blueGrey.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: Colors.blueGrey.withValues(alpha: 0.3)),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.swap_horiz,
                                  size: 16, color: Colors.blueGrey),
                              SizedBox(width: 4),
                              Text(
                                'Table Change',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.blueGrey,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : hybridPagerChip;

          if (stackDineInControls) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(children: nonDeliveryCustomerRow),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(child: tableSelectorButton),
                    if (tableChangeButton != null) ...[
                      const SizedBox(width: 8),
                      tableChangeButton,
                    ],
                  ],
                ),
              ],
            );
          }

          return Row(
            children: [
              if (pos.orderType != PosOrderType.delivery)
                ...nonDeliveryCustomerRow,
              if (pos.orderType == PosOrderType.delivery) ...[
                Expanded(
                  child: InkWell(
                    onTap: () => _showDeliveryDetailsDialog(context, pos),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: isDeliveryComplete
                            ? Colors.blue.withValues(alpha: 0.1)
                            : Colors.orange.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isDeliveryComplete
                              ? Colors.blue.withValues(alpha: 0.3)
                              : Colors.orange.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.delivery_dining,
                            size: 20,
                            color:
                                isDeliveryComplete ? Colors.blue : Colors.orange,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  hasDeliveryPhone
                                      ? '${pos.customerName} (${pos.customerPhone})'
                                      : pos.customerName,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: isDeliveryComplete
                                        ? Colors.blue[900]
                                        : Colors.orange[900],
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  isDeliveryComplete
                                      ? '${pos.deliveryAddress}${pos.deliveryBuildingSuite != null && pos.deliveryBuildingSuite!.isNotEmpty ? " · ${pos.deliveryBuildingSuite}" : ""}'
                                      : (!hasDeliveryPhone && !hasDeliveryAddress)
                                          ? 'Tap to enter address & phone (Required)'
                                          : !hasDeliveryPhone
                                              ? 'Tap to enter phone number (Required)'
                                              : 'Tap to enter street address (Required)',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: isDeliveryComplete
                                        ? FontWeight.normal
                                        : FontWeight.w600,
                                    color: isDeliveryComplete
                                        ? Colors.blue[700]
                                        : Colors.orange[800],
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          if (pos.customerName != 'Walk-in Customer' ||
                              hasDeliveryPhone ||
                              hasDeliveryAddress)
                            IconButton(
                              icon: Icon(Icons.close_rounded,
                                  size: 18, color: Colors.red[400]),
                              onPressed: () => pos.clearCustomer(
                                includeDeliveryDetails: true,
                              ),
                              tooltip: 'Clear Customer & Delivery',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                  minWidth: 28, minHeight: 28),
                            ),
                          Icon(Icons.edit_note_rounded,
                              size: 18, color: Colors.blue[400]),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
              if (pos.orderType == PosOrderType.dineIn) ...[
                const SizedBox(width: 8),
                Flexible(child: tableSelectorButton),
                if (tableChangeButton != null) ...[
                  const SizedBox(width: 8),
                  tableChangeButton,
                ],
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildEmptyCart() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.shopping_cart_outlined,
            size: 64,
            color: Colors.grey[300],
          ),
          const SizedBox(height: 16),
          Text(
            'Cart is empty',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: Colors.grey[400],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Tap products to add them',
            style: TextStyle(
              fontSize: 13,
              color: Colors.grey[350],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildPartitionedCartItemWidgets(
      BuildContext context, PosService pos) {
    int maxOngoingRound = 1;
    for (final doc in pos.ongoingOrders) {
      final raw = doc.data();
      if (raw is Map) {
        final r = (raw['addOnRound'] as num?)?.toInt() ?? 1;
        if (r > maxOngoingRound) maxOngoingRound = r;
      }
    }

    final hasOngoingOrders =
        pos.isAppendMode || pos.ongoingOrders.isNotEmpty;
    return [
      if (hasOngoingOrders) ...[
        ...pos.ongoingOrders.map((doc) {
          final rawData = doc.data();
          final data = rawData is Map<String, dynamic>
              ? PosService.normalizeOrderDataForPos(
                  rawData,
                  fallbackOrderId: doc.id,
                )
              : rawData is Map
                  ? PosService.normalizeOrderDataForPos(
                      Map<String, dynamic>.from(rawData),
                      fallbackOrderId: doc.id,
                    )
                  : PosService.normalizeOrderDataForPos(
                      <String, dynamic>{},
                      fallbackOrderId: doc.id,
                    );
          final items = PosService.safeOrderItemsFromData(data);
          final orderStatus =
              data['status']?.toString() ?? AppConstants.statusPending;
          final hasPendingCancel =
              PosService.hasPendingCancellationRequest(data);
          final branchIds = _orderBranchIds(data, pos) ?? const <String>[];
          final orderNotes = data['notes']?.toString() ?? '';
          final int orderRound = (data['addOnRound'] as num?)?.toInt() ?? 1;
          final shortOrderNum = OrderNumberHelper.formatShortFromOrder(
            data,
            orderId: doc.id,
          );
          final orderNumSuffix =
              shortOrderNum.isNotEmpty ? ' #$shortOrderNum' : '';
          final roundHeader = orderRound > 1
              ? 'Ongoing Order$orderNumSuffix (Round #$orderRound)'
              : 'Ongoing Order$orderNumSuffix';

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildSectionHeader(
                  roundHeader, Icons.hourglass_top_rounded, Colors.amber[800]!),
              if (hasPendingCancel)
                _buildCancellationRequestBanner(
                  data: data,
                  orderId: doc.id,
                  pos: pos,
                ),
              if (orderNotes.isNotEmpty)
                Container(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: Colors.amber.shade700.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.notes, size: 16, color: Colors.amber[800]),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Order Note: $orderNotes',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Colors.amber[900],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ...items.asMap().entries.map((entry) {
                return _OngoingOrderItemTile(
                  item: entry.value,
                  orderId: doc.id,
                  itemIndex: entry.key,
                  orderStatus: orderStatus,
                  branchIds: branchIds,
                  onLoadingChanged: _setLoading,
                );
              }),
            ],
          );
        }),
        const Divider(height: 24, indent: 16, endIndent: 16),
      ],
      if (!pos.isEmpty) ...[
        _buildSectionHeader(
            pos.isAppendMode
                ? 'In Cart (Round #${maxOngoingRound + 1} Add-on)'
                : 'In Cart (New Items)',
            Icons.shopping_cart_outlined,
            const Color(0xFF8AB4F8)),
        _buildCartItemsList(context, pos),
      ],
    ];
  }

  Widget _buildSectionHeader(String title, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: color.withValues(alpha: 0.05),
      child: Row(
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 8),
          Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: color,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCancellationRequestBanner({
    required Map<String, dynamic> data,
    required String orderId,
    required PosService pos,
  }) {
    final colors = context.appColors;
    final userScope = context.watch<UserScopeService>();
    final canApprove = PosService.canApproveCancellation(userScope);
    final requestedBy = PosService.cancellationRequestBy(data);
    final reason = PosService.cancellationRequestReason(data);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.pending_actions_rounded,
                  color: Colors.orange, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Cancellation pending manager approval'
                  '${requestedBy.isNotEmpty ? ' by $requestedBy' : ''}'
                  '${reason.isNotEmpty ? ' · $reason' : ''}',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          if (canApprove) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _reviewCancellationRequest(orderId, pos,
                        approve: false),
                    icon: const Icon(Icons.close_rounded, size: 16),
                    label: const Text('Reject'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.danger,
                      side: BorderSide(color: colors.danger),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () =>
                        _reviewCancellationRequest(orderId, pos, approve: true),
                    icon: const Icon(Icons.check_rounded, size: 16),
                    label: const Text('Approve Cancel'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.danger,
                      foregroundColor: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCartItemsList(BuildContext context, PosService pos) {
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: pos.cartItems.length,
      separatorBuilder: (_, __) => Divider(
        height: 1,
        color: Theme.of(context).scaffoldBackgroundColor,
        indent: 16,
        endIndent: 16,
      ),
      itemBuilder: (context, index) {
        final item = pos.cartItems[index];
        return _CartItemTile(
          item: item,
          itemIndex: index,
          onIncrement: () => pos.updateQuantity(index, item.quantity + 1),
          onDecrement: () => pos.updateQuantity(index, item.quantity - 1),
          onRemove: () => pos.removeItem(index),
          onNotesChanged: (notes) => pos.updateItemNotes(index, notes),
          onSetQty: (qty) => pos.updateQuantity(index, qty),
        );
      },
    );
  }

  List<String>? _orderBranchIds(Map<String, dynamic> data, PosService pos) {
    final rawBranchIds = data['branchIds'];
    if (rawBranchIds is Iterable) {
      final ids = rawBranchIds
          .map((id) => id?.toString().trim() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      if (ids.isNotEmpty) return ids;
    }
    final singleBranch = (data['branchId'] ?? pos.activeBranchId)?.toString();
    if (singleBranch != null && singleBranch.trim().isNotEmpty) {
      return [singleBranch.trim()];
    }
    return null;
  }

  Future<void> _reviewCancellationRequest(
    String orderId,
    PosService pos, {
    required bool approve,
  }) async {
    String? rejectionReason;
    if (!approve) {
      rejectionReason = await showDialog<String>(
        context: context,
        builder: (_) => CancellationReasonDialog(
          title: 'Reject Cancellation Request?',
          confirmText: 'Reject Request',
          cancelText: 'Back',
          reasons: const [
            'Order can still be fulfilled',
            'Customer changed mind',
            'Order already handed over',
            'Manager override',
            'Other',
          ],
          themeColor: Colors.orange,
        ),
      );
      if (rejectionReason == null || rejectionReason.trim().isEmpty) return;
    }

    if (!mounted) return;
    _setLoading(true);
    try {
      final userScope = context.read<UserScopeService>();
      Map<String, dynamic> orderData = {};
      for (final doc in pos.ongoingOrders) {
        if (doc.id == orderId) {
          final rawData = doc.data();
          if (rawData is Map) {
            orderData = Map<String, dynamic>.from(rawData);
          }
          break;
        }
      }

      if (approve) {
        await pos.approveCancellationRequest(
          orderId: orderId,
          userScope: userScope,
          tableId: orderData['tableId']?.toString() ?? pos.selectedTableId,
          branchIds: _orderBranchIds(orderData, pos),
        );
      } else {
        await pos.rejectCancellationRequest(
          orderId: orderId,
          userScope: userScope,
          reason: rejectionReason!.trim(),
        );
      }

      if (!mounted) return;
    } catch (e) {
      debugPrint('PosCartPanel: cancellation review failed: $e');
      final message = PosService.displayTableActionError(e);
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(
            approve
                ? 'Could not approve cancellation. $message'
                : 'Could not reject cancellation. $message',
          ),
        );
      }
    } finally {
      _setLoading(false);
    }
  }

  Widget _buildOrderSummary(PosService pos) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(
          top: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: Column(
        children: [
          if (!pos.isEmpty) _buildSummaryRow('Subtotal', pos.subtotal),
          if (pos.isAppendMode || pos.ongoingOrders.isNotEmpty)
            _buildSummaryRow('Ongoing Total', pos.ongoingTotal,
                color: Colors.amber[900]),
          if (!pos.isEmpty && pos.orderDiscount > 0)
            _buildSummaryRow(
              'Discount (${pos.orderDiscount % 1 == 0 ? pos.orderDiscount.toStringAsFixed(0) : pos.orderDiscount.toStringAsFixed(2)}%)',
              -pos.discountAmount,
              color: Colors.red,
            ),
          if (!pos.isEmpty && pos.effectiveTaxAmount > 0)
            _buildSummaryRow(
              'Tax / VAT',
              pos.effectiveTaxAmount,
              color: Colors.teal[700],
            ),
          if (pos.orderType == PosOrderType.delivery &&
              pos.effectiveCartDeliveryFee > 0)
            _buildSummaryRow(
              'Delivery Fee',
              pos.effectiveCartDeliveryFee,
              color: Colors.blue[700],
            ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Total',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context)
                      .textTheme
                      .bodyLarge
                      ?.color
                      ?.withValues(alpha: 0.87),
                ),
              ),
              Text(
                '${AppConstants.currencySymbol}${pos.grandTotal.toStringAsFixed(2)}',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF8AB4F8),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryRow(String label, double amount, {Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              color: color ?? Colors.grey[600],
            ),
          ),
          Text(
            '${AppConstants.currencySymbol}${amount.toStringAsFixed(2)}',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: color ?? Colors.grey[800],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionButtons(BuildContext context, PosService pos) {
    final needsTable = pos.orderType == PosOrderType.dineIn &&
        pos.selectedTableId == null &&
        PosOrderSettingsService.instance
            .isTableRequiredForDineIn(pos.activeBranchId);
    final hasLoadedExistingOrders =
        pos.isAppendMode || pos.ongoingOrders.isNotEmpty;
    final hasPayableItems = !pos.isEmpty || hasLoadedExistingOrders;
    final isPayingLoadedOrderOnly = pos.isEmpty && hasLoadedExistingOrders;
    final missingDeliveryDetails = pos.orderType == PosOrderType.delivery &&
        ((pos.deliveryAddress == null || pos.deliveryAddress!.trim().isEmpty) ||
            (pos.customerPhone == null || pos.customerPhone!.trim().isEmpty));
    final needsDeliveryDetails =
        missingDeliveryDetails && !isPayingLoadedOrderOnly;
    final isActionBusy = widget.isSubmittingOrder || pos.isBusy;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        // L2 FIX: Removed dead nested dark mode check — inner branch was unreachable
        color: Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withValues(alpha: 0.02)
            : Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Warning banner when dine-in but no table (EC-CART-4 FIX: show immediately on dine-in selection)
          if (needsTable)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded,
                      size: 16, color: Colors.orange[700]),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Select a Table before placing a dine-in order',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.orange[800]),
                    ),
                  ),
                ],
              ),
            ),
          // Warning banner when delivery but missing address/phone
          if (needsDeliveryDetails && (!pos.isEmpty || pos.isAppendMode))
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded,
                      size: 16, color: Colors.orange[700]),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Enter customer phone and delivery address before placing order',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.orange[800]),
                    ),
                  ),
                ],
              ),
            ),
          LayoutBuilder(
            builder: (context, constraints) {
              final compactActions = constraints.maxWidth < 360;
              final buttonHeight = compactActions ? 46.0 : 52.0;
              final fontSize = compactActions ? 12.0 : 16.0;
              final actionGap = compactActions ? 8.0 : 12.0;
              final horizontalPadding = compactActions ? 8.0 : 16.0;

              final orderButton = SizedBox(
                width: double.infinity,
                height: buttonHeight,
                child: ElevatedButton(
                  onPressed: (pos.isEmpty || isActionBusy)
                      ? null
                      : needsTable
                          ? () => _showTableSelector(context, pos)
                          : needsDeliveryDetails
                              ? () => _showDeliveryDetailsDialog(context, pos)
                              : () {
                                  _CartQuantityFlushRegistry.flushAll();
                                  widget.onOrderSubmit();
                                },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: (needsTable || needsDeliveryDetails)
                        ? Colors.orange
                        : const Color(0xFF8AB4F8),
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: Colors.grey[300],
                    disabledForegroundColor: Colors.grey[600],
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    padding:
                        EdgeInsets.symmetric(horizontal: horizontalPadding),
                    minimumSize: Size(0, buttonHeight),
                    elevation: 0,
                  ),
                  child: isActionBusy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor:
                                AlwaysStoppedAnimation<Color>(Colors.white),
                          ),
                        )
                      : Text(
                          needsTable
                              ? 'Select'
                              : needsDeliveryDetails
                                  ? 'Details'
                                  : pos.isAppendMode
                                      ? 'Add'
                                      : 'Order',
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: fontSize,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              );

              final paymentTooltipMessage = (pos.grandTotal <= 0 &&
                      hasPayableItems)
                  ? (isPayingLoadedOrderOnly
                      ? 'This order has no remaining balance to pay.'
                      : 'Order total is ${AppConstants.currencySymbol}0.00. Use Order button to place without payment.')
                  : needsTable
                      ? 'Select a table for dine-in'
                      : needsDeliveryDetails
                          ? 'Enter delivery details'
                          : '';

              final displayAmount = pos.grandTotal % 1 == 0
                  ? pos.grandTotal.toStringAsFixed(0)
                  : pos.grandTotal.toStringAsFixed(2);
              final paymentLabel = pos.grandTotal > 0
                  ? '${AppConstants.currencySymbol.trim()} $displayAmount'
                  : 'Payment';

              final paymentButton = Tooltip(
                message: paymentTooltipMessage,
                child: SizedBox(
                  width: double.infinity,
                  height: buttonHeight,
                  child: ElevatedButton(
                    onPressed: (isActionBusy ||
                            needsTable ||
                            needsDeliveryDetails ||
                            !hasPayableItems ||
                            pos.grandTotal <= 0)
                        ? null
                        : () {
                            _CartQuantityFlushRegistry.flushAll();
                            widget.onPaymentTap();
                          },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green[600],
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: Colors.grey[200],
                      disabledForegroundColor: Colors.grey[400],
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      padding:
                          EdgeInsets.symmetric(horizontal: horizontalPadding),
                      minimumSize: Size(0, buttonHeight),
                      elevation: 0,
                    ),
                    child: Text(
                      paymentLabel,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: fontSize,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              );

              return Row(
                children: [
                  Expanded(child: orderButton),
                  SizedBox(width: actionGap),
                  Expanded(child: paymentButton),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  void _showCustomerDialog(BuildContext context, PosService pos) {
    final nameController = TextEditingController(text: pos.customerName);
    final phoneController =
        TextEditingController(text: pos.customerPhone ?? '');
    final emailController =
        TextEditingController(text: pos.customerEmail ?? '');
    final discountController = TextEditingController(
        text: pos.orderDiscount > 0
            ? (pos.orderDiscount % 1 == 0
                ? pos.orderDiscount.toStringAsFixed(0)
                : pos.orderDiscount.toStringAsFixed(2))
            : '');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFF8AB4F8).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.person, color: Color(0xFF8AB4F8)),
            ),
            const SizedBox(width: 12),
            const Text('Customer & Discount Info'),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: TouchDialogKeyboardHost(
            child: SingleChildScrollView(
              child: Builder(
                builder: (formCtx) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: nameController,
                      onTap: () => TouchKeyboardScope.openFor(
                        formCtx,
                        nameController,
                        label: 'Customer Name',
                      ),
                      decoration: InputDecoration(
                        labelText: 'Customer Name',
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12)),
                        prefixIcon: const Icon(Icons.person_outline),
                        suffixIcon: TouchKeyboardSuffixButton(
                          textController: nameController,
                          label: 'Customer Name',
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: phoneController,
                      onTap: () => TouchKeyboardScope.openFor(
                        formCtx,
                        phoneController,
                        label: 'Phone',
                        initialSymbols: true,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Phone (optional)',
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12)),
                        prefixIcon: const Icon(Icons.phone_outlined),
                        suffixIcon: TouchKeyboardSuffixButton(
                          textController: phoneController,
                          label: 'Phone',
                        ),
                      ),
                      keyboardType: TextInputType.phone,
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: emailController,
                      onTap: () => TouchKeyboardScope.openFor(
                        formCtx,
                        emailController,
                        label: 'Email Address',
                      ),
                      decoration: InputDecoration(
                        labelText: 'Email Address (optional)',
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12)),
                        prefixIcon: const Icon(Icons.email_outlined),
                        suffixIcon: TouchKeyboardSuffixButton(
                          textController: emailController,
                          label: 'Email Address',
                        ),
                      ),
                      keyboardType: TextInputType.emailAddress,
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: discountController,
                      onTap: () => TouchKeyboardScope.openFor(
                        formCtx,
                        discountController,
                        label: 'Discount %',
                        initialSymbols: true,
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                              RegExp(r'^\d{0,3}(\.\d{0,2})?')),
                        ],
                        maxLength: 6,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                            RegExp(r'^\d{0,3}(\.\d{0,2})?')),
                        LengthLimitingTextInputFormatter(6),
                      ],
                      decoration: InputDecoration(
                        labelText: 'Order Discount (%)',
                        hintText: 'e.g. 10 for 10%',
                        suffixText: '%',
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12)),
                        prefixIcon: const Icon(Icons.local_offer_outlined),
                        suffixIcon: TouchKeyboardSuffixButton(
                          textController: discountController,
                          label: 'Discount %',
                          initialSymbols: true,
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                                RegExp(r'^\d{0,3}(\.\d{0,2})?')),
                          ],
                          maxLength: 6,
                        ),
                      ),
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: ['0', '5', '10', '15', '20', '50']
                          .map(
                            (pct) => ActionChip(
                              label: Text('$pct%'),
                              onPressed: () {
                                discountController.text = pct == '0' ? '' : pct;
                              },
                            ),
                          )
                          .toList(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        actions: [
          if (pos.customerName != 'Walk-in Customer' ||
              (pos.customerPhone ?? '').trim().isNotEmpty ||
              (pos.customerEmail ?? '').trim().isNotEmpty)
            TextButton(
              onPressed: () {
                pos.clearCustomer();
                Navigator.pop(ctx);
              },
              child: const Text('Clear Customer',
                  style: TextStyle(color: Colors.red)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            onPressed: () {
              final rawDiscount = discountController.text.trim();
              final double discountVal;
              if (rawDiscount.isEmpty) {
                discountVal = 0.0;
              } else {
                final parsed = double.tryParse(rawDiscount);
                if (parsed == null || parsed < 0 || parsed > 100) {
                  /* snackbar suppressed in POS */
                  return;
                }
                discountVal = parsed;
              }
              pos.setCustomer(
                nameController.text.isEmpty
                    ? 'Walk-in Customer'
                    : nameController.text,
                phone:
                    phoneController.text.isEmpty ? null : phoneController.text,
                email:
                    emailController.text.isEmpty ? null : emailController.text,
                clearEmail: true,
              );
              pos.setOrderDiscount(discountVal);
              Navigator.pop(ctx);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF8AB4F8),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: Text('Save',
                style: TextStyle(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF303134)
                        : Colors.white)),
          ),
        ],
      ),
    ).whenComplete(() {
      nameController.dispose();
      phoneController.dispose();
      emailController.dispose();
      discountController.dispose();
    });
  }

  void _showDeliveryDetailsDialog(BuildContext context, PosService pos) {
    showDeliveryDetailsModal(context, pos);
  }

  Future<void> _showTableSelector(BuildContext context, PosService pos) async {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final visibleBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    String? activeBranchId = pos.activeBranchId;

    if (activeBranchId == null || activeBranchId.isEmpty) {
      if (visibleBranchIds.length == 1) {
        activeBranchId = visibleBranchIds.first;
      } else if (visibleBranchIds.length > 1) {
        activeBranchId = await _pickPosBranch(context, visibleBranchIds);
      }
    }

    if (!context.mounted) return;
    if (activeBranchId == null || activeBranchId.isEmpty) {
      showAppErrorDialog(
        context,
        Exception('Select a branch before choosing a Table.'),
      );
      return;
    }
    final resolvedBranchId = activeBranchId;

    if (pos.activeBranchId != resolvedBranchId) {
      pos.setActiveBranch(resolvedBranchId);
    }

    showDialog(
      context: context,
      builder: (dialogContext) => ChangeNotifierProvider.value(
        value: pos,
        child: _FloorPlanDialog(
          branchId: resolvedBranchId,
          onSeatReservation: (hold) async {
            final userScope = context.read<UserScopeService>();
            final result = await ReservationService().seatReservation(
              branchId: resolvedBranchId,
              reservationId: hold.id,
              tableId: hold.tableId,
              handledBy: userScope.userIdentifier.isNotEmpty
                  ? userScope.userIdentifier
                  : 'Staff',
            );
            if (!context.mounted) return;
            if (result.status != ReservationStatus.seated) {
              showAppErrorDialog(
                context,
                Exception(result.message),
              );
              return;
            }
            if (pos.selectedTableId != null &&
                pos.selectedTableId != hold.tableId &&
                pos.cartItems.isNotEmpty) {
              pos.clearCartItemsOnly();
            }
            pos.setCustomer(hold.customerName, phone: hold.customerPhone);
            pos.setSelectedReservationId(hold.id);
            await pos.loadTableContext(hold.tableId, hold.tableName,
                guestCount: hold.partySize, branchIds: [resolvedBranchId]);
            if (dialogContext.mounted) {
              Navigator.pop(dialogContext);
            }
          },
          onSelect: (tableId, tableName, [int? seats]) async {
            // Pre-fill guest count: same table → keep existing, otherwise use
            // the table's configured seat count (sensible real-world default).
            final existingCount =
                pos.selectedTableId == tableId ? pos.guestCount : null;
            final defaultCount =
                existingCount ?? (seats != null ? seats.clamp(1, 30) : 1);
            int guestCount = defaultCount;

            final confirmed = await showDialog<bool>(
              context: context,
              builder: (ctx) => StatefulBuilder(
                builder: (context, setDialogState) {
                  return AlertDialog(
                    title: Text('Table $tableName'),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          seats != null
                              ? 'Enter number of guests (capacity: $seats):'
                              : 'Enter number of guests:',
                        ),
                        const SizedBox(height: 16),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.remove_circle_outline),
                              onPressed: guestCount > 1
                                  ? () => setDialogState(() => guestCount--)
                                  : null,
                            ),
                            Text('$guestCount',
                                style: const TextStyle(
                                    fontSize: 24, fontWeight: FontWeight.bold)),
                            IconButton(
                              icon: const Icon(Icons.add_circle_outline),
                              onPressed: () =>
                                  setDialogState(() => guestCount++),
                            ),
                          ],
                        ),
                      ],
                    ),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Cancel')),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF8AB4F8),
                            foregroundColor: Colors.white),
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Proceed'),
                      ),
                    ],
                  );
                },
              ),
            );

            if (confirmed == true && context.mounted) {
              if (pos.customerName.isEmpty || pos.customerName == 'Walk-in Customer') {
                pos.setCustomer('Walk-in Customer', phone: '');
              }
              pos.setSelectedReservationId(null);
              if (dialogContext.mounted) {
                Navigator.pop(dialogContext);
              }
              unawaited(pos.switchToTable(tableId, tableName,
                  guestCount: guestCount, branchIds: [resolvedBranchId]));

              unawaited(pos.seatTableDirectFirestore(
                branchId: resolvedBranchId,
                tableId: tableId,
                tableName: tableName,
                guestCount: guestCount,
                allowReservedOverride: true,
              ).catchError((e) {
                debugPrint(
                    'PosCartPanel: seatTableDirectFirestore non-fatal or offline: $e');
                return <String, dynamic>{};
              }));
            }
          },
          onOccupiedTableTap: (tableId, tableName) {
            // Directly load table context — no redundant dialog
            pos.loadTableContext(tableId, tableName,
                branchIds: [resolvedBranchId]).catchError((e) {
              debugPrint('PosCartPanel: load table context failed: $e');
              if (!context.mounted) return;
              showAppErrorDialog(
                context,
                Exception(
                  'Could not load this table. ${PosService.displayTableActionError(e)}',
                ),
              );
            });
            if (dialogContext.mounted) Navigator.pop(dialogContext);
          },
        ),
      ),
    );
  }

  /// Transfer active orders from the currently selected table to a different
  /// available table. Stores `previousTableName`/`previousTableId` for KDS
  /// audit trail and updates branch floor plan statuses atomically.
  Future<void> _showTableChangeDialog(
      BuildContext context, PosService pos) async {
    final currentTableId = pos.selectedTableId;
    final currentTableName = pos.selectedTableName ?? 'Current';
    final branchId = pos.activeBranchId;
    if (currentTableId == null || branchId == null) return;

    if (pos.cartItems.isNotEmpty) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.orange),
              SizedBox(width: 8),
              Expanded(child: Text('Items in Cart')),
            ],
          ),
          content: Text(
            'You have ${pos.cartItems.length} unsaved item(s) in the cart. Transferring the table will move active orders only — please submit or clear your cart first if needed.\n\nContinue to transfer table?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Continue'),
            ),
          ],
        ),
      );
      if (proceed != true || !context.mounted) return;
    }

    // Show loading
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: CircularProgressIndicator(color: Color(0xFF8AB4F8)),
      ),
    );

    try {
      final branchSnap = await FirebaseFirestore.instance
          .collection('Branch')
          .doc(branchId)
          .get()
          .timeout(AppConstants.firestoreTimeout);

      if (!context.mounted) return;
      Navigator.pop(context); // close loading

      final rawTables = branchSnap.data()?['Tables'] ??
          branchSnap.data()?['DineInTables'] ??
          branchSnap.data()?['tables'];
      final tablesMap = rawTables is Map
          ? rawTables.map((key, value) => MapEntry(key.toString(), value))
          : <String, dynamic>{};

      // Get available tables (exclude current and tables with active QR sessions)
      final availableTables = tablesMap.entries.where((e) {
        final rawVal = e.value;
        final data = rawVal is Map<String, dynamic>
            ? Map<String, dynamic>.from(rawVal)
            : (rawVal is Map
                ? rawVal.map((k, v) => MapEntry(k.toString(), v))
                : <String, dynamic>{});
        final status = (data['status'] ?? 'available').toString().toLowerCase();
        final hasActiveQr = data['qrSessionActive'] == true;
        return status == 'available' && !hasActiveQr && e.key != currentTableId;
      }).toList();

      if (availableTables.isEmpty) {
        if (context.mounted) {
          /* snackbar suppressed in POS */
        }
        return;
      }

      if (!context.mounted) return;

      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.blueGrey.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.swap_horiz, color: Colors.blueGrey),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Transfer Table',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold)),
                    Text('From $currentTableName',
                        style:
                            TextStyle(fontSize: 12, color: Colors.grey[600])),
                  ],
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 340,
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: availableTables.length,
              separatorBuilder: (_, __) =>
                  Divider(height: 1, color: Theme.of(context).dividerColor),
              itemBuilder: (ctx, i) {
                final t = availableTables[i];
                final rawT = t.value;
                final data = rawT is Map<String, dynamic>
                    ? Map<String, dynamic>.from(rawT)
                    : (rawT is Map
                        ? rawT.map((k, v) => MapEntry(k.toString(), v))
                        : <String, dynamic>{});
                final tName = data['name']?.toString() ?? 'Table ${t.key}';
                final seats = data['seats']?.toString();
                return ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.green.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.table_bar,
                        color: Colors.green, size: 20),
                  ),
                  title: Text(tName,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: seats != null
                      ? Text('$seats seats',
                          style:
                              TextStyle(fontSize: 12, color: Colors.grey[500]))
                      : null,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  onTap: () async {
                    // Show transferring indicator
                    Navigator.pop(ctx);
                    if (!context.mounted) return;

                    showDialog(
                      context: context,
                      barrierDismissible: false,
                      builder: (_) => const Center(
                        child:
                            CircularProgressIndicator(color: Color(0xFF8AB4F8)),
                      ),
                    );

                    try {
                      // SERVER-SIDE TRANSFER: All validation, order
                      // migration, QR session/service request transfer,
                      // and table status updates happen atomically on the
                      // Firestore transfer keeps all active table state together.
                      final userScope = context.read<UserScopeService>();
                      final actor = PosMutationActor.current(
                        fallbackId: userScope.userIdentifier,
                        role: userScope.role,
                        branchIds: userScope.branchIds.isNotEmpty
                            ? userScope.branchIds
                            : [branchId],
                        isManager: PosService.canApproveCancellation(userScope),
                        isSuperAdmin:
                            userScope.isSuperAdmin || userScope.isDevAdmin,
                      );
                      await PosService.transferTable(
                        branchId: branchId,
                        sourceTableId: currentTableId,
                        sourceTableName: currentTableName,
                        targetTableId: t.key,
                        targetTableName: tName,
                        actor: actor,
                      );

                      // Update POS context to new table
                      await pos.loadTableContext(
                        t.key,
                        tName,
                        branchIds: [branchId],
                      );

                      if (context.mounted) {
                        Navigator.pop(context); // close loading
                      }
                    } catch (e) {
                      debugPrint('PosCartPanel: table transfer failed: $e');
                      if (context.mounted) {
                        Navigator.pop(context); // close loading
                        showAppErrorDialog(
                          context,
                          Exception(
                            'Could not transfer this table. ${PosService.displayTableActionError(e)}',
                          ),
                        );
                      }
                    }
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
          ],
        ),
      );
    } catch (e) {
      debugPrint('PosCartPanel: transfer dialog failed: $e');
      if (context.mounted) {
        Navigator.pop(context); // close loading
        showAppErrorDialog(
          context,
          Exception(
            'Could not open table transfer. ${PosService.displayTableActionError(e)}',
          ),
        );
      }
    }
  }

  Future<String?> _pickPosBranch(BuildContext context, List<String> branchIds) {
    final branchFilter = context.read<BranchFilterService>();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Choose branch'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: branchIds.map((branchId) {
              return ListTile(
                leading: const Icon(Icons.storefront_outlined,
                    color: Color(0xFF8AB4F8)),
                title: Text(branchFilter.getBranchName(branchId)),
                onTap: () => Navigator.pop(dialogContext, branchId),
              );
            }).toList(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  bool _isCancelling = false;

  Future<void> _confirmCancelOngoingOrder(
      BuildContext context, PosService pos) async {
    if (_isCancelling) return;
    _isCancelling = true;
    try {
      final userScope = context.read<UserScopeService>();
      final canCancelDirectly = PosService.canApproveCancellation(userScope);
      bool isManagerAuthorized = canCancelDirectly;
      String? verifiedPin;

      if (!canCancelDirectly) {
        // Prompt for Manager PIN to authorize immediate cancellation
        final tableName = pos.selectedTableName ?? 'Table';
        final pin = await showForceClearPinDialog(
          context,
          tableName: tableName,
          message: 'Manager authorization is required to cancel this active order.',
        );
        if (pin != null) {
          final branchId = pos.activeBranchId ??
              (userScope.branchIds.isNotEmpty ? userScope.branchIds.first : '');
          try {
            await pos.verifyManagerPin(
              branchId: branchId,
              tableId: pos.selectedTableId ?? 'pos_override',
              userScope: userScope,
              managerPin: pin,
            );
            isManagerAuthorized = true;
            verifiedPin = pin;
          } catch (e) {
            if (context.mounted) {
              showAppErrorDialog(
                context,
                Exception(PosService.displayTableActionError(e)),
              );
            }
            return;
          }
        } else {
          // If PIN prompt was dismissed, offer to send cancellation request
          if (!context.mounted) return;
          final sendReq = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Send Cancellation Request?'),
              content: const Text(
                'Manager authorization was not provided. Would you like to submit a cancellation request for manager review?',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Back'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Send Request'),
                ),
              ],
            ),
          );
          if (sendReq != true || !context.mounted) return;
        }
      }

      if (!context.mounted) return;

      final reason = await showDialog<String>(
        context: context,
        builder: (_) => CancellationReasonDialog(
          title: isManagerAuthorized ? 'Cancel Order?' : 'Request Cancellation?',
          confirmText: isManagerAuthorized ? 'Cancel Order' : 'Send Request',
          cancelText: 'Keep Order',
          reasons: CancellationReasons.orderReasons,
          themeColor: Colors.red,
        ),
      );

      if (reason == null || reason.trim().isEmpty) return;
      if (!context.mounted) return;

      _setLoading(true);
      try {
        var cancelledCount = 0;
        var requestedCount = 0;

        // Snapshot the list before iterating: notifyListeners() called inside
        // requestOrCancelOrder can rebuild the PosService state mid-loop.
        final ordersToCancel = List<DocumentSnapshot>.from(pos.ongoingOrders);

        // Fallback: if the ongoing-orders list is empty but we still have a
        // known order ID (e.g. sync is in-flight), cancel that order directly.
        if (ordersToCancel.isEmpty) {
          final fallbackId = pos.existingOrderId;
          if (fallbackId != null && fallbackId.isNotEmpty) {
            final result = await pos.requestOrCancelOrder(
              orderId: fallbackId,
              userScope: userScope,
              reason: reason.trim(),
              tableId: pos.selectedTableId,
              branchIds:
                  pos.activeBranchId != null ? [pos.activeBranchId!] : null,
              source: 'pos_cart',
              isManagerAuthorized: isManagerAuthorized,
              managerPin: verifiedPin,
            );
            if (result.isCancelled) {
              cancelledCount++;
            } else if (result.isRequested) {
              requestedCount++;
            }
          } else {
            if (context.mounted) {
              /* snackbar suppressed in POS */
            }
            return;
          }
        } else {
          for (final doc in ordersToCancel) {
            final rawData = doc.data();
            final data = rawData is Map
                ? Map<String, dynamic>.from(rawData)
                : <String, dynamic>{};
            if (data.isEmpty) continue;
            final result = await pos.requestOrCancelOrder(
              orderId: doc.id,
              userScope: userScope,
              reason: reason.trim(),
              tableId: data['tableId']?.toString() ?? pos.selectedTableId,
              branchIds: _orderBranchIds(data, pos),
              source: 'pos_cart',
              isManagerAuthorized: isManagerAuthorized,
              managerPin: verifiedPin,
            );
            if (result.isCancelled) {
              cancelledCount++;
            } else if (result.isRequested) {
              requestedCount++;
            }
          }
        }

        if (cancelledCount > 0 && requestedCount == 0) {
          pos.clearCart();
        }
        if (context.mounted && requestedCount > 0) {
          /* snackbar suppressed in POS */
        }
      } catch (e) {
        debugPrint('PosCartPanel: cancel/send cancellation failed: $e');
        final message = PosService.displayTableActionError(e);
        if (context.mounted) {
          showAppErrorDialog(
            context,
            Exception(
              isManagerAuthorized
                  ? 'Could not cancel this order. $message'
                  : 'Could not send cancellation request. $message',
            ),
          );
        }
      } finally {
        _setLoading(false);
      }
    } finally {
      if (mounted) {
        setState(() => _isCancelling = false);
      }
    }
  }

  static void _showRestrictedActionDialog(
      BuildContext context, String message) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.warning_amber_rounded, color: Colors.red),
            ),
            const SizedBox(width: 12),
            const Text('Action Blocked'),
          ],
        ),
        content: Text(
          message,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF8AB4F8),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: Text('OK',
                style: TextStyle(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF303134)
                        : Colors.white)),
          ),
        ],
      ),
    );
  }
}

// ── Order Type Chip ───────────────────────────────────────────
class _OrderTypeSegment extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final bool enabled;
  final VoidCallback onTap;

  const _OrderTypeSegment({
    required this.label,
    required this.icon,
    required this.isSelected,
    this.enabled = true,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final primary = colors.primary;

    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
        decoration: BoxDecoration(
          color: !enabled
              ? Colors.transparent
              : isSelected
                  ? primary
                  : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          boxShadow: isSelected && enabled
              ? [
                  BoxShadow(
                    color: primary.withValues(alpha: 0.3),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  )
                ]
              : [],
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 16,
              color: !enabled
                  ? colors.textMuted
                  : isSelected
                      ? colors.onPrimary
                      : colors.textSecondary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                  color: !enabled
                      ? colors.textMuted
                      : isSelected
                          ? colors.onPrimary
                          : colors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Ongoing Order Item Tile ────────────────────────────────────
class _OngoingOrderItemTile extends StatelessWidget {
  final Map<String, dynamic> item;
  final String orderId;
  final int itemIndex;
  final String orderStatus;
  final List<String> branchIds;
  final ValueChanged<bool> onLoadingChanged;

  const _OngoingOrderItemTile({
    required this.item,
    required this.orderId,
    required this.itemIndex,
    required this.orderStatus,
    required this.branchIds,
    required this.onLoadingChanged,
  });

  @override
  Widget build(BuildContext context) {
    final pos = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    final name = item['name']?.toString() ?? 'Item';
    final qty = (item['quantity'] as num? ?? 1).toInt();
    final price = (item['price'] as num? ?? 0).toDouble();
    final subtotal = (item['total'] as num? ?? (price * qty)).toDouble();

    final rawAddons = item['addons'] ?? item['addOns'] ?? item['modifiers'] ?? item['extras'];
    final List<String> addonLabels = [];
    if (rawAddons is Iterable) {
      for (final a in rawAddons) {
        if (a is Map) {
          final aName = (a['name'] ?? a['title'] ?? '').toString().trim();
          final rawCount = a['count'] ?? a['quantity'] ?? a['qty'] ?? 1;
          final count = (rawCount is num)
              ? rawCount.toInt()
              : (int.tryParse(rawCount?.toString() ?? '') ?? 1);
          final prefix = count > 1 ? '${count}x ' : '';
          if (aName.isNotEmpty) addonLabels.add('$prefix$aName');
        } else if (a != null && a.toString().trim().isNotEmpty) {
          addonLabels.add(a.toString().trim());
        }
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Theme.of(context).scaffoldBackgroundColor,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              '${qty}x',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: Colors.grey[600],
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: TextStyle(
                    fontSize: 13,
                    color: Colors.grey[600],
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (addonLabels.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '+ ${addonLabels.join(', ')}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: Color(0xFF8AB4F8),
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (item['notes'] != null &&
                    item['notes'].toString().isNotEmpty)
                  Text(
                    item['notes'].toString(),
                    style: TextStyle(
                      fontSize: 10,
                      color: Colors.grey[400],
                      fontStyle: FontStyle.italic,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          Text(
            '${AppConstants.currencySymbol}${subtotal.toStringAsFixed(2)}',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Colors.grey[500],
            ),
          ),
          IconButton(
            onPressed: () => _confirmRemoveOngoingItem(context, pos, userScope),
            icon: const Icon(Icons.delete_outline,
                size: 16, color: Colors.redAccent),
            tooltip: 'Remove Item',
            constraints: const BoxConstraints(),
            padding: const EdgeInsets.all(4),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmRemoveOngoingItem(
      BuildContext context, PosService pos, UserScopeService userScope) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Item?'),
        content: const Text(
            'Are you sure you want to remove this item from the order?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep Item')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Remove'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      if (!context.mounted) return;
      // Local status check to avoid masked exception issues on Web
      final normalizedStatus = orderStatus.trim().toLowerCase();
      if (normalizedStatus == AppConstants.statusPrepared ||
          normalizedStatus == AppConstants.statusServed ||
          normalizedStatus == AppConstants.statusPaid ||
          normalizedStatus == 'completed' ||
          normalizedStatus == AppConstants.statusDelivered ||
          normalizedStatus == AppConstants.statusCancelled) {
        _PosCartPanelState._showRestrictedActionDialog(
          context,
          "Cannot remove items from an order that is already ${orderStatus.toUpperCase()}.",
        );
        return;
      }

      onLoadingChanged(true);
      try {
        await pos.removeItemFromOrder(
          orderId: orderId,
          itemIndex: itemIndex,
          userScope: userScope,
          branchIds: branchIds.isNotEmpty
              ? branchIds
              : [
                  if ((pos.activeBranchId ?? '').trim().isNotEmpty)
                    pos.activeBranchId!.trim(),
                ],
        );
      } catch (e) {
        if (context.mounted) {
          showAppErrorDialog(
            context,
            Exception('Failed to remove item: ${PosService.displayError(e)}'),
          );
        }
      } finally {
        onLoadingChanged(false);
      }
    }
  }
}

// ── Cart Item Tile ────────────────────────────────────────────
// PERF FIX: Quantity taps update visually immediately, then the service commit
// is debounced. Pending commits are flushed before submit/payment and dispose
// so quick navigation cannot lose the last tap.
class _CartItemTile extends StatefulWidget {
  final PosCartItem item;
  final int itemIndex;
  final VoidCallback onIncrement;
  final VoidCallback onDecrement;
  final VoidCallback onRemove;
  final ValueChanged<String> onNotesChanged;
  final ValueChanged<int>? onSetQty;

  const _CartItemTile({
    required this.item,
    required this.itemIndex,
    required this.onIncrement,
    required this.onDecrement,
    required this.onRemove,
    required this.onNotesChanged,
    this.onSetQty,
  });

  @override
  State<_CartItemTile> createState() => _CartItemTileState();
}

class _CartItemTileState extends State<_CartItemTile> {
  Timer? _debounce;
  late int _displayQuantity;
  int? _pendingQuantity;

  @override
  void initState() {
    super.initState();
    _displayQuantity = widget.item.quantity;
    _CartQuantityFlushRegistry.register(_flushPendingQuantity);
  }

  @override
  void didUpdateWidget(covariant _CartItemTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pendingQuantity == null ||
        widget.item.quantity == _pendingQuantity ||
        oldWidget.item.productId != widget.item.productId ||
        oldWidget.itemIndex != widget.itemIndex) {
      _displayQuantity = widget.item.quantity;
      if (widget.item.quantity == _pendingQuantity) {
        _pendingQuantity = null;
      }
    }
  }

  @override
  void dispose() {
    _CartQuantityFlushRegistry.unregister(_flushPendingQuantity);
    _debounce?.cancel();
    super.dispose();
  }

  void _queueQuantity(int nextQuantity) {
    final quantity =
        nextQuantity.clamp(0, PosService.maxQuantityPerItem).toInt();
    setState(() {
      _displayQuantity = quantity;
      _pendingQuantity = quantity;
    });
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), _flushPendingQuantity);
  }

  void _flushPendingQuantity() {
    final quantity = _pendingQuantity;
    if (quantity == null) return;
    _pendingQuantity = null;
    _debounce?.cancel();
    if (widget.onSetQty != null) {
      widget.onSetQty!(quantity);
      return;
    }
    if (quantity > widget.item.quantity) {
      for (var i = widget.item.quantity; i < quantity; i++) {
        widget.onIncrement();
      }
    } else if (quantity < widget.item.quantity) {
      for (var i = widget.item.quantity; i > quantity; i--) {
        widget.onDecrement();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // C4 FIX: Use composite key to prevent Dismissible collision when the
    // same product appears multiple times with different add-ons/notes.
    return Dismissible(
      key: ValueKey('${widget.item.productId}_${widget.itemIndex}'),
      direction: DismissDirection.endToStart,
      onDismissed: (_) => widget.onRemove(),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: Colors.red,
        child: Icon(Icons.delete_outline,
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF303134)
                : Colors.white),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final colors = context.appColors;
          final compact = constraints.maxWidth < 430;
          final textSecondary = colors.textSecondary;
          final accent = colors.primary;
          final item = widget.item;
          final displaySubtotal = _displayQuantity == item.quantity
              ? item.subtotal
              : item.copyWith(quantity: _displayQuantity).subtotal;

          Widget itemDetails() => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                    maxLines: compact ? 3 : 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${AppConstants.currencySymbol}${item.price.toStringAsFixed(2)}',
                    style: TextStyle(
                      fontSize: 12,
                      color: textSecondary,
                    ),
                  ),
                  // ── Add-ons Display ──
                  if (item.addons.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: item.addons.map((addon) {
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 2),
                            child: Row(
                              children: [
                                Container(
                                  width: 4,
                                  height: 4,
                                  decoration: const BoxDecoration(
                                    color: Color(0xFF8AB4F8),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '${addon.count > 1 ? "${addon.count}x " : ""}${addon.name} (+${AppConstants.currencySymbol}${addon.totalPrice.toStringAsFixed(2)})',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: colors.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  if (item.notes.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(Icons.notes, size: 12, color: colors.warning),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            item.notes,
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.warning,
                              fontStyle: FontStyle.italic,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              );

          Widget quantityControls() => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _QuantityButton(
                    icon: Icons.remove,
                    onTap: () => _queueQuantity(_displayQuantity - 1),
                    color: colors.danger,
                  ),
                  Container(
                    constraints: BoxConstraints(minWidth: compact ? 30 : 36),
                    padding: EdgeInsets.symmetric(horizontal: compact ? 5 : 8),
                    child: Text(
                      '$_displayQuantity',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: compact ? 14 : 15,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  _QuantityButton(
                    icon: Icons.add,
                    onTap: () => _queueQuantity(_displayQuantity + 1),
                    color: colors.success,
                  ),
                ],
              );

          Widget subtotalChip() => Container(
                constraints: BoxConstraints(
                  minWidth: compact ? 0 : 66,
                  maxWidth: compact ? 104 : 76,
                ),
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 8 : 0,
                  vertical: compact ? 4 : 0,
                ),
                decoration: compact
                    ? BoxDecoration(
                        color: accent.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.20),
                        ),
                      )
                    : null,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    '${AppConstants.currencySymbol}${displaySubtotal.toStringAsFixed(2)}',
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: compact ? 13 : 14,
                      fontWeight: FontWeight.bold,
                      color: accent,
                    ),
                  ),
                ),
              );

          Widget noteAction() {
            if (item.notes.isNotEmpty) return const SizedBox.shrink();
            return InkWell(
              onTap: () => _showNotesDialog(context),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.edit_note, size: 14, color: colors.textMuted),
                  const SizedBox(width: 4),
                  Text(
                    'Add note',
                    style: TextStyle(fontSize: 11, color: colors.textMuted),
                  ),
                ],
              ),
            );
          }

          Widget setQtyAction() {
            if (widget.onSetQty == null) return const SizedBox.shrink();
            return InkWell(
              onTap: () async {
                final result = await showBulkOrderDialog(
                  context,
                  productId: item.productId,
                  productName: item.name,
                  price: item.price,
                  addons: item.addons,
                  initialQuantity: item.quantity,
                  initialNotes: item.notes,
                );
                if (result != null && mounted) {
                  _queueQuantity(result.quantity);
                  _flushPendingQuantity();
                  if (result.notes != item.notes) {
                    widget.onNotesChanged(result.notes);
                  }
                }
              },
              borderRadius: BorderRadius.circular(6),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: accent.withValues(alpha: 0.2)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.format_list_numbered_rounded,
                        size: 11, color: accent),
                    const SizedBox(width: 4),
                    Text(
                      'Set Qty',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: accent,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 16,
              vertical: 10,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (compact) ...[
                  itemDetails(),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      quantityControls(),
                      const Spacer(),
                      subtotalChip(),
                    ],
                  ),
                ] else ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: itemDetails()),
                      const SizedBox(width: 8),
                      quantityControls(),
                      const SizedBox(width: 8),
                      subtotalChip(),
                    ],
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      noteAction(),
                      setQtyAction(),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showNotesDialog(BuildContext context) {
    final controller = TextEditingController(text: widget.item.notes);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.notes, color: Colors.orange),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Note for ${widget.item.name}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 460,
          child: TouchDialogKeyboardHost(
            child: SingleChildScrollView(
              child: Builder(
                builder: (noteCtx) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: controller,
                      maxLines: 3,
                      onTap: () => TouchKeyboardScope.openFor(
                        noteCtx,
                        controller,
                        label: 'Kitchen Note',
                      ),
                      decoration: InputDecoration(
                        hintText: 'E.g. No onions, Extra spicy...',
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12)),
                        suffixIcon: TouchKeyboardSuffixButton(
                          textController: controller,
                          label: 'Kitchen Note',
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: const [
                        'No Onions',
                        'Extra Spicy',
                        'Mild',
                        'No Ice',
                        'Less Sugar',
                        'Pack Separately',
                      ].map((preset) {
                        return ActionChip(
                          label: Text(preset, style: const TextStyle(fontSize: 12)),
                          onPressed: () {
                            final current = controller.text.trim();
                            final next = current.isEmpty
                                ? preset
                                : '$current, $preset';
                            controller.value = TextEditingValue(
                              text: next,
                              selection: TextSelection.collapsed(
                                  offset: next.length),
                            );
                          },
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            onPressed: () {
              widget.onNotesChanged(controller.text);
              Navigator.pop(ctx);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF8AB4F8),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: Text('Save',
                style: TextStyle(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF303134)
                        : Colors.white)),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }
}

// ── Quantity Button ────────────────────────────────────────────
class _QuantityButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final Color color;

  const _QuantityButton({
    required this.icon,
    required this.onTap,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Icon(icon, size: 16, color: color),
      ),
    );
  }
}

// ── Floor Plan Dialog ───────────────────────────────────────
class _FloorPlanDialog extends StatefulWidget {
  final String branchId;
  final void Function(TableReservation hold)? onSeatReservation;
  final void Function(String tableId, String tableName, [int? seats]) onSelect;
  final void Function(String tableId, String tableName) onOccupiedTableTap;

  const _FloorPlanDialog({
    required this.branchId,
    this.onSeatReservation,
    required this.onSelect,
    required this.onOccupiedTableTap,
  });

  @override
  State<_FloorPlanDialog> createState() => _FloorPlanDialogState();
}

class _FloorPlanDialogState extends State<_FloorPlanDialog> {
  String _selectedFloor = 'All';
  late final ReservationService _reservationService;
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>?
      _activeOrdersStream;
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _tablesStream;
  Stream<List<TableReservation>>? _reservationsStream;
  String? _cachedBranchId;

  @override
  void initState() {
    super.initState();
    _reservationService = ReservationService();
  }

  void _ensureStreams(BuildContext context) {
    final branchId = widget.branchId.trim().isNotEmpty
        ? widget.branchId.trim()
        : (context.read<PosService>().activeBranchId ?? '').trim();
    if (branchId.isEmpty || branchId == _cachedBranchId) return;
    _cachedBranchId = branchId;
    _activeOrdersStream =
        PosOrderQueryService.activeDineInOrdersStream([branchId]);
    _tablesStream = FirebaseFirestore.instance
        .collection('Branch')
        .doc(branchId)
        .snapshots();
    _reservationsStream = _reservationService.streamActiveReservationsForDate(
      branchId,
      TimeUtils.nowQatar(),
    );
  }

  @override
  Widget build(BuildContext context) {
    _ensureStreams(context);
    const dialogInset = EdgeInsets.symmetric(horizontal: 24, vertical: 20);
    final dialogBounds = ResponsiveHelper.dialogConstraints(
      context,
      maxWidth: 700,
      maxHeight: 560,
      insetPadding: dialogInset,
    );
    return Dialog(
      insetPadding: dialogInset,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: dialogBounds,
        child: SizedBox(
          width: dialogBounds.maxWidth,
          height: dialogBounds.maxHeight,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
            // ── Header ──
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF8AB4F8).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.map_outlined,
                      color: Color(0xFF8AB4F8), size: 24),
                ),
                const SizedBox(width: 14),
                const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Floor Plan',
                        style: TextStyle(
                            fontSize: 20, fontWeight: FontWeight.bold)),
                    Text('Tap an available table to select',
                        style: TextStyle(fontSize: 12, color: Colors.grey)),
                  ],
                ),
                const Spacer(),
                // Legend
                _buildLegendDot(Colors.green, 'Available'),
                const SizedBox(width: 12),
                _buildLegendDot(Colors.red, 'Occupied'),
                const SizedBox(width: 12),
                _buildLegendDot(Colors.orange, 'Reserved'),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, color: Colors.grey),
                ),
              ],
            ),
            const SizedBox(height: 16),
            // ── Floor Plan Grid (cross-reference active orders & reservations) ──
            Expanded(
              child: StreamBuilder<List<TableReservation>>(
                stream: _reservationsStream,
                builder: (context, reservationsSnapshot) {
                  final activeReservations =
                      reservationsSnapshot.data ?? const <TableReservation>[];
                  final reservationsByTable = <String, List<TableReservation>>{};
                  for (final r in activeReservations) {
                    if (!r.isUpcoming) continue;
                    for (final tid in r.effectiveTableIds) {
                      if (tid.trim().isEmpty) continue;
                      reservationsByTable.putIfAbsent(tid, () => []).add(r);
                    }
                  }
                  return StreamBuilder<
                      List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
                    // Stream of active dine-in orders that have a tableId
                    stream: _activeOrdersStream ??
                        _getActiveTableOrdersStream(context),
                    builder: (context, ordersSnapshot) {
                      final orderStreamHealthy =
                          !ordersSnapshot.hasError && ordersSnapshot.hasData;
                      // Build set of occupied table IDs from active orders
                      final occupiedTableIds = <String>{};
                      if (ordersSnapshot.hasData) {
                        for (final doc in ordersSnapshot.data!) {
                          final data = PosService.normalizeOrderDataForPos(
                            doc.data(),
                            fallbackOrderId: doc.id,
                          );
                          final tid = data['tableId']?.toString();
                          if (tid != null &&
                              tid.isNotEmpty &&
                              PosService.isActiveTableOccupyingOrderData(
                                data,
                                tableId: tid,
                              )) {
                            occupiedTableIds.add(tid);
                          }
                        }
                      }

                      return StreamBuilder(
                        stream: _tablesStream ?? _getTablesStream(context),
                        builder: (context, AsyncSnapshot snapshot) {
                      if (ordersSnapshot.hasError) {
                        return _FloorPlanNotice(
                          icon: Icons.warning_amber_rounded,
                          title: 'Could not load active table orders',
                          message:
                              'The floor plan is still available. Refresh or try again if occupied tables look stale.',
                          color: Colors.orange,
                        );
                      }
                      if (snapshot.hasError) {
                        LargeScreenErrorState.logTechnical(
                          'PosCartPanel.floorTables',
                          snapshot.error,
                        );
                        return _FloorPlanNotice(
                          icon: Icons.warning_amber_rounded,
                          title: 'Could not load tables',
                          message:
                              'Refresh the table dialog. If table status still looks stale, contact an admin.',
                          color: Colors.orange,
                        );
                      }
                      if (snapshot.connectionState == ConnectionState.waiting &&
                          !snapshot.hasData) {
                        return const Center(
                            child: CircularProgressIndicator(
                                color: Color(0xFF8AB4F8)));
                      }

                      if (!snapshot.hasData || snapshot.data == null) {
                        return Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.table_bar,
                                  size: 64, color: Colors.grey[300]),
                              const SizedBox(height: 16),
                              const Text('No tables configured',
                                  style: TextStyle(
                                      fontSize: 16, color: Colors.grey)),
                              const SizedBox(height: 8),
                              Text('Set up tables in Settings',
                                  style: TextStyle(
                                      fontSize: 13, color: Colors.grey[400])),
                            ],
                          ),
                        );
                      }

                      final rawBranchData = snapshot.data!.data();
                      final branchData = rawBranchData is Map<String, dynamic>
                          ? rawBranchData
                          : rawBranchData is Map
                              ? Map<String, dynamic>.from(rawBranchData)
                              : <String, dynamic>{};
                      final tables =
                          TableDataUtils.tablesFromBranch(branchData);

                      if (tables.isEmpty) {
                        return Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.table_bar,
                                  size: 64, color: Colors.grey[300]),
                              const SizedBox(height: 16),
                              const Text('No tables found',
                                  style: TextStyle(
                                      fontSize: 16, color: Colors.grey)),
                            ],
                          ),
                        );
                      }

                      final tableEntries = tables.entries.toList()
                        ..sort((a, b) {
                          final dataA = TableDataUtils.tableMap(a.value);
                          final dataB = TableDataUtils.tableMap(b.value);
                          return TableDataUtils.name(a.key, dataA)
                              .compareTo(TableDataUtils.name(b.key, dataB));
                        });

                      // Extract unique zones/floors
                      final zones = <String>{'All'};
                      for (final entry in tableEntries) {
                        final data = TableDataUtils.tableMap(entry.value);
                        final zone = TableDataUtils.zone(data);
                        if (zone.isNotEmpty && zone.toLowerCase() != 'all') {
                          zones.add(zone);
                        }
                      }

                      // Filter by selected floor/zone
                      final filtered = _selectedFloor == 'All'
                          ? tableEntries
                          : tableEntries.where((e) {
                              final data = TableDataUtils.tableMap(e.value);
                              final zone = TableDataUtils.zone(data);
                              return zone.toLowerCase().trim() ==
                                  _selectedFloor.toLowerCase().trim();
                            }).toList();

                      return Column(
                        children: [
                          // Zone/Floor tabs
                          if (zones.length > 1)
                            SizedBox(
                              height: 38,
                              child: ListView(
                                scrollDirection: Axis.horizontal,
                                children: zones.map((zone) {
                                  final isSelected =
                                      _selectedFloor.toLowerCase().trim() ==
                                          zone.toLowerCase().trim();
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: FilterChip(
                                      showCheckmark: false,
                                      label: Text(zone),
                                      selected: isSelected,
                                      selectedColor: const Color(0xFF8AB4F8),
                                      labelStyle: TextStyle(
                                        color: isSelected
                                            ? Colors.white
                                            : Colors.grey[700],
                                        fontWeight: isSelected
                                            ? FontWeight.bold
                                            : FontWeight.w500,
                                        fontSize: 12,
                                      ),
                                      onSelected: (_) =>
                                          setState(() => _selectedFloor = zone),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(20),
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                          if (zones.length > 1) const SizedBox(height: 12),
                          // Tables grid or empty floor state
                          if (filtered.isEmpty)
                            Expanded(
                              child: Center(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.deck_outlined,
                                        size: 48, color: Colors.grey[400]),
                                    const SizedBox(height: 12),
                                    Text(
                                      'No tables on "$_selectedFloor"',
                                      style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.grey[700]),
                                    ),
                                    const SizedBox(height: 8),
                                    OutlinedButton(
                                      onPressed: () =>
                                          setState(() => _selectedFloor = 'All'),
                                      child: const Text('View All Tables'),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          else
                            Expanded(
                              child: LayoutBuilder(
                                builder: (context, gridConstraints) {
                                  final cols =
                                      gridConstraints.maxWidth < 520 ? 3 : 4;
                                  return GridView.builder(
                                    gridDelegate:
                                        SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: cols,
                                      crossAxisSpacing: 12,
                                      mainAxisSpacing: 12,
                                      childAspectRatio: cols == 3 ? 1.05 : 1.1,
                                    ),
                                    itemCount: filtered.length,
                                    itemBuilder: (context, index) {
                                      final entry = filtered[index];
                                      final rawEntry = entry.value;
                                      final tableData =
                                          rawEntry is Map<String, dynamic>
                                              ? Map<String, dynamic>.from(
                                                  rawEntry)
                                              : (rawEntry is Map
                                                  ? rawEntry.map((k, v) =>
                                                      MapEntry(
                                                          k.toString(), v))
                                                  : <String, dynamic>{});
                                      return _FloorPlanTable(
                                        tableId: entry.key,
                                        tableData: tableData,
                                        occupiedTableIds: occupiedTableIds,
                                        reservations:
                                            reservationsByTable[entry.key] ??
                                                const <TableReservation>[],
                                        reservationService: _reservationService,
                                        orderStreamHealthy: orderStreamHealthy,
                                        branchId: widget.branchId,
                                        onSeatReservation:
                                            widget.onSeatReservation,
                                        onSelect: widget.onSelect,
                                        onOccupiedTap:
                                            widget.onOccupiedTableTap,
                                        onLongPress: (tableId, tableName) {
                                          final pos =
                                              context.read<PosService>();
                                          final branchId =
                                              pos.activeBranchId ?? '';
                                          if (branchId.isNotEmpty) {
                                            _showForceClearDialog(
                                              context,
                                              tableId,
                                              tableName,
                                              branchId,
                                            );
                                          }
                                        },
                                      );
                                    },
                                  );
                                },
                              ),
                            ),
                        ],
                      );
                    },
                  );
                },
              );
                },
              ),
            ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLegendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(fontSize: 11, color: Colors.grey[600])),
      ],
    );
  }

  Stream? _getTablesStream(BuildContext context) {
    try {
      final pos = context.read<PosService>();
      final branchId = pos.activeBranchId ?? '';
      if (branchId.isEmpty) return null;
      return FirebaseFirestore.instance
          .collection('Branch')
          .doc(branchId)
          .snapshots();
    } catch (e) {
      return null;
    }
  }

  /// Query active orders that occupy tables (dine-in orders that are not yet
  /// paid/collected/delivered/cancelled).
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>?
      _getActiveTableOrdersStream(BuildContext context) {
    try {
      final pos = context.read<PosService>();
      final branchId = pos.activeBranchId ?? '';
      if (branchId.isEmpty) return null;
      return PosOrderQueryService.activeDineInOrdersStream([branchId]);
    } catch (e) {
      return null;
    }
  }

  Future<void> _showForceClearDialog(BuildContext context, String tableId,
      String tableName, String branchId) async {
    try {
      final userScope = context.read<UserScopeService>();
      final pos = context.read<PosService>();
      final result = await executeForceClearWithPrompts(
        context,
        posService: pos,
        userScope: userScope,
        branchId: branchId,
        tableId: tableId,
        tableName: tableName,
      );
      if (result == null) return;
    } catch (e) {
      if (context.mounted) {
        showAppErrorDialog(
          context,
          Exception(PosService.displayTableActionError(e)),
        );
      }
    }
  }
}

class _FloorPlanNotice extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final Color color;

  const _FloorPlanNotice({
    required this.icon,
    required this.title,
    required this.message,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: color),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Colors.grey[600]),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

// ── Individual Floor Plan Table Shape ───────────────────────────
class _FloorPlanTable extends StatelessWidget {
  static final Set<String> _busyQuickActionTableIds = <String>{};

  final String tableId;
  final Map<String, dynamic> tableData;
  final Set<String> occupiedTableIds;
  final List<TableReservation> reservations;
  final ReservationService? reservationService;
  final bool orderStreamHealthy;
  final String branchId;
  final void Function(TableReservation hold)? onSeatReservation;
  final void Function(String tableId, String tableName, [int? seats]) onSelect;
  final void Function(String tableId, String tableName) onOccupiedTap;
  final void Function(String tableId, String tableName)? onLongPress;

  const _FloorPlanTable({
    required this.tableId,
    required this.tableData,
    required this.occupiedTableIds,
    this.reservations = const <TableReservation>[],
    this.reservationService,
    this.orderStreamHealthy = true,
    required this.branchId,
    this.onSeatReservation,
    required this.onSelect,
    required this.onOccupiedTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final tableName = tableData['name']?.toString() ?? tableId;
    final seatsRaw = tableData['seats'];
    final int? seats =
        seatsRaw != null ? int.tryParse(seatsRaw.toString()) : null;
    final shape = (tableData['shape'] ?? 'rectangle').toString().toLowerCase();

    final pos = context.watch<PosService>();
    final rawFirestoreStatus =
        (tableData['status'] ?? 'available').toString().trim().toLowerCase();
    final optimisticStatus =
        pos.getOptimisticTableStatus(tableId)?.trim().toLowerCase();
    final String tableStatus;
    if (optimisticStatus != null && optimisticStatus.isNotEmpty) {
      if (rawFirestoreStatus == optimisticStatus ||
          ((rawFirestoreStatus == 'dirty' || rawFirestoreStatus == 'available') &&
              optimisticStatus == 'occupied')) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          pos.clearOptimisticTableStatus(tableId);
        });
        tableStatus = rawFirestoreStatus;
      } else {
        tableStatus = optimisticStatus;
      }
    } else {
      tableStatus = rawFirestoreStatus;
    }

    final effectiveReservationService = reservationService ?? ReservationService();
    final bool isOccupiedByOrder = occupiedTableIds.contains(tableId);
    final nowQatar = TimeUtils.nowQatar();
    final activeTodayReservations = reservations
        .where((r) =>
            r.isUpcoming &&
            r.dateTime.year == nowQatar.year &&
            r.dateTime.month == nowQatar.month &&
            r.dateTime.day == nowQatar.day)
        .toList()
      ..sort((a, b) => a.dateTime.compareTo(b.dateTime));
    final bool isReservationHold = activeTodayReservations.any(
      (r) => effectiveReservationService.shouldHoldTable(
        r.dateTime,
        durationMinutes: r.durationMinutes,
      ),
    );
    final bool isDirtyRaw = tableStatus == 'dirty';
    final bool isQrActive = (tableData['qrSessionActive'] == true) &&
        (tableData['qrSessionId']?.toString().trim().isNotEmpty ?? false);
    final occupiedSource = tableData['occupiedSource']?.toString();
    final occupiedResId = tableData['occupiedReservationId']?.toString();
    final bool isReservationOccupied = occupiedSource == 'reservation';
    final holdExpiresRaw = tableData['seatingHoldExpiresAt'];
    DateTime? holdExpiresAt;
    if (holdExpiresRaw is Timestamp) {
      holdExpiresAt = holdExpiresRaw.toDate();
    } else if (holdExpiresRaw is num) {
      holdExpiresAt = DateTime.fromMillisecondsSinceEpoch(
        holdExpiresRaw.toInt(),
      );
    }
    final bool isActiveSeatingHold = occupiedSource == 'seating_hold' &&
        (holdExpiresAt == null || holdExpiresAt.isAfter(DateTime.now()));
    final bool isReservationSeated = tableStatus == 'occupied' &&
        (occupiedSource == 'reservation' ||
            occupiedSource == 'reservation_seated' ||
            (occupiedResId != null && occupiedResId.isNotEmpty));

    final currentOrderId = tableData['currentOrderId']?.toString().trim() ?? '';
    final rawActiveOrderIds = tableData['activeOrderIds'];
    final bool hasActiveOrderRef = currentOrderId.isNotEmpty ||
        (rawActiveOrderIds is List && rawActiveOrderIds.isNotEmpty);

    final dynamic occupiedAtRaw = tableData['occupiedAt'] ??
        tableData['lastTableReconciledAt'] ??
        tableData['seatedAt'];
    DateTime? occupiedAt;
    if (occupiedAtRaw is Timestamp) {
      occupiedAt = occupiedAtRaw.toDate();
    } else if (occupiedAtRaw is num) {
      occupiedAt = DateTime.fromMillisecondsSinceEpoch(occupiedAtRaw.toInt());
    } else if (occupiedAtRaw is String) {
      occupiedAt = DateTime.tryParse(occupiedAtRaw);
    }

    final bool isRecentlyOccupied = occupiedAt != null &&
        DateTime.now().difference(occupiedAt).inHours < 4;

    // Match DineInFloorPlanPanel precedence:
    // occupied (live order / active seating hold / seated reservation) > dirty > reserved > available.
    final bool isStaleOccupied = orderStreamHealthy &&
        tableStatus == 'occupied' &&
        !isOccupiedByOrder &&
        !isQrActive &&
        !isReservationOccupied &&
        !isReservationSeated &&
        !isRecentlyOccupied &&
        !isActiveSeatingHold &&
        !hasActiveOrderRef &&
        occupiedSource != 'pos_order' &&
        occupiedSource != 'pos' &&
        occupiedSource != 'walkin';

    final bool isOccupied = isOccupiedByOrder ||
        isActiveSeatingHold ||
        ((isReservationOccupied || (isReservationSeated && !isStaleOccupied)) &&
            !isDirtyRaw);
    final bool isDirty = !isOccupied && isDirtyRaw;
    final bool isReserved = !isOccupied &&
        !isDirty &&
        (tableStatus == 'reserved' || isReservationHold);
    final bool isAvailable = !isOccupied &&
        !isReserved &&
        !isDirty &&
        !isStaleOccupied &&
        tableStatus != 'occupied';

    // Color coding (aligned with DineInFloorPlanPanel)
    Color borderColor;
    Color bgColor;
    Color textColor;

    if (isDirty) {
      borderColor = Colors.brown;
      bgColor = Colors.brown.withValues(alpha: 0.08);
      textColor = Colors.brown[800]!;
    } else if (isQrActive && isAvailable) {
      borderColor = Colors.cyan;
      bgColor = Colors.cyan.withValues(alpha: 0.08);
      textColor = Colors.cyan[800]!;
    } else if (isOccupied || (tableStatus == 'occupied' && !isStaleOccupied)) {
      borderColor = Colors.red;
      bgColor = Colors.red.withValues(alpha: 0.08);
      textColor = Colors.red[800]!;
    } else if (isStaleOccupied) {
      borderColor = Colors.amber;
      bgColor = Colors.amber.withValues(alpha: 0.12);
      textColor = Colors.amber[900]!;
    } else if (isReserved) {
      borderColor = Colors.orange;
      bgColor = Colors.orange.withValues(alpha: 0.08);
      textColor = Colors.orange[800]!;
    } else {
      borderColor = Colors.green;
      bgColor = Colors.green.withValues(alpha: 0.08);
      textColor = Colors.green[800]!;
    }

    final isRound = shape == 'circle' || shape == 'round';

    return Tooltip(
      message: isDirty
          ? 'Needs Cleaning - tap to clean'
          : isAvailable
              ? 'Tap to select'
              : isReserved
                  ? 'Reserved'
                  : isStaleOccupied
                      ? 'Stuck occupied - tap to force clear'
                      : 'Occupied',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () async {
            if (isDirty) {
              final clean = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Row(
                    children: [
                      Icon(Icons.cleaning_services, color: Colors.brown[800]),
                      const SizedBox(width: 8),
                      const Text('Table Needs Cleaning'),
                    ],
                  ),
                  content: Text(
                      'Table $tableName needs cleaning.\n\nMark it as clean and make it available?'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('No'),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.brown,
                          foregroundColor: Colors.white),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Yes, Mark Clean'),
                    ),
                  ],
                ),
              );
              if (clean == true && context.mounted) {
                final pos = context.read<PosService>();
                try {
                  await pos.markTableClean(
                    branchIds: [branchId],
                    tableId: tableId,
                  );
                } catch (e) {
                  if (context.mounted) {
                    showAppErrorDialog(
                      context,
                      Exception(PosService.displayTableActionError(e)),
                    );
                  }
                }
              }
            } else if (isAvailable) {
              if (isQrActive) {
                final proceed = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18)),
                    title: Row(
                      children: [
                        Icon(Icons.qr_code_2_rounded, color: Colors.cyan[700]),
                        const SizedBox(width: 8),
                        const Expanded(child: Text('Active QR Session')),
                      ],
                    ),
                    content: Text(
                      'Table $tableName currently has an active customer QR session.\n\nSeat walk-in guests on this table anyway?',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel'),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.cyan[700],
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Seat Walk-In'),
                      ),
                    ],
                  ),
                );
                if (proceed != true || !context.mounted) return;
              }
              // Pass seats so parent can pre-fill the guest count dialog.
              onSelect(tableId, tableName, seats);
            } else if (isReserved) {
              final reservationService = ReservationService();
              final hold = await reservationService.getCurrentTableHold(
                branchId: branchId,
                tableId: tableId,
              );
              if (!context.mounted) return;
              if (hold == null && !isOccupiedByOrder && tableStatus != 'reserved') {
                onSelect(tableId, tableName, seats);
                return;
              }

              final action = await showReservedTableActionDialog(
                context: context,
                tableName: tableName,
                hold: hold,
              );
              if (action == null || !context.mounted) return;

              if (action == ReservedTableAction.seatReservation) {
                if (hold != null) {
                  onSeatReservation?.call(hold);
                }
              } else if (action == ReservedTableAction.seatWalkInCancelReservation) {
                if (hold != null) {
                  final userScope = context.read<UserScopeService>();
                  try {
                    await effectiveReservationService.cancelReservation(
                      branchId: branchId,
                      reservationId: hold.id,
                      tableId: tableId,
                      handledBy: userScope.userIdentifier.isNotEmpty
                          ? userScope.userIdentifier
                          : 'Staff',
                    );
                  } catch (e) {
                    if (context.mounted) {
                      showAppErrorDialog(
                        context,
                        Exception(
                          ReservationService.displayReservationError(e),
                        ),
                      );
                    }
                    return;
                  }
                }
                if (!context.mounted) return;
                final pos = context.read<PosService>();
                pos.setCustomer('Walk-in Customer', phone: '');
                pos.setSelectedReservationId(null);
                onSelect(tableId, tableName, seats);
              } else if (action == ReservedTableAction.seatWalkInKeepReservation) {
                final pos = context.read<PosService>();
                pos.setCustomer('Walk-in Customer', phone: '');
                pos.setSelectedReservationId(null);
                onSelect(tableId, tableName, seats);
              }
            } else if (isOccupiedByOrder) {
              onOccupiedTap(tableId, tableName);
            } else if (tableStatus == 'occupied' && !isStaleOccupied) {
              // Table is marked occupied but no Firestore order is matched yet
              // (listener race). Treat as occupied — load context, recover
              // guest count from existing order / Branch metadata. Never show
              // the guest count dialog for a table that already has guests.
              onOccupiedTap(tableId, tableName);
            } else if (isStaleOccupied) {
              final proceed = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                  title: Row(
                    children: [
                      Icon(Icons.info_outline, color: Colors.blue[800]),
                      const SizedBox(width: 8),
                      const Text('Release Stuck Table'),
                    ],
                  ),
                  content: Text(
                      'Table $tableName is marked occupied but has no active orders.\n\nRelease this table and make it available?'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel'),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Release Table'),
                    ),
                  ],
                ),
              );
              if (proceed == true && context.mounted) {
                final pos = context.read<PosService>();
                final branchId = pos.activeBranchId;
                if (branchId != null && branchId.isNotEmpty) {
                  try {
                    await pos.freeTable(
                      branchIds: [branchId],
                      tableId: tableId,
                    );
                  } catch (e) {
                    if (context.mounted) {
                      showAppErrorDialog(
                        context,
                        Exception(PosService.displayTableActionError(e)),
                      );
                    }
                  }
                }
              }
            }
          },
          onLongPress: onLongPress != null
              ? () => onLongPress!(tableId, tableName)
              : null,
          borderRadius: BorderRadius.circular(isRound ? 100 : 16),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(isRound ? 100 : 16),
              border: Border.all(color: borderColor, width: 2),
              boxShadow: isAvailable
                  ? [
                      BoxShadow(
                        color: Colors.green.withValues(alpha: 0.15),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      )
                    ]
                  : null,
            ),
            child: Stack(
              children: [
                if (isOccupiedByOrder && !isReserved) ...[
                  // ── Pay Now Button ──
                  Positioned(
                    top: 2,
                    left: 2,
                    child: Material(
                      color: Colors.transparent,
                      child: IconButton(
                        icon: const Icon(Icons.payment, size: 16),
                        color: Colors.green[700],
                        padding: const EdgeInsets.all(4),
                        constraints:
                            const BoxConstraints(minWidth: 24, minHeight: 24),
                        tooltip: 'Pay Now',
                        onPressed: () async {
                          final appFeatureGuard =
                              context.read<AppFeatureService>();
                          final posGuard = context.read<PosService>();
                          final cashRegisterEnabled =
                              FeatureAccessMatrix.isPosSubFeatureAllowed(
                            appFeatureGuard,
                            'cash_register',
                            isDevAdmin: false,
                          );
                          if (cashRegisterEnabled &&
                              (posGuard.registerSessionId == null ||
                                  posGuard.registerSessionId!.trim().isEmpty)) {
                            if (context.mounted) {
                              showAppErrorDialog(
                                context,
                                Exception(
                                  'You must open the register before processing table payments. Please open the register first.',
                                ),
                                title: 'Register Not Open',
                              );
                            }
                            return;
                          }
                          if (_busyQuickActionTableIds.contains(tableId)) return;
                          _busyQuickActionTableIds.add(tableId);
                          double existingTableTotal = 0.0;
                          List<QueryDocumentSnapshot> existingOrders = [];
                          String? fetchError;

                          showDialog(
                            context: context,
                            barrierDismissible: false,
                            builder: (_) => const Center(
                              child: CircularProgressIndicator(
                                  color: Color(0xFF8AB4F8)),
                            ),
                          );

                          try {
                            final pos = context.read<PosService>();
                            final activeBranchId = pos.activeBranchId ?? '';
                            if (activeBranchId.trim().isEmpty) {
                              throw Exception(
                                  'Select a branch before collecting payment.');
                            }
                            final statusChunks = PosOrderQueryService.chunks(
                              PosOrderQueryService.activeOperationalStatuses,
                              10,
                            );
                            final docsById = <String,
                                QueryDocumentSnapshot<Map<String, dynamic>>>{};
                            try {
                              final snapshots = await Future.wait(
                                statusChunks.map(
                                  (chunk) => FirebaseFirestore.instance
                                      .collection(AppConstants.collectionOrders)
                                      .where('branchIds',
                                          arrayContains: activeBranchId)
                                      .where('tableId', isEqualTo: tableId)
                                      .where('status', whereIn: chunk)
                                      .get(),
                                ),
                              );
                              for (final snap in snapshots) {
                                for (final doc in snap.docs) {
                                  docsById[doc.id] = doc;
                                }
                              }
                            } catch (_) {
                              final fallbackSnapshot = await FirebaseFirestore
                                  .instance
                                  .collection(AppConstants.collectionOrders)
                                  .where('branchIds',
                                      arrayContains: activeBranchId)
                                  .where('tableId', isEqualTo: tableId)
                                  .limit(100)
                                  .get();
                              for (final doc in fallbackSnapshot.docs) {
                                docsById[doc.id] = doc;
                              }
                            }

                            existingOrders = docsById.values
                                .where((doc) =>
                                    PosService.isActiveTableOccupyingOrderData(
                                      doc.data(),
                                      tableId: tableId,
                                      tableName: tableName,
                                    ))
                                .toList(growable: false);
                            for (final doc in existingOrders) {
                              final raw = doc.data();
                              final data = raw is Map<String, dynamic>
                                  ? PosService.normalizeOrderDataForPos(
                                      raw,
                                      fallbackOrderId: doc.id,
                                    )
                                  : raw is Map
                                      ? PosService.normalizeOrderDataForPos(
                                          Map<String, dynamic>.from(raw),
                                          fallbackOrderId: doc.id,
                                        )
                                      : PosService.normalizeOrderDataForPos(
                                          <String, dynamic>{},
                                          fallbackOrderId: doc.id,
                                        );
                              existingTableTotal +=
                                  PosService.getOutstandingAmount(data);
                            }
                          } catch (e) {
                            fetchError = PosService.displayError(e);
                            debugPrint(
                                'Error fetching orders for quick pay: $e');
                          } finally {
                            if (context.mounted) {
                              Navigator.pop(context); // Close loading
                            }
                          }

                          if (fetchError != null && context.mounted) {
                            _busyQuickActionTableIds.remove(tableId);
                            showAppErrorDialog(context, Exception(fetchError));
                            return;
                          }
                          if (existingOrders.isEmpty || !context.mounted) {
                            _busyQuickActionTableIds.remove(tableId);
                            return;
                          }
                          if (existingTableTotal <= 0.001) {
                            _busyQuickActionTableIds.remove(tableId);
                            /* snackbar suppressed in POS */
                            return;
                          }

                          // 🛠️ FIX: Capture root navigator context BEFORE popping the Floor Plan dialog
                          final navContext =
                              Navigator.of(context, rootNavigator: true)
                                  .context;
                          final posService = context.read<PosService>();
                          final userScope = context.read<UserScopeService>();
                          final appFeature = context.read<AppFeatureService>();
                          final branchFilter =
                              context.read<BranchFilterService>();
                          final firstRaw = existingOrders.first.data();
                          final firstData = firstRaw is Map<String, dynamic>
                              ? firstRaw
                              : firstRaw is Map
                                  ? Map<String, dynamic>.from(firstRaw)
                                  : <String, dynamic>{};
                          final normalizedFirst =
                              PosService.normalizeOrderDataForPos(
                            firstData,
                            fallbackOrderId: existingOrders.first.id,
                          );
                          final paymentBranchIds =
                              (normalizedFirst['branchIds'] is Iterable)
                                  ? (normalizedFirst['branchIds'] as Iterable)
                                      .map((id) => id.toString().trim())
                                      .where((id) => id.isNotEmpty)
                                      .toList()
                                  : <String>[];
                          if (paymentBranchIds.isEmpty &&
                              (posService.activeBranchId ?? '').isNotEmpty) {
                            paymentBranchIds.add(posService.activeBranchId!);
                          }

                          // Close Floor Plan Dialog before opening Payment Dialog
                          Navigator.pop(context);

                          final drawerClosed = await CashDrawerCloseGuard
                              .ensureClosedBeforePayment(
                            navContext,
                            actionLabel: 'starting the next payment',
                            branchId: paymentBranchIds.isNotEmpty
                                ? paymentBranchIds.first
                                : posService.activeBranchId,
                            registerSessionId: posService.registerSessionId,
                          );
                          if (!drawerClosed || !navContext.mounted) {
                            return;
                          }

                          String? completedOrderId;
                          final criticalLease = navContext
                              .read<CriticalModalService>()
                              .acquire('pos_table_payment_flow');
                          try {
                            await showDialog<PosPayment>(
                              context: navContext,
                              barrierDismissible: false,
                              builder: (ctx) => MultiProvider(
                                providers: [
                                  ChangeNotifierProvider.value(
                                      value: posService),
                                  ChangeNotifierProvider.value(
                                      value: userScope),
                                  ChangeNotifierProvider.value(
                                      value: appFeature),
                                  ChangeNotifierProvider.value(
                                      value: branchFilter),
                                ],
                                child: PosPaymentDialog(
                                  totalAmount: 0.0,
                                  branchIds: paymentBranchIds,
                                  existingTableTotal: existingTableTotal,
                                  existingOrders: existingOrders,
                                  returnPaymentOnly: false,
                                  useExplicitOrdersOnly: true,
                                  onPaymentComplete: (orderId) {
                                    completedOrderId = orderId;
                                  },
                                ),
                              ),
                            );

                            if (completedOrderId != null &&
                                navContext.mounted) {
                              if (PrinterConfigService
                                  .instance.autoPrintReceiptOnPayment) {
                                unawaited(
                                  PrintingService.autoPrintReceiptAfterPayment(
                                    navContext,
                                    orderId: completedOrderId,
                                    showFeedback: false,
                                  ),
                                );
                              } else {
                                await showDialog<void>(
                                context: navContext,
                                barrierDismissible: false,
                                builder: (promptCtx) => AlertDialog(
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  title: Row(
                                    children: [
                                      Icon(Icons.check_circle,
                                          color: Colors.green[600]),
                                      const SizedBox(width: 10),
                                      const Text('Payment Successful'),
                                    ],
                                  ),
                                  content: const Text(
                                      'Do you want to print the receipt?'),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(promptCtx),
                                      child: const Text('No'),
                                    ),
                                    ElevatedButton.icon(
                                      onPressed: () async {
                                        Navigator.pop(promptCtx);
                                        DocumentSnapshot docToPrint =
                                            existingOrders.first;
                                        try {
                                          final freshDoc = await FirebaseFirestore
                                              .instance
                                              .collection(
                                                  AppConstants.collectionOrders)
                                              .doc(completedOrderId)
                                              .get();
                                          if (freshDoc.exists) {
                                            docToPrint = freshDoc;
                                          }
                                        } catch (_) {}
                                        if (navContext.mounted) {
                                          PrintingService.printReceipt(
                                            navContext,
                                            docToPrint,
                                          );
                                        }
                                      },
                                      icon: const Icon(Icons.print, size: 18),
                                      label: const Text('Print Receipt'),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor:
                                            const Color(0xFF8AB4F8),
                                        foregroundColor: Colors.white,
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                              }
                            }
                          } finally {
                            _busyQuickActionTableIds.remove(tableId);
                            criticalLease.release();
                          }
                        },
                      ),
                    ),
                  ),
                  // ── Print Now Button ──
                  Positioned(
                    top: 2,
                    right: 2,
                    child: Material(
                      color: Colors.transparent,
                      child: IconButton(
                        icon: const Icon(Icons.print, size: 16),
                        color: Colors.blue[700],
                        padding: const EdgeInsets.all(4),
                        constraints:
                            const BoxConstraints(minWidth: 24, minHeight: 24),
                        tooltip: 'Print Invoice',
                        onPressed: () async {
                          if (_busyQuickActionTableIds.contains('print_$tableId')) {
                            return;
                          }
                          _busyQuickActionTableIds.add('print_$tableId');
                          try {
                            final pos = context.read<PosService>();
                            final activeBranchId = pos.activeBranchId ?? '';
                            if (activeBranchId.trim().isEmpty) {
                              throw Exception(
                                  'Select a branch before printing table orders.');
                            }
                            final snapshot = await FirebaseFirestore.instance
                                .collection(AppConstants.collectionOrders)
                                .where('branchIds',
                                    arrayContains: activeBranchId)
                                .where('tableId', isEqualTo: tableId)
                                .limit(100)
                                .get();

                            final activeDocs = snapshot.docs
                                .where((doc) =>
                                    PosService.isActiveTableOccupyingOrderData(
                                      doc.data(),
                                      tableId: tableId,
                                      tableName: tableName,
                                    ))
                                .toList(growable: false);

                            if (activeDocs.isNotEmpty && context.mounted) {
                              PrintingService.printReceipt(
                                  context, activeDocs.first);
                            } else if (context.mounted) {
                              /* snackbar suppressed in POS */
                            }
                          } catch (e) {
                            if (context.mounted) {
                              showAppErrorDialog(
                                context,
                                Exception('Error printing: $e'),
                              );
                            }
                          } finally {
                            _busyQuickActionTableIds.remove('print_$tableId');
                          }
                        },
                      ),
                    ),
                  ),
                ],
                Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 4),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          // Table icon
                          Icon(
                            isRound ? Icons.circle_outlined : Icons.table_bar,
                            color: borderColor,
                            size: 30,
                          ),
                          const SizedBox(height: 6),
                          // Table name
                          Text(
                            tableName,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: textColor,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          // Seat count
                          if (seats != null) ...[
                            const SizedBox(height: 2),
                            Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 1,
                              runSpacing: 1,
                              children: [
                                for (int i = 0; i < (seats > 6 ? 6 : seats); i++)
                                  Icon(Icons.chair, size: 12, color: textColor),
                                if (seats > 6)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 2, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: textColor.withValues(alpha: 0.1),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      '+${seats - 6}',
                                      style: TextStyle(
                                          fontSize: 9,
                                          color: textColor,
                                          fontWeight: FontWeight.bold),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 2),
                          // Status label
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: borderColor.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              isAvailable
                                  ? 'Available'
                                  : isReserved
                                      ? 'Reserved'
                                      : 'Occupied',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w600,
                                color: textColor,
                              ),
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
      ),
    );
  }
}
