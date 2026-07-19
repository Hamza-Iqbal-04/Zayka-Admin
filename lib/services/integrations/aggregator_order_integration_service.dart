import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../aggregators/aggregator_service.dart';

class AggregatorOrderIntegrationService {
  static final FirebaseFunctions _functions =
      FirebaseFunctions.instanceFor(region: 'us-central1');
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// Call the Cloud Function to validate credentials for a specific aggregator
  Future<Map<String, dynamic>> testConnection(String? aggregatorId, {Map<String, dynamic>? configOverride}) async {
    final callable = _functions.httpsCallable('aggregatorTestConnection');
    final response = await callable.call({
      'aggregatorId': aggregatorId,
      'configOverride': configOverride,
    });
    return _asMap(response.data);
  }

  /// Triggers an immediate poll of orders for the given aggregator
  Future<Map<String, dynamic>> forceSync(String aggregatorId) async {
    final callable = _functions.httpsCallable('aggregatorForceSync');
    final response = await callable.call({
      'aggregatorId': aggregatorId,
    });
    return _asMap(response.data);
  }

  /// Stream of aggregator config changes for real-time status updates
  Stream<AggregatorConfig?> getIntegrationStatusStream(String aggregatorId) {
    return _db
        .collection('aggregators')
        .doc(aggregatorId)
        .snapshots()
        .map((doc) {
      if (!doc.exists) return null;
      return AggregatorConfig.fromFirestore(doc);
    });
  }

  static Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map) return value.cast<String, dynamic>();
    return const {};
  }
}
