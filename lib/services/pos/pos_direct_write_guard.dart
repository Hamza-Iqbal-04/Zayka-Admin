import '../../constants.dart';
import 'pos_models.dart';

/// Client-side safety checks for the intentionally direct Firestore POS flow.
///
/// This guard does not provide a security boundary. It prevents bad local
/// mutations, duplicate-tap fallout, and malformed offline ledger entries before
/// the restored POS direct-write path touches Firestore.
class PosDirectWriteGuard {
  const PosDirectWriteGuard._();

  static void requireSubmit({
    required String branchId,
    required String operationId,
    required dynamic actor,
    required Map<String, dynamic> orderData,
  }) {
    requireBranch(branchId: branchId, action: 'submit this order');
    requireOperationId(operationId: operationId, action: 'submit this order');
    requireActor(actor: actor, action: 'submit this order');
    requireOrderItems(orderData['items'], action: 'submit this order');

    final orderType = AppConstants.normalizeOrderType(
      orderData['Order_type']?.toString() ??
          orderData['orderType']?.toString() ??
          orderData['type']?.toString(),
    );
    if (AppConstants.isDineInOrder(orderType)) {
      final serviceMode = _clean(orderData['dineInServiceMode']).toLowerCase();
      final isCounterDineIn =
          serviceMode == 'counter' || serviceMode == 'counter_service';
      if (!isCounterDineIn) {
        final tableId = _clean(orderData['tableId']);
        final tableName = _clean(
          orderData['tableName'] ?? orderData['tableNumber'],
        );
        if (tableId.isEmpty && tableName.isEmpty) {
          throw StateError('Select a table before submitting a dine-in order.');
        }
      }
    }
  }

  static void requirePayment({
    required Iterable<String> orderIds,
    required PosPayment payment,
    required String operationId,
    required dynamic actor,
  }) {
    final ids = orderIds
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet();
    if (ids.isEmpty || ids.length > 20) {
      throw StateError('Select one to twenty payable orders first.');
    }
    requireOperationId(operationId: operationId, action: 'collect payment');
    requireActor(actor: actor, action: 'collect payment');
    final parts = payment.splits.isNotEmpty ? payment.splits : [payment];
    var totalApplied = 0.0;
    for (final part in parts) {
      final method = part.method.trim().toLowerCase();
      if (method.isEmpty) {
        throw StateError('Choose a payment method before collecting payment.');
      }
      if (method == 'wallet_points' && part.change > 0) {
        throw StateError('Wallet payments cannot include cash change.');
      }
      if (payment.isAggregator) {
        final aggKey =
            payment.aggregatorDetails!.sourceKey.trim().toLowerCase();
        if (aggKey.isEmpty || payment.splits.isNotEmpty || method != aggKey) {
          throw StateError('Invalid aggregator payment payload: ${part.method}');
        }
      }
      _requireFiniteMoney(part.amount, 'Payment amount');
      _requireFiniteMoney(part.change, 'Payment change');
      _requireFiniteMoney(part.appliedAmount, 'Payment applied amount');
      if (part.amount < 0 || part.change < 0 || part.appliedAmount < 0) {
        throw StateError('Payment amounts cannot be negative.');
      }
      if (part.change - part.amount > 0.01) {
        throw StateError('Payment change cannot exceed tendered amount.');
      }
      totalApplied += part.appliedAmount;
    }
    if (!_isFinite(totalApplied) || totalApplied <= 0) {
      throw StateError('Collected payment must be greater than zero.');
    }
  }

  static void requireOrderAction({
    required String orderId,
    required String operationId,
    required dynamic actor,
    required String action,
  }) {
    if (_clean(orderId).isEmpty) {
      throw StateError('Order id is required to $action.');
    }
    requireOperationId(operationId: operationId, action: action);
    requireActor(actor: actor, action: action);
  }

  static void requireKdsItem({
    required String orderId,
    required int itemIndex,
    required String operationId,
    required dynamic actor,
  }) {
    requireOrderAction(
      orderId: orderId,
      operationId: operationId,
      actor: actor,
      action: 'update the kitchen item',
    );
    if (itemIndex < 0 || itemIndex > 999) {
      throw StateError('Refresh KDS and choose a valid item.');
    }
  }

  static void requireTableAction({
    required String branchId,
    required String tableId,
    required String operationId,
    required dynamic actor,
    required String action,
  }) {
    requireBranch(branchId: branchId, action: action);
    if (_clean(tableId).isEmpty) {
      throw StateError('Select a table before you $action.');
    }
    requireOperationId(operationId: operationId, action: action);
    requireActor(actor: actor, action: action);
  }

  static void requireTableTransfer({
    required String branchId,
    required String sourceTableId,
    required String targetTableId,
    required String operationId,
    required dynamic actor,
  }) {
    requireTableAction(
      branchId: branchId,
      tableId: sourceTableId,
      operationId: operationId,
      actor: actor,
      action: 'transfer this table',
    );
    if (_clean(targetTableId).isEmpty) {
      throw StateError('Choose the target table before transferring.');
    }
    if (_clean(sourceTableId) == _clean(targetTableId)) {
      throw StateError('Choose a different target table.');
    }
  }

  static void requireRegisterAction({
    required String branchId,
    required String operationId,
    required dynamic actor,
    required String action,
  }) {
    requireBranch(branchId: branchId, action: action);
    requireOperationId(operationId: operationId, action: action);
    requireActor(actor: actor, action: action);
  }

  static void requireBranch({
    required String branchId,
    required String action,
  }) {
    if (_clean(branchId).isEmpty) {
      throw StateError('Select one branch before you $action.');
    }
    if (_clean(branchId).toLowerCase() == 'all') {
      throw StateError('Select a specific branch before you $action.');
    }
  }

  static void requireOperationId({
    required String operationId,
    required String action,
  }) {
    final clean = _clean(operationId);
    if (clean.isEmpty) {
      throw StateError('Operation id is required to $action.');
    }
    if (clean.contains('/')) {
      throw StateError('Operation id is invalid. Refresh POS and try again.');
    }
  }

  static void requireActor({
    required dynamic actor,
    required String action,
  }) {
    if (_cleanActorField(actor, 'id').isEmpty &&
        _cleanActorField(actor, 'uid').isEmpty) {
      throw StateError('Staff identity is required to $action.');
    }
  }

  static void requireOrderItems(dynamic value, {required String action}) {
    if (value is! Iterable) {
      throw StateError('Add at least one item before you $action.');
    }
    final items = value.whereType<Map>().toList(growable: false);
    if (items.isEmpty) {
      throw StateError('Add at least one item before you $action.');
    }
    for (final item in items) {
      final id = _clean(
        item['productId'] ?? item['menuItemId'] ?? item['itemId'],
      );
      final name = _clean(item['name'] ?? item['itemName']);
      if (id.isEmpty && name.isEmpty) {
        throw StateError('One cart item is missing its menu item details.');
      }
      final quantity = _intValue(item['quantity'], fallback: 0);
      if (quantity <= 0 || quantity > 999) {
        throw StateError('Item quantity must be between 1 and 999.');
      }
      final price = _money(item['price']);
      final total = _money(item['total']);
      if (price < 0 || total < 0) {
        throw StateError('Item prices cannot be negative.');
      }
    }
  }

  static String _clean(dynamic value) => value?.toString().trim() ?? '';

  static String _cleanActorField(dynamic actor, String field) {
    if (actor == null) return '';
    try {
      if (field == 'id') return _clean(actor.id);
      if (field == 'uid') return _clean(actor.uid);
    } catch (_) {
      if (actor is Map) return _clean(actor[field]);
    }
    return '';
  }

  static int _intValue(dynamic value, {required int fallback}) {
    if (value is num && value.isFinite) return value.round();
    return int.tryParse(value?.toString() ?? '') ?? fallback;
  }

  static double _money(dynamic value) {
    if (value is num && value.isFinite) return value.toDouble();
    final parsed =
        double.tryParse(value?.toString().replaceAll(',', '').trim() ?? '');
    return parsed != null && parsed.isFinite ? parsed : 0;
  }

  static void _requireFiniteMoney(double value, String label) {
    if (!_isFinite(value)) {
      throw StateError('$label is invalid. Refresh POS and try again.');
    }
  }

  static bool _isFinite(double value) => !value.isNaN && value.isFinite;
}
