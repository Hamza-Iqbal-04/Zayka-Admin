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

class ScreenActionService extends ChangeNotifier {
  ScreenAction? _pendingAction;
  ScreenAction? get pendingAction => _pendingAction;

  void triggerAction(ScreenAction action) {
    _pendingAction = action;
    notifyListeners();
  }

  void clearAction() {
    _pendingAction = null;
    notifyListeners();
  }
}
