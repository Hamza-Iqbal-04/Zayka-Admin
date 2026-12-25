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
    final cleanIds = branchIds
        .map((b) => b.trim())
        .where((b) {
          if (b.isEmpty) return false;
          final lower = b.toLowerCase();
          return lower != 'all' &&
              lower != '*' &&
              lower != '__all_branches__';
        })
        .toSet()
        .toList();

    if (cleanIds.isEmpty) {
      return _streamDoc('all_$dateStr', branchId: 'all', dateStr: dateStr)
          .shareReplay(maxSize: 1);
    }

    if (cleanIds.length == 1) {
      final bId = cleanIds.first;
      final docId = 'branch_${bId}_$dateStr';
      return _streamDoc(docId, branchId: bId, dateStr: dateStr)
          .shareReplay(maxSize: 1);
    }

    // Multiple branches: combine streams with per-branch error isolation so
    // one missing/restricted branch doc never blanks out All Branches.
    final streams = cleanIds.map((bId) {
      final docId = 'branch_${bId}_$dateStr';
      return _streamDoc(docId, branchId: bId, dateStr: dateStr)
          .onErrorReturn(DashboardStatsModel.empty(branchId: bId, dateStr: dateStr));
    }).toList();

    return Rx.combineLatest<DashboardStatsModel, DashboardStatsModel>(
      streams,
      (list) => DashboardStatsModel.merge(list),
    ).shareReplay(maxSize: 1);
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
