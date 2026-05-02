// lib/Screens/pos/itemized_split_bill_dialog.dart
// Itemized Split Bill — Multi-step flow: Add People → Assign Items → Review & Pay.
// Supports per-item assignment, quantity splitting, proportional tax/discount, and
// per-person payment collection with undo.


import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../../main.dart';
import '../../../../constants.dart';
import '../../../../services/pos/pos_models.dart';
import '../../../../services/pos/pos_service.dart';

// ─────────────────────────── Data Models ───────────────────────────

/// Represents a person in the split bill.
class _SplitPerson {
  final String id;
  String name;
  final Color color;

  _SplitPerson({required this.id, required this.name, required this.color});
}

/// Tracks how many units of an order item are assigned to each person.
/// When totalAssigned > totalQty, the item is being *shared* — cost splits
/// proportionally among sharers.
class _ItemAssignment {
  final int itemIndex;
  final Map<String, int> personQuantities; // personId → quantity assigned

  _ItemAssignment({required this.itemIndex, Map<String, int>? personQuantities})
      : personQuantities = personQuantities ?? {};

  int get totalAssigned =>
      personQuantities.values.fold(0, (total, q) => total + q);

  /// True when multiple people share units that exceed the item's quantity.
  bool isShared(int totalQty) => totalAssigned > totalQty;

  /// Number of distinct people assigned to this item.
  int get assigneeCount =>
      personQuantities.values.where((q) => q > 0).length;
}

/// Payment collected for a person.
class _PersonPayment {
  final String personId;
  final PosPayment payment;

  const _PersonPayment({required this.personId, required this.payment});
}

// ─────────────────────────── Color Palette ─────────────────────────
const List<Color> _personColors = [
  Color(0xFF6C63FF), // Purple
  Color(0xFFFF6B6B), // Coral
  Color(0xFF51CF66), // Green
  Color(0xFFFF922B), // Orange
  Color(0xFF22B8CF), // Cyan
  Color(0xFFE64980), // Pink
  Color(0xFF845EF7), // Violet
  Color(0xFF20C997), // Teal
  Color(0xFFFD7E14), // Tangerine
  Color(0xFF339AF0), // Blue
  Color(0xFFBE4BDB), // Magenta
  Color(0xFF94D82D), // Lime
];

// ─────────────────────────── Main Widget ───────────────────────────

class ItemizedSplitBillDialog extends StatefulWidget {
  /// All order items to split (from cart + existing orders).
  final List<Map<String, dynamic>> orderItems;

  /// The total order amount (subtotal after discounts + tax).
  final double totalAmount;

  /// Subtotal before discount/tax.
  final double subtotal;

  /// Discount amount applied.
  final double discountAmount;

  /// Tax amount applied.
  final double taxAmount;

  /// Branch IDs for payment submission.
  final List<String> branchIds;

  /// Existing table orders that should be paid.
  final List<DocumentSnapshot> existingOrders;

  /// Callback when payment completes.
  final void Function(String? orderId) onPaymentComplete;

  /// When true, returns PosPayment via Navigator.pop instead of submitting.
  final bool returnPaymentOnly;

  const ItemizedSplitBillDialog({
    super.key,
    required this.orderItems,
    required this.totalAmount,
    this.subtotal = 0,
    this.discountAmount = 0,
    this.taxAmount = 0,
    required this.branchIds,
    this.existingOrders = const [],
    required this.onPaymentComplete,
    this.returnPaymentOnly = false,
  });

  @override
  State<ItemizedSplitBillDialog> createState() =>
      _ItemizedSplitBillDialogState();
}

class _ItemizedSplitBillDialogState extends State<ItemizedSplitBillDialog>
    with SingleTickerProviderStateMixin {
  // ── Step Management ──
  int _currentStep = 0; // 0: Add People, 1: Assign Items, 2: Review & Pay
  late final TabController _tabController;

  // ── People ──
  final List<_SplitPerson> _people = [];
  final TextEditingController _nameController = TextEditingController();
  int _nextPersonNumber = 1;

  // ── Item Assignments ──
  late List<_ItemAssignment> _assignments;

  // ── Payments ──
  final Map<String, _PersonPayment> _collectedPayments = {};
  bool _isProcessing = false;
  String _paymentMethod = 'cash';
  String _cashInput = '';



  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) {
        setState(() => _currentStep = _tabController.index);
      }
    });
    _assignments = List.generate(
      widget.orderItems.length,
      (i) => _ItemAssignment(itemIndex: i),
    );
  }

  @override
  void dispose() {
    _tabController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  // ─────────────────── Computed Properties ───────────────────

  bool get _canProceedToAssign => _people.length >= 2;

  bool get _allItemsAssigned {
    for (int i = 0; i < widget.orderItems.length; i++) {
      final item = widget.orderItems[i];
      final qty = (item['quantity'] as num?)?.toInt() ?? 1;
      if (_assignments[i].totalAssigned < qty) return false;
    }
    return true;
  }

  int get _unassignedItemCount {
    int count = 0;
    for (int i = 0; i < widget.orderItems.length; i++) {
      final item = widget.orderItems[i];
      final qty = (item['quantity'] as num?)?.toInt() ?? 1;
      if (_assignments[i].totalAssigned < qty) count++;
    }
    return count;
  }

  bool get _allPaymentsCollected =>
      _people.isNotEmpty &&
      _people.every((p) => _collectedPayments.containsKey(p.id));

  double _personTotal(String personId) {
    double itemsTotal = 0;
    for (int i = 0; i < widget.orderItems.length; i++) {
      itemsTotal += _personItemCost(i, personId);
    }

    // Proportional discount & tax
    if (widget.subtotal > 0 && itemsTotal > 0) {
      final proportion = itemsTotal / widget.subtotal;
      final discount = widget.discountAmount * proportion;
      final tax = widget.taxAmount * proportion;
      itemsTotal = itemsTotal - discount + tax;
    }

    return _round(itemsTotal);
  }

  /// Cost for one person's share of one item.
  /// Normal mode (totalAssigned <= totalQty): person pays price × their units.
  /// Shared mode (totalAssigned > totalQty): total item cost splits proportionally.
  double _personItemCost(int itemIndex, String personId) {
    final item = widget.orderItems[itemIndex];
    final price = (item['price'] as num?)?.toDouble() ?? 0;
    final totalQty = (item['quantity'] as num?)?.toInt() ?? 1;
    final assignedQty = _assignments[itemIndex].personQuantities[personId] ?? 0;
    if (assignedQty == 0) return 0;
    final totalAssigned = _assignments[itemIndex].totalAssigned;
    if (totalAssigned <= totalQty) {
      // Direct: each person pays for their units
      return price * assignedQty;
    }
    // Sharing: split total item cost proportionally among sharers
    return (assignedQty / totalAssigned) * (price * totalQty);
  }

  /// ISSUE #2 FIX: Returns totals with penny-rounding correction so the
  /// grand total matches widget.totalAmount exactly. The last person absorbs
  /// any sub-cent drift.
  Map<String, double> _correctedPersonTotals() {
    final totals = <String, double>{};
    for (final p in _people) {
      totals[p.id] = _personTotal(p.id);
    }
    if (_people.length >= 2 && _allItemsAssigned) {
      final sumOthers = _people
          .take(_people.length - 1)
          .fold(0.0, (double s, p) => s + (totals[p.id] ?? 0));
      final corrected = _round(widget.totalAmount - sumOthers);
      // Only correct if drift is tiny (< QAR 0.05)
      if ((corrected - (totals[_people.last.id] ?? 0)).abs() < 0.05) {
        totals[_people.last.id] = corrected;
      }
    }
    return totals;
  }

  double _paidTotal() =>
      _round(_collectedPayments.values.fold(
          0.0, (paid, p) => paid + p.payment.appliedAmount));

  double _remainingTotal() =>
      _round((widget.totalAmount - _paidTotal()).clamp(0, double.infinity));

  static double _round(double v) => double.parse(v.toStringAsFixed(2));

  // ─────────────────── Build ───────────────────

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(16),
      child: Container(
        // ISSUE #3 FIX: responsive width for smaller tablets
        width: MediaQuery.of(context).size.width < 1040
            ? MediaQuery.of(context).size.width - 32
            : 1000,
        height: MediaQuery.of(context).size.height * 0.88,
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF3C4043).withOpacity(0.15)
                : Colors.black.withOpacity(0.06),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.15),
              blurRadius: 40,
              spreadRadius: 5,
            ),
          ],
        ),
        child: Column(
          children: [
            _buildHeader(),
            _buildStepIndicator(),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: _buildCurrentStep(),
              ),
            ),
            _buildFooter(),
          ],
        ),
      ),
    );
  }

  // ─────────────────── Header ───────────────────

  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.fromLTRB(28, 20, 20, 12),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF6C63FF), Color(0xFF845EF7)],
              ),
              borderRadius: BorderRadius.circular(14),
            ),
            child:
                Icon(Icons.call_split, color: Theme.of(context).brightness == Brightness.dark ? Colors.white : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white, size: 24),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Itemized Split Bill',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: Theme.of(context).textTheme.bodyLarge?.color?.withOpacity(0.87),
                  ),
                ),
                Text(
                  'Total: ${AppConstants.currencySymbol}${widget.totalAmount.toStringAsFixed(2)} • ${widget.orderItems.length} items',
                  style: TextStyle(fontSize: 13, color: Colors.grey[600]),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _isProcessing ? null : () => Navigator.pop(context),
            icon: Icon(Icons.close, color: Colors.grey[400]),
          ),
        ],
      ),
    );
  }

  // ─────────────────── Step Indicator ───────────────────

  Widget _buildStepIndicator() {
    final steps = ['Add People', 'Assign Items', 'Review & Pay'];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Row(
        children: List.generate(steps.length, (i) {
          final isActive = i == _currentStep;
          final isCompleted = i < _currentStep;
          return Expanded(
            child: InkWell(
              onTap: _canNavigateToStep(i) ? () => _goToStep(i) : null,
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: isCompleted
                            ? Colors.green
                            : isActive
                                ? const Color(0xFF6C63FF)
                                : Colors.grey[300],
                        shape: BoxShape.circle,
                      ),
                      child: Center(
                        child: isCompleted
                            ? Icon(Icons.check,
                                color: Theme.of(context).brightness == Brightness.dark ? Colors.white : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white, size: 16)
                            : Text(
                                '${i + 1}',
                                style: TextStyle(
                                  color: isActive
                                      ? Colors.white
                                      : Colors.grey[600],
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        steps[i],
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              isActive ? FontWeight.bold : FontWeight.w500,
                          color: isActive
                              ? const Color(0xFF6C63FF)
                              : Colors.grey[600],
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (i < steps.length - 1) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 0,
                        child: Container(
                          height: 2,
                          width: 30,
                          color: isCompleted
                              ? Colors.green
                              : Colors.grey[200],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  bool _canNavigateToStep(int step) {
    if (step == 0) return true;
    if (step == 1) return _canProceedToAssign;
    if (step == 2) return _canProceedToAssign && _allItemsAssigned;
    return false;
  }

  void _goToStep(int step) {
    if (!_canNavigateToStep(step)) return;
    setState(() => _currentStep = step);
  }

  Widget _buildCurrentStep() {
    switch (_currentStep) {
      case 0:
        return _buildAddPeopleStep();
      case 1:
        return _buildAssignItemsStep();
      case 2:
        return _buildReviewPayStep();
      default:
        return const SizedBox.shrink();
    }
  }

  // ═══════════════════════════════════════════════════════════════
  // STEP 1: ADD PEOPLE
  // ═══════════════════════════════════════════════════════════════

  Widget _buildAddPeopleStep() {
    return Padding(
      key: const ValueKey('step_0'),
      padding: const EdgeInsets.all(28),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Left: Add person form
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Who\'s splitting the bill?',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).textTheme.bodyLarge?.color?.withOpacity(0.87),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Add at least 2 people to start splitting. You can name them or use quick-add.',
                  style: TextStyle(
                      fontSize: 14, color: Colors.grey[600], height: 1.4),
                ),
                const SizedBox(height: 24),

                // Name input
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _nameController,
                        decoration: InputDecoration(
                          hintText: 'Enter person name...',
                          prefixIcon: const Icon(Icons.person_add_outlined),
                          filled: true,
                          fillColor: Colors.grey[50],
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(color: Colors.grey[300]!),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(color: Theme.of(context).dividerColor),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: const BorderSide(
                                color: Color(0xFF6C63FF), width: 2),
                          ),
                        ),
                        onSubmitted: (_) => _addPersonFromInput(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton.icon(
                      onPressed: _addPersonFromInput,
                      icon: const Icon(Icons.add, size: 20),
                      label: const Text('Add'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF6C63FF),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 16),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                        elevation: 0,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Quick-add buttons
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (int i = 0; i < 4; i++)
                      _buildQuickAddButton('Person ${_nextPersonNumber + i}'),
                  ],
                ),
                const SizedBox(height: 24),

                // Info card
                if (_people.length < 2)
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: Colors.amber.withValues(alpha: 0.3)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.info_outline,
                            color: Colors.amber[800], size: 20),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Add at least 2 people to enable itemized splitting.',
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.amber[900],
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 28),

          // Right: People list
          Expanded(
            flex: 3,
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Theme.of(context).scaffoldBackgroundColor,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Theme.of(context).dividerColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'People',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: Colors.grey[800],
                        ),
                      ),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color(0xFF6C63FF).withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${_people.length} added',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF6C63FF),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: _people.isEmpty
                        ? Center(
                            child: Text(
                              'No people added yet',
                              style: TextStyle(
                                  color: Colors.grey[400], fontSize: 14),
                            ),
                          )
                        : ListView.separated(
                            itemCount: _people.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, i) =>
                                _buildPersonChip(_people[i]),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickAddButton(String name) {
    return OutlinedButton.icon(
      onPressed: () => _addPerson(name),
      icon: const Icon(Icons.person_add, size: 16),
      label: Text(name),
      style: OutlinedButton.styleFrom(
        foregroundColor: const Color(0xFF6C63FF),
        side: BorderSide(color: const Color(0xFF6C63FF).withValues(alpha: 0.3)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
    );
  }

  Widget _buildPersonChip(_SplitPerson person) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: person.color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: person.color.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 16,
            backgroundColor: person.color,
              child: Text(
                person.name.isNotEmpty ? person.name[0].toUpperCase() : '?',
                style: TextStyle(
                    color: Theme.of(context).brightness == Brightness.dark ? Colors.white : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 14),
              ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              person.name,
              style: const TextStyle(
                  fontWeight: FontWeight.w600, fontSize: 14),
            ),
          ),
          IconButton(
            onPressed: () => _removePerson(person.id),
            icon: Icon(Icons.close, size: 18, color: Colors.grey[400]),
            constraints: const BoxConstraints(),
            padding: EdgeInsets.zero,
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // STEP 2: ASSIGN ITEMS
  // ═══════════════════════════════════════════════════════════════

  Widget _buildAssignItemsStep() {
    return Padding(
      key: const ValueKey('step_1'),
      padding: const EdgeInsets.all(0),
      child: Row(
        children: [
          // Left: Order Items
          Expanded(
            flex: 55,
            child: Container(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header
                  Row(
                    children: [
                      Text(
                        'Order Items',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Theme.of(context).textTheme.bodyLarge?.color?.withOpacity(0.87),
                        ),
                      ),
                      const Spacer(),
                      if (!_allItemsAssigned)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.red.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                                color: Colors.red.withValues(alpha: 0.2)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.warning_amber_rounded,
                                  size: 14, color: Colors.red[700]),
                              const SizedBox(width: 6),
                              Text(
                                '$_unassignedItemCount unassigned',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.red[700],
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.green.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.check_circle,
                                  size: 14, color: Colors.green[700]),
                              const SizedBox(width: 6),
                              Text(
                                'All assigned',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.green[700],
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Instructions
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF6C63FF).withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.touch_app,
                            size: 16,
                            color: const Color(0xFF6C63FF).withValues(alpha: 0.7)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Tap a person chip to assign them to an item. For items with qty > 1, tap multiple times to assign more.',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[600],
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Items list
                  Expanded(
                    child: ListView.separated(
                      itemCount: widget.orderItems.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => _buildAssignableItem(i),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Divider
          Container(width: 1, color: Theme.of(context).dividerColor),

          // Right: People panel
          Expanded(
            flex: 45,
            child: Container(
              color: Theme.of(context).scaffoldBackgroundColor,
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'People',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Running totals update as you assign items',
                    style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: ListView.separated(
                      itemCount: _people.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (_, i) =>
                          _buildPersonAssignmentCard(_people[i]),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAssignableItem(int index) {
    final item = widget.orderItems[index];
    final name = item['name']?.toString() ?? 'Item';
    final price = (item['price'] as num?)?.toDouble() ?? 0;
    final totalQty = (item['quantity'] as num?)?.toInt() ?? 1;
    final assigned = _assignments[index].totalAssigned;
    final remaining = totalQty - assigned;
    final isFullyAssigned = remaining <= 0;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isFullyAssigned
            ? Colors.green.withValues(alpha: 0.04)
            : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isFullyAssigned
              ? Colors.green.withValues(alpha: 0.2)
              : remaining == totalQty
                  ? Colors.red.withValues(alpha: 0.2) // Unassigned
                  : Colors.amber.withValues(alpha: 0.3), // Partially assigned
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Item info row
          Row(
            children: [
              // Quantity badge
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: isFullyAssigned
                      ? Colors.green.withValues(alpha: 0.15)
                      : Colors.grey[100],
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Center(
                  child: Text(
                    '${totalQty}x',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color:
                          isFullyAssigned ? Colors.green[700] : Colors.grey[700],
                    ),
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
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${AppConstants.currencySymbol}${price.toStringAsFixed(2)} each',
                      style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                    ),
                  ],
                ),
              ),
              // Assignment status
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isFullyAssigned
                      ? _assignments[index].isShared(totalQty)
                          ? Colors.blue.withValues(alpha: 0.1)
                          : Colors.green.withValues(alpha: 0.1)
                      : Colors.orange.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _assignments[index].isShared(totalQty)
                      ? 'Shared by ${_assignments[index].assigneeCount}'
                      : '$assigned / $totalQty assigned',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: _assignments[index].isShared(totalQty)
                        ? Colors.blue[700]
                        : isFullyAssigned
                            ? Colors.green[700]
                            : Colors.orange[700],
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 10),

          // Person assignment chips
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              // Existing assignments
              ..._assignments[index].personQuantities.entries
                  .where((e) => e.value > 0)
                  .map((entry) {
                final person =
                    _people.firstWhere((p) => p.id == entry.key,
                        orElse: () => _SplitPerson(
                            id: '', name: '?', color: Colors.grey));
                return _buildAssignedPersonChip(
                    person, entry.value, totalQty, index);
              }),

              // Add person buttons — always visible so new people can
              // share even after all units are assigned (Issue #1).
              ..._people
                  .where((p) {
                    final pQty =
                        _assignments[index].personQuantities[p.id] ?? 0;
                    // Not yet assigned — can join share
                    if (pQty == 0) return true;
                    // Has units but item not fully assigned — can take more
                    if (!isFullyAssigned && pQty < totalQty) return true;
                    return false;
                  })
                  .map((person) => _buildAddPersonToItemChip(person, index)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAssignedPersonChip(
      _SplitPerson person, int qty, int totalQty, int itemIndex) {
    final isSharing = _assignments[itemIndex].isShared(totalQty);
    final shareCost = _round(_personItemCost(itemIndex, person.id));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: person.color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: person.color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 10,
            backgroundColor: person.color,
            child: Text(
              person.name.isNotEmpty ? person.name[0].toUpperCase() : '?',
              style: TextStyle(
                  color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.02) : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 9),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            person.name,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: person.color,
            ),
          ),
          // Show per-person cost when sharing, quantity otherwise
          if (isSharing) ...[
            const SizedBox(width: 4),
            Text(
              '${AppConstants.currencySymbol}${shareCost.toStringAsFixed(2)}',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: person.color.withValues(alpha: 0.7),
              ),
            ),
          ] else if (totalQty > 1) ...[
            const SizedBox(width: 4),
            Text(
              '×$qty',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: person.color,
              ),
            ),
          ],
          const SizedBox(width: 6),
          // Increment — only when there are free physical units
          if (_assignments[itemIndex].totalAssigned < totalQty)
            InkWell(
              onTap: () => _incrementAssignment(itemIndex, person.id),
              child: Icon(Icons.add_circle_outline,
                  size: 16, color: person.color),
            ),
          const SizedBox(width: 4),
          // Remove
          InkWell(
            onTap: () => _decrementAssignment(itemIndex, person.id),
            child: Icon(Icons.remove_circle_outline,
                size: 16, color: Colors.grey[500]),
          ),
        ],
      ),
    );
  }

  Widget _buildAddPersonToItemChip(_SplitPerson person, int itemIndex) {
    return InkWell(
      onTap: () => _incrementAssignment(itemIndex, person.id),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Theme.of(context).dividerColor),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 10,
              backgroundColor: person.color.withValues(alpha: 0.3),
              child: Icon(Icons.add, size: 12, color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white),
            ),
            const SizedBox(width: 6),
            Text(
              person.name,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: Colors.grey[600],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPersonAssignmentCard(_SplitPerson person) {
    final total = _personTotal(person.id);
    final assignedItems = <String>[];
    for (int i = 0; i < widget.orderItems.length; i++) {
      final qty = _assignments[i].personQuantities[person.id] ?? 0;
      if (qty > 0) {
        final itemName = widget.orderItems[i]['name']?.toString() ?? 'Item';
        final totalQty =
            (widget.orderItems[i]['quantity'] as num?)?.toInt() ?? 1;
        if (_assignments[i].isShared(totalQty)) {
          assignedItems.add('$itemName (shared)');
        } else {
          assignedItems.add(qty > 1 ? '$itemName ×$qty' : itemName);
        }
      }
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.02) : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: person.color.withValues(alpha: 0.2)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: person.color,
                child: Text(
                  person.name.isNotEmpty
                      ? person.name[0].toUpperCase()
                      : '?',
                  style: TextStyle(
                      color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.02) : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 14),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  person.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              Text(
                '${AppConstants.currencySymbol}${total.toStringAsFixed(2)}',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: person.color,
                ),
              ),
            ],
          ),
          if (assignedItems.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              assignedItems.join(' • '),
              style: TextStyle(
                fontSize: 11,
                color: Colors.grey[500],
                height: 1.3,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ] else ...[
            const SizedBox(height: 8),
            Text(
              'No items assigned yet',
              style: TextStyle(
                fontSize: 11,
                color: Colors.orange[600],
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // STEP 3: REVIEW & PAY
  // ═══════════════════════════════════════════════════════════════

  Widget _buildReviewPayStep() {
    return Padding(
      key: const ValueKey('step_2'),
      padding: const EdgeInsets.all(0),
      child: Row(
        children: [
          // Left: Person breakdowns
          Expanded(
            flex: 55,
            child: Container(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Individual Breakdowns',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Review each person\'s items and collect payments',
                    style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: ListView.separated(
                      itemCount: _people.length,
                      separatorBuilder: (_, __) =>
                          const SizedBox(height: 12),
                      itemBuilder: (_, i) =>
                          _buildPersonBreakdownCard(_people[i], i),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(width: 1, color: Theme.of(context).dividerColor),
          // Right: Payment collection
          Expanded(
            flex: 45,
            child: Container(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                  // Progress card
                  _buildPaymentProgressCard(),
                  const SizedBox(height: 20),

                  // If all collected show summary
                  if (_allPaymentsCollected)
                    _buildAllCollectedCard()
                  else ...[
                    // Payment method selector
                    const Text(
                      'Payment Method',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        _buildPayMethodBtn('cash', Icons.money, 'Cash'),
                        const SizedBox(width: 10),
                        _buildPayMethodBtn(
                            'card', Icons.credit_card, 'Card'),
                      ],
                    ),
                    const SizedBox(height: 16),
                    // Cash numpad
                    if (_paymentMethod == 'cash')
                      _buildMiniNumpad(),
                  ],
                ],
              ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPaymentProgressCard() {
    final paidCount =
        _people.where((p) => _collectedPayments.containsKey(p.id)).length;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF6C63FF), Color(0xFF845EF7)],
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          _buildProgressMetric(
            'Collected',
            '${AppConstants.currencySymbol}${_paidTotal().toStringAsFixed(2)}',
          ),
          Container(width: 1, height: 36, color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white.withOpacity(0.24)),
          _buildProgressMetric(
            'Remaining',
            '${AppConstants.currencySymbol}${_remainingTotal().toStringAsFixed(2)}',
          ),
          Container(width: 1, height: 36, color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white.withOpacity(0.24)),
          _buildProgressMetric(
            'Paid',
            '$paidCount / ${_people.length}',
          ),
        ],
      ),
    );
  }

  Widget _buildProgressMetric(String label, String value) {
    return Expanded(
      child: Column(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white.withOpacity(0.6),
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAllCollectedCard() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Center(
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: Colors.green.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.green.withValues(alpha: 0.2)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.check_circle,
                    size: 48, color: Colors.green[700]),
              ),
              const SizedBox(height: 16),
              Text(
                'All Payments Collected!',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Colors.green[800],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Click "Complete Split Bill" to finalize.',
                style: TextStyle(
                  fontSize: 14,
                  color: Colors.green[600],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPersonBreakdownCard(_SplitPerson person, int index) {
    // ISSUE #2 FIX: Use corrected totals for display in Review step
    final corrected = _correctedPersonTotals();
    final total = corrected[person.id] ?? _personTotal(person.id);
    final isPaid = _collectedPayments.containsKey(person.id);
    final payment = _collectedPayments[person.id]?.payment;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isPaid
            ? Colors.green.withValues(alpha: 0.04)
            : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isPaid
              ? Colors.green.withValues(alpha: 0.25)
              : person.color.withValues(alpha: 0.2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header row
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: isPaid ? Colors.green : person.color,
                child: isPaid
                    ? Icon(Icons.check, color: Colors.white, size: 16)
                    : Text(
                        '${index + 1}',
                        style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                            fontSize: 12),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      person.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                    if (isPaid)
                      Text(
                        'Paid via ${payment?.method.toUpperCase() ?? ''}',
                        style: TextStyle(
                            fontSize: 11, color: Colors.green[700]),
                      ),
                  ],
                ),
              ),
              Text(
                '${AppConstants.currencySymbol}${total.toStringAsFixed(2)}',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isPaid ? Colors.green[700] : Colors.black87,
                ),
              ),
              if (isPaid) ...[
                const SizedBox(width: 8),
                IconButton(
                  onPressed: () => _undoPayment(person.id),
                  icon: Icon(Icons.undo, size: 18, color: Colors.orange[700]),
                  tooltip: 'Undo payment',
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(4),
                ),
              ] else ...[
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: total > 0
                      ? () => _collectPaymentForPerson(person)
                      : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: person.color,
                    foregroundColor: Colors.white,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    elevation: 0,
                  ),
                  child: const Text(
                    'Collect',
                    style:
                        TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ],
          ),

          // Item breakdown
          const SizedBox(height: 10),
          ...List.generate(widget.orderItems.length, (i) {
            final qty = _assignments[i].personQuantities[person.id] ?? 0;
            if (qty == 0) return const SizedBox.shrink();
            final item = widget.orderItems[i];
            final itemName = item['name']?.toString() ?? 'Item';
            final totalQty = (item['quantity'] as num?)?.toInt() ?? 1;
            final isShared = _assignments[i].isShared(totalQty);
            final personCost = _round(_personItemCost(i, person.id));
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  const SizedBox(width: 42),
                  Expanded(
                    child: Text(
                      isShared
                          ? '$itemName (shared ÷${_assignments[i].assigneeCount})'
                          : '${qty}x  $itemName',
                      style: TextStyle(fontSize: 12, color: Colors.grey[700]),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    '${AppConstants.currencySymbol}${personCost.toStringAsFixed(2)}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.grey[600],
                    ),
                  ),
                ],
              ),
            );
          }),
          // Proportional tax/discount
          if (widget.discountAmount > 0 || widget.taxAmount > 0) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Divider(color: Theme.of(context).dividerColor),
            ),
            if (widget.discountAmount > 0) ...[
              _buildProportionalRow(
                  person.id, 'Discount', widget.discountAmount, isNegative: true),
            ],
            if (widget.taxAmount > 0) ...[
              _buildProportionalRow(person.id, 'Tax', widget.taxAmount),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildProportionalRow(String personId, String label, double totalAmount,
      {bool isNegative = false}) {
    double itemsTotal = 0;
    for (int i = 0; i < widget.orderItems.length; i++) {
      itemsTotal += _personItemCost(i, personId);
    }
    if (widget.subtotal <= 0) return const SizedBox.shrink();
    final proportion = itemsTotal / widget.subtotal;
    final amount = _round(totalAmount * proportion);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        children: [
          const SizedBox(width: 42),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: isNegative ? Colors.red[400] : Colors.grey[500],
              fontStyle: FontStyle.italic,
            ),
          ),
          const Spacer(),
          Text(
            '${isNegative ? "-" : ""}${AppConstants.currencySymbol}${amount.toStringAsFixed(2)}',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: isNegative ? Colors.red[400] : Colors.grey[500],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPayMethodBtn(String method, IconData icon, String label) {
    final isSelected = _paymentMethod == method;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() {
          _paymentMethod = method;
          _cashInput = '';
        }),
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: isSelected
                ? const Color(0xFF6C63FF).withValues(alpha: 0.1)
                : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected
                  ? const Color(0xFF6C63FF)
                  : Colors.grey.withValues(alpha: 0.2),
              width: isSelected ? 2 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 18,
                  color: isSelected
                      ? const Color(0xFF6C63FF)
                      : Colors.grey[600]),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight:
                      isSelected ? FontWeight.bold : FontWeight.w500,
                  color: isSelected
                      ? const Color(0xFF6C63FF)
                      : Colors.grey[700],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMiniNumpad() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Cash Tendered',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Colors.grey[700],
          ),
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          decoration: BoxDecoration(
            color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.02) : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Theme.of(context).dividerColor),
          ),
          child: Text(
            _cashInput.isEmpty ? '0.00' : _cashInput,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              fontFamily: 'monospace',
            ),
          ),
        ),
        const SizedBox(height: 12),
        GridView.count(
          shrinkWrap: true,
          crossAxisCount: 3,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
          childAspectRatio: 2.0,
          physics: const NeverScrollableScrollPhysics(),
          children:
              ['1', '2', '3', '4', '5', '6', '7', '8', '9', '.', '0', '⌫']
                  .map((k) => _buildNumKey(k))
                  .toList(),
        ),
      ],
    );
  }

  Widget _buildNumKey(String key) {
    return InkWell(
      onTap: () => _onNumTap(key),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        decoration: BoxDecoration(
          color:
              key == '⌫' ? Colors.red.withValues(alpha: 0.06) : Colors.grey[100],
          borderRadius: BorderRadius.circular(10),
        ),
        child: Center(
          child: key == '⌫'
              ? Icon(Icons.backspace_outlined,
                  size: 18, color: Colors.red[400])
              : Text(
                  key,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
        ),
      ),
    );
  }

  // ─────────────────── Footer ───────────────────

  Widget _buildFooter() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.02) : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
        borderRadius:
            const BorderRadius.vertical(bottom: Radius.circular(24)),
      ),
      child: Row(
        children: [
          // Back button
          if (_currentStep > 0)
            OutlinedButton.icon(
              onPressed: _isProcessing ? null : () => _goToStep(_currentStep - 1),
              icon: const Icon(Icons.arrow_back, size: 18),
              label: const Text('Back'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.grey[700],
                side: BorderSide(color: Colors.grey[300]!),
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          const Spacer(),

          // Next / Complete button
          SizedBox(
            height: 48,
            child: ElevatedButton.icon(
              onPressed: _isProcessing ? null : _onPrimaryAction,
              icon: _isProcessing
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white),
                    )
                  : Icon(
                      _currentStep == 2
                          ? Icons.check_circle
                          : Icons.arrow_forward,
                      size: 20,
                    ),
              label: Text(
                _isProcessing
                    ? 'Processing...'
                    : _currentStep == 0
                        ? 'Assign Items →'
                        : _currentStep == 1
                            ? 'Review & Pay →'
                            : 'Complete Split Bill',
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.bold),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: _currentStep == 2
                    ? Colors.green[600]
                    : const Color(0xFF6C63FF),
                foregroundColor: Colors.white,
                disabledBackgroundColor: Colors.grey[300],
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                elevation: 0,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────── Actions ───────────────────

  void _addPersonFromInput() {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      _addPerson('Person $_nextPersonNumber');
    } else {
      _addPerson(name);
    }
    _nameController.clear();
  }

  void _addPerson(String name) {
    if (_people.length >= 12) {
      _showSnack('Maximum 12 people allowed');
      return;
    }
    final id = 'person_${DateTime.now().millisecondsSinceEpoch}_${_people.length}';
    final color = _personColors[_people.length % _personColors.length];
    setState(() {
      _people.add(_SplitPerson(id: id, name: name, color: color));
      _nextPersonNumber = _people.length + 1;
    });
  }

  void _removePerson(String personId) {
    // Remove assignments
    for (final assignment in _assignments) {
      assignment.personQuantities.remove(personId);
    }
    // ISSUE #4 FIX: Clear ALL payments — removing a person changes proportions
    _collectedPayments.clear();
    setState(() {
      _people.removeWhere((p) => p.id == personId);
      _nextPersonNumber = _people.length + 1;
    });
  }

  void _incrementAssignment(int itemIndex, String personId) {
    final item = widget.orderItems[itemIndex];
    final totalQty = (item['quantity'] as num?)?.toInt() ?? 1;
    final assignment = _assignments[itemIndex];
    final currentPersonQty = assignment.personQuantities[personId] ?? 0;

    // ISSUE #1 FIX: Allow sharing. Only cap per-person (can't claim more
    // than the physical quantity). The old global cap is removed.
    if (currentPersonQty >= totalQty) return;

    setState(() {
      assignment.personQuantities[personId] = currentPersonQty + 1;
      // ISSUE #4 FIX: Invalidate collected payments since totals changed
      _collectedPayments.clear();
    });
  }

  void _decrementAssignment(int itemIndex, String personId) {
    final assignment = _assignments[itemIndex];
    final current = assignment.personQuantities[personId] ?? 0;
    if (current <= 0) return;

    setState(() {
      if (current == 1) {
        assignment.personQuantities.remove(personId);
      } else {
        assignment.personQuantities[personId] = current - 1;
      }
      // ISSUE #4 FIX: Invalidate collected payments since totals changed
      _collectedPayments.clear();
    });
  }

  void _collectPaymentForPerson(_SplitPerson person) {
    // ISSUE #2 FIX: Use corrected totals to avoid penny rounding drift
    final corrected = _correctedPersonTotals();
    final amount = corrected[person.id] ?? _personTotal(person.id);
    if (amount <= 0) return;

    double tendered;
    double change;

    if (_paymentMethod == 'cash') {
      tendered = double.tryParse(_cashInput) ?? 0;
      if (tendered < amount - 0.01) {
        _showSnack(
            'Insufficient cash. Need ${AppConstants.currencySymbol}${amount.toStringAsFixed(2)}');
        return;
      }
      change = _round((tendered - amount).clamp(0, double.infinity));
    } else {
      tendered = amount;
      change = 0;
    }

    final payment = PosPayment(
      method: _paymentMethod,
      label: person.name,
      amount: _round(tendered),
      change: change,
      appliedAmount: amount,
    );

    setState(() {
      _collectedPayments[person.id] =
          _PersonPayment(personId: person.id, payment: payment);
      _cashInput = '';
    });

    // Show change feedback for cash
    if (change > 0) {
      _showSnack(
          'Change for ${person.name}: ${AppConstants.currencySymbol}${change.toStringAsFixed(2)}');
    }
  }

  void _undoPayment(String personId) {
    setState(() {
      _collectedPayments.remove(personId);
    });
  }

  void _onNumTap(String key) {
    setState(() {
      if (key == '⌫') {
        if (_cashInput.isNotEmpty) {
          _cashInput = _cashInput.substring(0, _cashInput.length - 1);
        }
        return;
      }
      if (key == '.') {
        if (!_cashInput.contains('.')) {
          _cashInput += _cashInput.isEmpty ? '0.' : '.';
        }
        return;
      }
      if (_cashInput.contains('.')) {
        final parts = _cashInput.split('.');
        if (parts.length > 1 && parts[1].length >= 2) return;
      }
      if (_cashInput == '0' && key != '.') {
        _cashInput = key;
      } else {
        if (_cashInput.length > 10) return;
        _cashInput += key;
      }
    });
  }

  void _onPrimaryAction() {
    switch (_currentStep) {
      case 0:
        if (!_canProceedToAssign) {
          _showSnack('Add at least 2 people');
          return;
        }
        _goToStep(1);
        break;
      case 1:
        if (!_allItemsAssigned) {
          _showSnack('Please assign all items before proceeding');
          return;
        }
        _goToStep(2);
        break;
      case 2:
        if (!_allPaymentsCollected) {
          _showSnack('Collect payment from all people first');
          return;
        }
        _submitSplitPayment();
        break;
    }
  }

  Future<String?> _submitPayment(PosPayment payment) async {
    if (widget.returnPaymentOnly) {
      return null;
    }

    final pos = context.read<PosService>();
    final userScope = context.read<UserScopeService>();

    return await pos.submitOrderWithPayment(
      userScope: userScope,
      branchIds: widget.branchIds,
      payment: payment,
      existingOrders: widget.existingOrders,
    );
  }

  Future<void> _submitSplitPayment() async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);

    try {
      // Build a combined split payment from all collected payments
      final payments = _collectedPayments.values
          .map((pp) => pp.payment)
          .toList(growable: false);

      final totalTendered = _round(
        payments.fold(0.0, (paid, p) => paid + p.amount),
      );
      final totalChange = _round(
        payments.fold(0.0, (chg, p) => chg + p.change),
      );

      // ISSUE #5 FIX: Build per-person item breakdown for database.
      // Structure: { "Person Name": [ {name, qty, amount}, ... ] }
      final itemAssignments = <String, List<Map<String, dynamic>>>{};
      for (final person in _people) {
        final items = <Map<String, dynamic>>[];
        for (int i = 0; i < widget.orderItems.length; i++) {
          final qty = _assignments[i].personQuantities[person.id] ?? 0;
          if (qty == 0) continue;
          final itemName =
              widget.orderItems[i]['name']?.toString() ?? 'Item';
          final cost = _round(_personItemCost(i, person.id));
          final totalQty =
              (widget.orderItems[i]['quantity'] as num?)?.toInt() ?? 1;
          items.add({
            'name': itemName,
            'qty': qty,
            'amount': cost,
            if (_assignments[i].isShared(totalQty)) 'shared': true,
            if (_assignments[i].isShared(totalQty))
              'sharedBy': _assignments[i].assigneeCount,
          });
        }
        if (items.isNotEmpty) {
          itemAssignments[person.name] = items;
        }
      }

      final splitPayment = PosPayment(
        method: 'split',
        label: 'Itemized Split Bill',
        amount: totalTendered,
        change: totalChange,
        appliedAmount: widget.totalAmount,
        splits: payments,
        itemAssignments: itemAssignments,
      );

      if (widget.returnPaymentOnly) {
        if (mounted) Navigator.pop(context, splitPayment);
        return;
      }

      final orderId = await _submitPayment(splitPayment);

      if (!mounted) return;

      // Capture messenger before popping dialog
      final messenger = ScaffoldMessenger.of(context);

      Navigator.pop(context);
      
      messenger.showSnackBar(
        SnackBar(
          content: Row(
            children: [
              Icon(Icons.check_circle, color: Colors.white, size: 20),
              const SizedBox(width: 8),
              Text(
                'Split bill of ${AppConstants.currencySymbol}${widget.totalAmount.toStringAsFixed(2)} completed (${_people.length} people)',
              ),
            ],
          ),
          backgroundColor: Colors.green[600],
          duration: const Duration(seconds: 3),
        ),
      );

      // Trigger callback outside the main catch block to avoid
      // false failure reports if the callback throws (e.g. BuildContext issues).
      try {
        widget.onPaymentComplete(orderId);
      } catch (e) {
        debugPrint('⚠️ SplitBill: onPaymentComplete callback failed: $e');
      }
    } catch (e) {
      final errorMessage = PosService.displayError(e);
      if (mounted) {
        // Since we didn't pop if it threw BEFORE navContext capture, we use the original context
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Split bill failed: $errorMessage'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
