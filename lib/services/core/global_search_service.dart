import 'package:flutter/material.dart';

class GlobalSearchService extends ChangeNotifier {
  String _query = '';
  String? _manualAssignmentOrderId;

  String get query => _query;
  String? get manualAssignmentOrderId => _manualAssignmentOrderId;

  void updateQuery(String newQuery) {
    _query = newQuery;
    notifyListeners();
  }

  void selectManualAssignmentOrder(String orderId) {
    final clean = orderId.trim();
    if (clean.isEmpty) return;
    _manualAssignmentOrderId = clean;
    notifyListeners();
  }

  void clearManualAssignmentOrder(String orderId) {
    if (_manualAssignmentOrderId != orderId) return;
    _manualAssignmentOrderId = null;
    notifyListeners();
  }

  void clearQuery() {
    _query = '';
    notifyListeners();
  }
}
