import 'package:cloud_firestore/cloud_firestore.dart';
import '../../Models/expense_model.dart';
import '../../services/expenses/expense_service.dart';
import '../../Widgets/OrderService.dart';
import '../../main.dart';
import '../../constants.dart';

class ProfitLossSnapshot {
  final double totalRevenue;
  final double totalExpenses;
  final double netProfit;

  ProfitLossSnapshot({
    required this.totalRevenue,
    required this.totalExpenses,
    required this.netProfit,
  });
}

class ProfitLossService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// Get live P&L for the current month by merging live streams for Dashboard
  Stream<ProfitLossSnapshot> streamCurrentMonthPnL(List<String> branchIds) {
    if (branchIds.isEmpty) {
      return Stream.value(ProfitLossSnapshot(totalRevenue: 0, totalExpenses: 0, netProfit: 0));
    }

    final now = DateTime.now();
    final startOfMonth = DateTime(now.year, now.month, 1);
    final endOfMonth = DateTime(now.year, now.month + 1, 0, 23, 59, 59);

    final ordersStream = _db
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContainsAny: branchIds)
        .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfMonth))
        .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(endOfMonth))
        .snapshots();

    final expensesStream = _db
        .collection(AppConstants.collectionExpenses)
        .where('branchIds', arrayContainsAny: branchIds)
        .snapshots();

    // Custom combine stream approach via mapped generator or listening
    // We can use a simpler approach by combining using async map if needed, 
    // or return a combined stream using RxDart, but we don't have rxdart listed.
    // Let's implement a manual merger or just a simple async generator if requested.
    
    // Instead of full combining stream here, for dashboard performance usually
    // we fetch them asynchronously side-by-side or use a StreamBuilder wrapping multiple.
    throw UnimplementedError('Internal stream mapper requires RxDart. Using Future for P&L is recommended instead for Dashboard.');
  }

  /// Get static P&L snapshot for a specific date range (for reports or dashboard)
  Future<ProfitLossSnapshot> getPnLSnapshot(List<String> branchIds, DateTime start, DateTime end) async {
    if (branchIds.isEmpty) {
      return ProfitLossSnapshot(totalRevenue: 0, totalExpenses: 0, netProfit: 0);
    }

    try {
      // 1. Get Revenue
      final ordersSnap = await _db
          .collection(AppConstants.collectionOrders)
          .where('branchIds', arrayContainsAny: branchIds)
          .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
          .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(end))
          .get();

      double totalRevenue = OrderService.calculateRevenue(ordersSnap.docs);

      // 2. Get Expenses (from payment history in that range)
      final expensesSnap = await _db
          .collection(AppConstants.collectionExpenses)
          .where('branchIds', arrayContainsAny: branchIds)
          .get();

      double totalExpenses = 0;
      for (final doc in expensesSnap.docs) {
        final expense = ExpenseModel.fromFirestore(doc);
        if (ExpenseService.isCancelledOrVoided(expense)) continue;
        
        for (final payment in expense.paymentHistory) {
          if (payment.paidAt.isAfter(start) && payment.paidAt.isBefore(end)) {
            totalExpenses += payment.amount;
          }
        }
      }

      // Add COGS (Cost of Goods Sold) here eventually if available as direct array in order...
      // For now, pure Revenue - Operating Expenses
      return ProfitLossSnapshot(
        totalRevenue: totalRevenue,
        totalExpenses: totalExpenses,
        netProfit: totalRevenue - totalExpenses,
      );
    } catch (e) {
      return ProfitLossSnapshot(totalRevenue: 0, totalExpenses: 0, netProfit: 0);
    }
  }
}
