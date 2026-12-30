import 'package:flutter/material.dart';

enum ScreenAction {
  addStaff,
  addRider,
  newPurchaseOrder,
  importSuppliers,
  addSupplier,
  quickStockIn,
  newExpense,
  setBudgets,
  newTransfer,
  runPayroll,
  savePayroll,
  exportPayroll,
}

class ScreenChromeTab {
  final String key;
  final String label;
  final IconData icon;

  const ScreenChromeTab({
    required this.key,
    required this.label,
    required this.icon,
  });
}

class ScreenActionService extends ChangeNotifier {
  ScreenAction? _pendingAction;
  String? _pendingSupplierSearchQuery;
  String? _pendingSupplierExpandedId;
  String? _chromeOwner;
  List<ScreenChromeTab> _inventoryTabs = const [];
  String? _selectedInventoryTabKey;
  ValueChanged<String>? _onInventoryTabSelected;

  ScreenAction? get pendingAction => _pendingAction;
  List<ScreenChromeTab> get inventoryTabs => _inventoryTabs;
  String? get selectedInventoryTabKey => _selectedInventoryTabKey;
  bool get shouldShowInventoryAppBarTabs =>
      _inventoryTabs.length >= 2 && _inventoryTabs.length <= 3;

  void triggerAction(ScreenAction action) {
    _pendingAction = action;
    notifyListeners();
  }

  void clearAction() {
    _pendingAction = null;
    notifyListeners();
  }

  void setPendingSupplierFocus({
    String searchQuery = '',
    String? expandedSupplierId,
  }) {
    _pendingSupplierSearchQuery = searchQuery.trim();
    _pendingSupplierExpandedId = expandedSupplierId;
    notifyListeners();
  }

  ({String searchQuery, String? expandedSupplierId})?
      consumePendingSupplierFocus() {
    final hasQuery = (_pendingSupplierSearchQuery ?? '').isNotEmpty;
    final hasExpanded = (_pendingSupplierExpandedId ?? '').isNotEmpty;
    if (!hasQuery && !hasExpanded) return null;
    final result = (
      searchQuery: _pendingSupplierSearchQuery ?? '',
      expandedSupplierId: _pendingSupplierExpandedId,
    );
    _pendingSupplierSearchQuery = null;
    _pendingSupplierExpandedId = null;
    return result;
  }

  void setInventoryTabs({
    required String owner,
    required List<ScreenChromeTab> tabs,
    required String? selectedKey,
    required ValueChanged<String> onSelected,
  }) {
    final normalizedTabs = List<ScreenChromeTab>.unmodifiable(tabs);
    final tabsChanged = _inventoryTabs.length != normalizedTabs.length ||
        !_sameTabs(_inventoryTabs, normalizedTabs);
    final selectionChanged = _selectedInventoryTabKey != selectedKey;
    final ownerChanged = _chromeOwner != owner;

    _chromeOwner = owner;
    _inventoryTabs = normalizedTabs;
    _selectedInventoryTabKey = selectedKey;
    _onInventoryTabSelected = onSelected;

    if (tabsChanged || selectionChanged || ownerChanged) {
      notifyListeners();
    }
  }

  void clearInventoryTabs(String owner) {
    if (_chromeOwner != owner) return;
    _chromeOwner = null;
    _inventoryTabs = const [];
    _selectedInventoryTabKey = null;
    _onInventoryTabSelected = null;
    notifyListeners();
  }

  void selectInventoryTab(String key) {
    if (_selectedInventoryTabKey == key) return;
    _onInventoryTabSelected?.call(key);
  }

  bool _sameTabs(List<ScreenChromeTab> a, List<ScreenChromeTab> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].key != b[i].key ||
          a[i].label != b[i].label ||
          a[i].icon != b[i].icon) {
        return false;
      }
    }
    return true;
  }
}
