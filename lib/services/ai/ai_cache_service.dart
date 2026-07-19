import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class AICacheService {
  static const String _briefingPrefix = 'ai_briefing_';
  static const String _reorderPrefix = 'ai_reorder_v3_';
  static const String _trendingPrefix = 'ai_trending_';
  static const String _anomalyPrefix = 'ai_anomaly_';

  // TTL Constraints setup in the plan
  static const Duration briefingTtl = Duration(hours: 24);
  static const Duration reorderTtl = Duration(hours: 1);
  static const Duration trendingTtl = Duration(days: 7);
  static const Duration anomalyTtl = Duration(hours: 24);
  static const Duration chatTtl = Duration(hours: 24); // New Chat TTL

  Future<void> setCache(String key, dynamic data, Duration ttl) async {
    final prefs = await SharedPreferences.getInstance();
    final cacheEntry = {
      'data': data,
      'expiry': DateTime.now().add(ttl).toIso8601String(),
    };
    await prefs.setString(key, jsonEncode(cacheEntry));
  }

  Future<dynamic> getCache(String key) async {
    final entry = await getCacheWithExpiry(key);
    return entry?['data'];
  }

  Future<Map<String, dynamic>?> getCacheWithExpiry(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonString = prefs.getString(key);
    if (jsonString == null) return null;

    try {
      final cacheEntry = jsonDecode(jsonString);
      final expiry = DateTime.parse(cacheEntry['expiry']);
      if (DateTime.now().isAfter(expiry)) {
        await prefs.remove(key); // Expired
        return null;
      }
      return {
        'data': cacheEntry['data'],
        'expiry': expiry,
      };
    } catch (e) {
      await prefs.remove(key); // Corrupted cache
      return null;
    }
  }

  Future<void> invalidate(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }

  // --- Key Generators ---
  String getBriefingKey(String branchId, String date) => '$_briefingPrefix${branchId}_$date';
  String getReorderKey(String branchId) => '$_reorderPrefix$branchId';
  String getTrendingKey(int branchIdsHash) => '$_trendingPrefix$branchIdsHash';
  String getAnomalyKey(int branchIdsHash) => '$_anomalyPrefix$branchIdsHash';
  
  String getChatKey(String query) {
    // Normalize: lowercase, trim, remove punctuation
    final normalized = query.toLowerCase().trim().replaceAll(RegExp(r'[^\w\s]'), '');
    return 'ai_chat_${normalized.hashCode}';
  }

  // Specific Cache Methods
  Future<void> setBriefing(String branchId, String date, String content) =>
      setCache(getBriefingKey(branchId, date), content, briefingTtl);

  Future<String?> getBriefing(String branchId, String date) async {
    final data = await getCache(getBriefingKey(branchId, date));
    return data is String ? data : null;
  }

  Future<void> setReorder(String branchId, List<dynamic> data) =>
      setCache(getReorderKey(branchId), data, reorderTtl);

  Future<List<dynamic>?> getReorder(String branchId) async {
    final data = await getCache(getReorderKey(branchId));
    return data is List ? data : null;
  }

  Future<void> setTrending(int branchIdsHash, List<dynamic> data) =>
      setCache(getTrendingKey(branchIdsHash), data, trendingTtl);

  Future<List<dynamic>?> getTrending(int branchIdsHash) async {
    final data = await getCache(getTrendingKey(branchIdsHash));
    return data is List ? data : null;
  }

  Future<void> setAnomalies(int branchIdsHash, List<dynamic> data) =>
      setCache(getAnomalyKey(branchIdsHash), data, anomalyTtl);

  Future<List<dynamic>?> getAnomalies(int branchIdsHash) async {
    final data = await getCache(getAnomalyKey(branchIdsHash));
    return data is List ? data : null;
  }
  Future<void> setChatResponse(String query, String response) =>
      setCache(getChatKey(query), response, chatTtl);

  Future<String?> getChatResponse(String query) async {
    final data = await getCache(getChatKey(query));
    return data is String ? data : null;
  }
      
  Future<void> setLastTrendingGenerationTime(String cacheKey) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('${cacheKey}_last_gen', DateTime.now().toIso8601String());
  }

  Future<DateTime?> getLastTrendingGenerationTime(String cacheKey) async {
    final prefs = await SharedPreferences.getInstance();
    final str = prefs.getString('${cacheKey}_last_gen');
    return str != null ? DateTime.tryParse(str) : null;
  }

  Future<void> invalidateReorder(String branchId) => invalidate(getReorderKey(branchId));
  Future<void> clearReorder(String branchId) => invalidate(getReorderKey(branchId));
}
