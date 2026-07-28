import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:rxdart/rxdart.dart';
import '../models/dashboard_stats_model.dart';

class DashboardStatsService {
  static final DashboardStatsService _instance = DashboardStatsService._internal();
  factory DashboardStatsService() => _instance;
  DashboardStatsService._internal();

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// Streams pre-aggregated DashboardStats for specified [branchIds] and [dateStr] (YYYY-MM-DD).
  Stream<DashboardStatsModel> streamDashboardStats({
    required List<String> branchIds,
    required String dateStr,
  }) {
    if (branchIds.isEmpty) {
      return _streamDoc('all_$dateStr', branchId: 'all', dateStr: dateStr);
    }

    if (branchIds.length == 1) {
      final bId = branchIds.first;
      final docId = 'branch_${bId}_$dateStr';
      return _streamDoc(docId, branchId: bId, dateStr: dateStr);
    }

    // Multiple branches: combine streams for each branch
    final streams = branchIds.map((bId) {
      final docId = 'branch_${bId}_$dateStr';
      return _streamDoc(docId, branchId: bId, dateStr: dateStr);
    }).toList();

    return Rx.combineLatest<DashboardStatsModel, DashboardStatsModel>(
      streams,
      (list) => DashboardStatsModel.merge(list),
    );
  }

  Stream<DashboardStatsModel> _streamDoc(String docId, {required String branchId, required String dateStr}) {
    return _db.collection('DashboardStats').doc(docId).snapshots().map((doc) {
      if (!doc.exists || doc.data() == null) {
        return DashboardStatsModel.empty(branchId: branchId, dateStr: dateStr);
      }
      return DashboardStatsModel.fromMap(doc.data()!, docId: doc.id);
    });
  }
}
