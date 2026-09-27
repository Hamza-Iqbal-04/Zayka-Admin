import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'gemini_service.dart';
import 'ai_cache_service.dart';
import 'ai_data_fetcher.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../Models/ai_models.dart';
import '../../constants.dart';
import '../analytics/financial_statement_service.dart';
import 'qore_executive_fetcher.dart';

// ---------------------------------------------------------------------------
// Private normalized ingredient — used only inside the trending tools layer.
// ---------------------------------------------------------------------------
class _NormalizedIngredient {
  final String id;
  final String name;
  final String normalizedName;
  final String category;
  final String unit;
  final double costPerUnit;
  final bool isActive;
  final List<String> branchIds;
  final Map<String, double> branchStocks;
  final Map<String, double> branchMinThresholds;
  final double? fallbackCurrentStock;
  final double? fallbackLowStockThreshold;

  const _NormalizedIngredient({
    required this.id,
    required this.name,
    required this.normalizedName,
    required this.category,
    required this.unit,
    required this.costPerUnit,
    required this.isActive,
    required this.branchIds,
    required this.branchStocks,
    required this.branchMinThresholds,
    this.fallbackCurrentStock,
    this.fallbackLowStockThreshold,
  });
}

class AIInsightsService extends ChangeNotifier {
  final GeminiService geminiService;
  final AICacheService cacheService;
  final AIDataFetcher dataFetcher;
  final QoreExecutiveFetcher _executiveFetcher = QoreExecutiveFetcher();

  AIInsightsService({
    required this.geminiService,
    required this.cacheService,
    required this.dataFetcher,
  });

  // State
  bool isBriefingLoading = false;
  bool isReorderLoading = false;
  bool isTrendingLoading = false;
  bool isAnomalyLoading = false;

  String? briefingText;
  String? briefingError;
  String? trendingError;

  List<ReorderPrediction> reorderPredictions = [];
  String? reorderError;
  List<AnomalyAlert> anomalyAlerts = [];
  List<TrendingSuggestion> trendingSuggestions = [];
  DateTime? trendingCacheExpiry;
  // In-memory guard: remembers which branch key is already loaded
  String? _trendingLoadedForBranchKey;
  String? _briefingLoadedForBranchKey;

  // Budget/Cache indicators
  bool isFromCache = false;
  bool isThrottled = false;

  // Last-updated timestamps for daily caching UI
  DateTime? briefingLastUpdated;
  DateTime? reorderLastUpdated;

  // Internal flags to track if a force refresh was requested
  bool _forceRefreshBriefing = false;
  bool _forceRefreshReorder = false;

  /// Force a fresh briefing fetch, bypassing the daily cache guard.
  void forceRefreshBriefing(List<String> branchIds) {
    _forceRefreshBriefing = true;
    fetchUnifiedDailyInsights(branchIds);
  }

  /// Force a fresh reorder fetch, bypassing the daily cache guard.
  void forceRefreshReorder(List<String> branchIds) {
    _forceRefreshReorder = true;
    getReorderPredictions(branchIds);
  }

  /// Helper to check if a DateTime is from the same calendar day as now.
  bool _isSameDay(DateTime? dt) {
    if (dt == null) return false;
    final now = DateTime.now();
    return dt.year == now.year && dt.month == now.month && dt.day == now.day;
  }

  /// Unified call to get both Briefing and Anomalies in one API hit.
  Future<void> fetchUnifiedDailyInsights(List<String> branchIds) async {
    if (branchIds.isEmpty) return;
    if (isBriefingLoading || isAnomalyLoading) {
      return; // Prevent concurrent calls
    }

    final normalizedBranchIds = branchIds.toSet().toList()..sort();
    final cacheKeyBase = normalizedBranchIds.join(',');

    // Daily cache guard: skip if already fetched today for THIS branch selection (unless force-refreshing)
    if (_briefingLoadedForBranchKey == cacheKeyBase &&
        _isSameDay(briefingLastUpdated) &&
        !_forceRefreshBriefing) {
      return;
    }

    isBriefingLoading = true;
    isAnomalyLoading = true;
    isFromCache = false;
    isThrottled = false;
    Future.microtask(() => notifyListeners());

    final today = DateTime.now().toIso8601String().split('T')[0];

    // 1. Check Cache (skip if force-refreshing)
    if (!_forceRefreshBriefing) {
      final cached =
          await cacheService.getBriefing(cacheKeyBase, "unified_$today");
      if (cached != null) {
        _parseAndApplyUnifiedResponse(cached);
        isFromCache = true;
        briefingLastUpdated ??= DateTime.now();
        _briefingLoadedForBranchKey = cacheKeyBase;
        isBriefingLoading = false;
        isAnomalyLoading = false;
        Future.microtask(() => notifyListeners());
        return;
      }
    }
    _forceRefreshBriefing = false; // Reset flag after use

    try {
      // 2. Fetch & Summarize Data locally (MATH MIGRATION)
      final yesterday =
          await dataFetcher.fetchOrderSummary(normalizedBranchIds);
      final history =
          await dataFetcher.fetchRevenueHistory(normalizedBranchIds, days: 7);
      final health =
          dataFetcher.calculateBusinessHealthMetrics(yesterday, history);

      if (yesterday['orders'] == 0) {
        briefingText = normalizedBranchIds.length > 1
            ? "No orders recorded across branches yesterday."
            : "No orders recorded yesterday. A quiet day!";
        anomalyAlerts = [];
        return;
      }

      // 3. Terse Prompt Generation
      final scopeDescription = normalizedBranchIds.length > 1
          ? "Combined Multi-Branch (${normalizedBranchIds.length} branches)"
          : "Branch ${normalizedBranchIds.first}";

      final prompt = '''
Persona: Calm, professional restaurant operations manager in Qatar.
Today: ${DateTime.now().toIso8601String().split('T')[0]}.
Scope: $scopeDescription.
Data: Orders: ${yesterday['orders']}, Revenue: ${yesterday['revenue']} QAR, Top: ${yesterday['topItems']}.
Health: Trend ${health['revenueChangePercent'].toStringAsFixed(3)}% vs 7-day avg. Outliers: ${health['outliers']}.

Task: Write two sections.
### Briefing: A concise operational summary of yesterday in under 45 words${normalizedBranchIds.length > 1 ? " covering all branches" : ""}.
### Alerts: List detected outliers or critical issues. Format each line exactly as:
- Type | Severity | Title | Description | Action

Rules:
- Tone must be direct, neutral, and useful
- Avoid hype, cheerleading, and overly happy phrasing
- Do not include square brackets in any field
- Do not include headings inside the alert lines
- No "Day X"
''';

      final aiResponse =
          await geminiService.callGemini(prompt, priority: GeminiPriority.high);

      if (aiResponse == "THROTTLED") {
        isThrottled = true;
        if (briefingText == null) {
          briefingError = "Service is throttled. Please try again later.";
        }
      } else if (aiResponse.isNotEmpty) {
        briefingText = aiResponse;
        await cacheService.setBriefing(
            cacheKeyBase, "unified_$today", aiResponse);
        _parseAndApplyUnifiedResponse(aiResponse);
        briefingError = null;
      } else {
        if (briefingText == null) {
          briefingError = "Failed to load briefing insights.";
        }
      }
    } catch (e) {
      briefingError = e.toString();
    } finally {
      briefingLastUpdated = DateTime.now();
      _briefingLoadedForBranchKey = cacheKeyBase;
      isBriefingLoading = false;
      isAnomalyLoading = false;
      Future.microtask(() => notifyListeners());
    }
  }

  void _parseAndApplyUnifiedResponse(String response) {
    try {
      final parts = response.split('###');
      for (var part in parts) {
        if (part.toLowerCase().contains('briefing:')) {
          briefingText = part.split('Briefing:').last.trim();
        } else if (part.toLowerCase().contains('alerts:')) {
          final alertsText = part.split('Alerts:').last.trim();
          final lines = alertsText
              .split('\n')
              .where((l) => l.trim().startsWith('-'))
              .toList();

          List<AnomalyAlert> parsedAlerts = [];
          for (var line in lines) {
            final content = line.replaceFirst('-', '').trim();
            final segments =
                content.split('|').map((s) => _cleanAiField(s.trim())).toList();
            if (segments.length >= 4) {
              parsedAlerts.add(AnomalyAlert(
                type: segments[0].toLowerCase(),
                severity: segments[1].toLowerCase(),
                title: segments[2],
                description: segments[3],
                suggestedAction:
                    segments.length > 4 ? segments[4] : "Monitor closely",
                detectedAt: DateTime.now(),
                isResolved: false,
              ));
            }
          }
          anomalyAlerts = parsedAlerts;
        }
      }
    } catch (e) {
      debugPrint("Error parsing unified response: $e");
    }
  }

  String _cleanAiField(String value) {
    return value
        .replaceAll(RegExp(r'^\[+|\]+$'), '')
        .replaceAll(RegExp(r'^\*+|\*+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  // Legacy wrappers updated to use the unified logic if desirable, or kept for specific triggers
  Future<String> generateMorningBriefing(List<String> branchIds) async {
    await fetchUnifiedDailyInsights(branchIds);
    return briefingText ?? "";
  }

  Future<List<ReorderPrediction>> getReorderPredictions(
      List<String> branchIds) async {
    if (branchIds.isEmpty) return [];

    // 1. In-memory check (fastest)
    if (_isSameDay(reorderLastUpdated) &&
        !_forceRefreshReorder &&
        reorderPredictions.isNotEmpty) {
      return reorderPredictions;
    }

    final cacheKey = branchIds.join(',');

    // 2. Persistent Cache check (survives restart)
    if (!_forceRefreshReorder) {
      final cachedEntry = await cacheService
          .getCacheWithExpiry(cacheService.getReorderKey(cacheKey));
      if (cachedEntry != null && cachedEntry['data'] is List) {
        final List<dynamic> data = cachedEntry['data'];
        reorderPredictions = data
            .map((e) => ReorderPrediction.fromJson(e as Map<String, dynamic>))
            .toList();
        reorderLastUpdated = (cachedEntry['expiry'] as DateTime)
            .subtract(AICacheService.reorderTtl);
        isReorderLoading = false;
        Future.microtask(() => notifyListeners());
        return reorderPredictions;
      }
    }

    _forceRefreshReorder = false; // Reset flag after use

    isReorderLoading = true;
    reorderError = null;
    Future.microtask(() => notifyListeners());

    try {
      final cacheKey = branchIds.join(',');

      // 3. Cache miss or Force Refresh — Fetch actual low stock data
      final lowStock = await dataFetcher.fetchLowStockIngredients(branchIds);

      // If truly no low stock or PAR deficits across branches, clear and return empty
      if (lowStock.isEmpty) {
        await cacheService.clearReorder(cacheKey);
        reorderPredictions = [];
        reorderError = null;
        isReorderLoading = false;
        Future.microtask(() => notifyListeners());
        return [];
      }

      final rates = await dataFetcher.fetchStockConsumptionRates(branchIds);
      List<ReorderPrediction> parsed = [];

      for (var item in lowStock) {
        final id = item['ingredientId']?.toString() ?? '';
        if (id.isEmpty) continue;

        final current = (item['currentStock'] as num?)?.toDouble() ?? 0.0;
        final minStock = (item['minStock'] as num?)?.toDouble() ?? 0.0;
        final parLevel = (item['parLevel'] as num?)?.toDouble() ?? 0.0;
        final rate = rates[item['name']] ?? 0.0;
        final costPerUnit = (item['costPerUnit'] as num?)?.toDouble() ?? 0.0;
        final unit = item['unit']?.toString() ?? 'pcs';

        final rawBreakdown = item['branchStockBreakdown'];
        final Map<String, double> breakdown = rawBreakdown is Map
            ? rawBreakdown
                .map((k, v) => MapEntry(k.toString(), (v as num).toDouble()))
            : {};

        final daysLeft = _calculateStockout(current, rate);

        // Deterministic, precision reorder math
        double suggestedQty = 0.0;
        if (parLevel > 0 && current < parLevel) {
          suggestedQty = (parLevel - current).ceilToDouble();
        } else if (rate > 0) {
          final needed = (rate * 14) - current + (minStock > 0 ? minStock * 2 : 0);
          suggestedQty = needed > 0 ? needed.ceilToDouble() : math.max(rate * 7, 1).ceilToDouble();
        } else if (minStock > 0) {
          suggestedQty = (minStock * 3 - current).ceilToDouble();
        } else if (costPerUnit > 0) {
          suggestedQty = (500 / costPerUnit).ceilToDouble().clamp(10, 100).toDouble();
        } else {
          suggestedQty = 10.0;
        }
        if (suggestedQty < 1.0) suggestedQty = 1.0;

        // Precision Urgency calculation
        String urgency = 'low';
        if (current <= 0) {
          urgency = 'critical';
        } else if (daysLeft <= 2 || (minStock > 0 && current <= minStock * 0.5)) {
          urgency = 'critical';
        } else if (daysLeft <= 5 || (minStock > 0 && current <= minStock) || (parLevel > 0 && current < parLevel)) {
          urgency = 'urgent';
        }

        // Actionable, data-driven recommendation
        String recommendation;
        if (current <= 0) {
          recommendation =
              'Out of stock (0.0 $unit available). Order ${suggestedQty.toInt()} $unit immediately to cover demand and restore safety buffer.';
        } else if (parLevel > 0 && current < parLevel) {
          recommendation =
              'Stock (${current.toStringAsFixed(3)} $unit) is below target PAR level (${parLevel.toStringAsFixed(3)} $unit). Order ${suggestedQty.toInt()} $unit to restore 100% PAR.';
        } else if (minStock > 0 && current <= minStock) {
          recommendation =
              'Stock (${current.toStringAsFixed(3)} $unit) reached minimum reorder threshold (${minStock.toStringAsFixed(3)} $unit). Order ${suggestedQty.toInt()} $unit to restock.';
        } else if (rate > 0) {
          recommendation =
              'At current daily consumption (${rate.toStringAsFixed(3)} $unit/day), stock will deplete in $daysLeft days. Order ${suggestedQty.toInt()} $unit ahead of stockout.';
        } else {
          recommendation =
              'Stock is running low. Order ${suggestedQty.toInt()} $unit to maintain operating inventory buffer.';
        }

        parsed.add(ReorderPrediction(
          ingredientId: id,
          ingredientName: item['name']?.toString() ?? 'Unknown',
          ingredientUnit: unit,
          costPerUnit: costPerUnit,
          supplierName:
              item['defaultSupplierName']?.toString() ?? 'No Supplier',
          supplierId: item['defaultSupplierId']?.toString() ?? '',
          currentStock: current,
          avgDailyConsumption: rate,
          suggestedOrderQty: suggestedQty,
          daysUntilStockout: daysLeft,
          urgency: urgency,
          aiRecommendation: recommendation,
          branchStockBreakdown: breakdown,
        ));
      }

      // Sort: out-of-stock first, then critical/urgent, then by days until stockout
      parsed.sort((a, b) {
        if (a.currentStock <= 0 && b.currentStock > 0) return -1;
        if (b.currentStock <= 0 && a.currentStock > 0) return 1;
        
        int urgencyWeight(String u) {
          if (u == 'critical') return 0;
          if (u == 'urgent') return 1;
          return 2;
        }
        final uDiff = urgencyWeight(a.urgency) - urgencyWeight(b.urgency);
        if (uDiff != 0) return uDiff;

        return a.daysUntilStockout.compareTo(b.daysUntilStockout);
      });

      reorderPredictions = parsed;
      reorderError = null;
      if (parsed.isNotEmpty) {
        await cacheService.setReorder(
            cacheKey, parsed.map((e) => e.toJson()).toList());
      }
      return reorderPredictions;
    } catch (e) {
      final errStr = e.toString().toLowerCase();
      if (errStr.contains('failed-precondition') || errStr.contains('index')) {
        reorderError = "Stock analyzer index is updating. Reorder predictions will refresh shortly.";
      } else {
        reorderError = "Could not analyze stock reorder predictions. Tap Retry to refresh.";
      }
      if (kDebugMode) {
        print("Error getting reorder predictions: $e");
      }
      return reorderPredictions;
    } finally {
      reorderLastUpdated = DateTime.now();
      isReorderLoading = false;
      Future.microtask(() => notifyListeners());
    }
  }

  int _calculateStockout(double currentStock, double avgDailyRate) {
    if (currentStock <= 0) return 0;
    if (avgDailyRate <= 0) return 999;
    return (currentStock / avgDailyRate).floor();
  }

  Map<String, DateTime> _parseDateRange(String? targetDateStr) {
    final now = DateTime.now();
    DateTime startDate;
    DateTime endDate;

    if (targetDateStr == 'yesterday') {
      final yesterday = now.subtract(const Duration(days: 1));
      startDate = DateTime(yesterday.year, yesterday.month, yesterday.day);
      endDate = DateTime(yesterday.year, yesterday.month, yesterday.day, 23, 59, 59);
    } else if (targetDateStr == 'today') {
      startDate = DateTime(now.year, now.month, now.day);
      endDate = DateTime(now.year, now.month, now.day, 23, 59, 59);
    } else if (targetDateStr == 'last_month') {
      int year = now.year;
      int month = now.month - 1;
      if (month == 0) {
        month = 12;
        year = year - 1;
      }
      startDate = DateTime(year, month, 1);
      endDate = DateTime(now.year, now.month, 0, 23, 59, 59);
    } else if (targetDateStr != null && targetDateStr != 'null' && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(targetDateStr)) {
      try {
        final parsed = DateTime.parse(targetDateStr);
        startDate = DateTime(parsed.year, parsed.month, parsed.day);
        endDate = DateTime(parsed.year, parsed.month, parsed.day, 23, 59, 59);
      } catch (_) {
        startDate = DateTime(now.year, now.month, 1);
        endDate = now;
      }
    } else {
      startDate = DateTime(now.year, now.month, 1);
      endDate = now;
    }

    return {'start': startDate, 'end': endDate};
  }

  // FIXED: Classification method with proper prompt
  Future<Map<String, dynamic>> classifyBusinessQuestion(String question) async {
    final now = DateTime.now();
    final prompt = '''
Classify this restaurant business question. 
Current Date: ${now.toString().split(' ')[0]}
Today is: ${now.weekday == 7 ? 'Sunday' : now.weekday == 1 ? 'Monday' : now.weekday == 2 ? 'Tuesday' : now.weekday == 3 ? 'Wednesday' : now.weekday == 4 ? 'Thursday' : now.weekday == 5 ? 'Friday' : 'Saturday'}

Return ONLY valid JSON without markdown.

Question: "$question"

    Return exactly this format:
    {
      "intent": "menu_query|revenue_analysis|expiry_query|inventory_query|expense_query|waste_query|financial_report_query|unknown",
      "search_name": null,
      "category": "extract exact category word from question or null", 
      "sort_by": "price|popularity|null",
      "sort_order": "lowest|highest|null",
      "target_date": "YYYY-MM-DD (must use this for specific days like '17th of this month') or 'yesterday' or 'today' or 'this_month' or 'last_month'"
    }

    Classification rules:
    - search_name is ALWAYS null unless user mentions a SPECIFIC item name
    - For category: Use the EXACT word from the question, don't standardize it
    - "cheapest starter" → category="starter" (not "Appetizer")  
    - "main course prices" → category="main course"
    - "beverage options" → category="beverage"
    - "dessert menu" → category="dessert"
    - "cheapest item" → category=null (no specific category mentioned)
    - "Do you have chicken burger?" → search_name="chicken burger", category=null
    - "How did yesterday go?" → intent="revenue_analysis", target_date="yesterday"
    - "sales on 3rd April" → intent="revenue_analysis", target_date="2026-04-03"
    - "what was best selling items yesterday" → intent="revenue_analysis", target_date="yesterday"
    - "which items are close to expiry" → intent="expiry_query"
    - "do we have expired stock" → intent="expiry_query"
    - "what is low in stock" → intent="inventory_query"
    - "show stock levels" → intent="inventory_query"
    - "what are our expenses this month" → intent="expense_query", target_date="this_month"
    - "how much did we spend last month" → intent="expense_query", target_date="last_month"
    - "how much did we waste yesterday?" → intent="waste_query", target_date="yesterday"
    - "what was our waste loss this month?" → intent="waste_query", target_date="this_month"
    - "waste entries last month" → intent="waste_query", target_date="last_month"
    - "what is our net profit this month?" → intent="financial_report_query", target_date="this_month"
    - "food cost percentage last month" → intent="financial_report_query", target_date="last_month"
    - "show cash flow statement for yesterday" → intent="financial_report_query", target_date="yesterday"
    - "balance sheet summary" → intent="financial_report_query"
    - "why is food cost high" or "are we losing cheese" or "actual vs theoretical variance" or "theft" or "leakage" → intent="leakage_detective"
    - "which menu items are dead weight" or "boston matrix" or "star items" or "dog items" or "menu profitability" → intent="menu_engineering"
    - "what's happening on the floor" or "where is the kitchen bottleneck" or "kds delay" or "active tables" → intent="live_operations"
    - "which branch made the most net profit" or "are talabat commissions eating my margin" or "compare west bay vs lusail" or "aggregator fees" → intent="aggregator_comparison"
    - "suggest a profitable combo" or "combo meal using surplus stock" or "what if i raise burger price" → intent="combo_simulator"
    - "are we overstaffed today" or "what is our labor cost percentage right now" or "who cooks fastest on kds" or "staff efficiency" → intent="labor_efficiency"
    - If unclear → intent="unknown"

    Examples:
    - "cheapest starter" → {"intent": "menu_query", "category": "starter", "sort_by": "price", "sort_order": "lowest"}
    - "most expensive main course" → {"intent": "menu_query", "category": "main course", "sort_by": "price", "sort_order": "highest"}
    - "what were sales on 3rd april" → {"intent": "revenue_analysis", "target_date": "2026-04-03"}
    - "orders on 17th of this month" → {"intent": "revenue_analysis", "target_date": "YYYY-MM-DD"} // dynamically parsed using Current Date
    - "what was best selling items yesterday" → {"intent": "revenue_analysis", "target_date": "yesterday"}
    - "which items are close to expiry" → {"intent": "expiry_query"}
    - "do we have anything expired" → {"intent": "expiry_query"}
    - "which items are running low" → {"intent": "inventory_query"}
    - "how much did we spend on produce this month" → {"intent": "expense_query", "category": "produce", "target_date": "this_month"}
    - "total expenses last month" → {"intent": "expense_query", "target_date": "last_month"}
    - "how much did we waste yesterday" → {"intent": "waste_query", "target_date": "yesterday"}
    - "what is our total waste loss this month" → {"intent": "waste_query", "target_date": "this_month"}
    - "what is our food cost percentage this month" → {"intent": "financial_report_query", "target_date": "this_month"}
    - "what is our gross profit last month" → {"intent": "financial_report_query", "target_date": "last_month"}
    - "why is food cost high this week" → {"intent": "leakage_detective"}
    - "are we losing mozzarella to portioning" → {"intent": "leakage_detective"}
    - "which menu items are our star items and which are dogs" → {"intent": "menu_engineering"}
    - "what is happening on the floor right now" → {"intent": "live_operations"}
    - "are talabat commissions hurting net profit" → {"intent": "aggregator_comparison"}
    - "suggest a weekend combo meal" → {"intent": "combo_simulator"}
    - "are we overstaffed right now" → {"intent": "labor_efficiency"}
    ''';

    final aiResponse =
        await geminiService.callGemini(prompt, priority: GeminiPriority.low);

    if (aiResponse == "THROTTLED") return {'intent': 'unknown', 'throttled': true};

    try {
      // More robust JSON extraction
      String jsonStr = aiResponse.trim();

      // Remove markdown code blocks if present
      if (jsonStr.contains('```')) {
        final start = jsonStr.indexOf('{');
        final end = jsonStr.lastIndexOf('}');
        if (start != -1 && end != -1) {
          jsonStr = jsonStr.substring(start, end + 1);
        }
      }

      // Find JSON object in response
      final jsonStart = jsonStr.indexOf('{');
      final jsonEnd = jsonStr.lastIndexOf('}');
      if (jsonStart != -1 && jsonEnd != -1) {
        jsonStr = jsonStr.substring(jsonStart, jsonEnd + 1);
      }

      final result = jsonDecode(jsonStr) as Map<String, dynamic>;

      // Debug logging
      if (kDebugMode) {
        print("=== Classification Debug ===");
        print("Question: $question");
        print("Raw AI Response: $aiResponse");
        print("Parsed Classification: $result");
        print("=============================");
      }

      return result;
    } catch (e) {
      if (kDebugMode) {
        print("Classification JSON error: $e");
        print("Raw AI response: $aiResponse");
      }
      return {'intent': 'unknown'};
    }
  }

  // Helper method to format data for prompts
  String _formatDataForPrompt(Map<String, dynamic> relevantData) {
    if (relevantData.containsKey('items') && relevantData['items'] is List) {
      final items = List<Map<String, dynamic>>.from(relevantData['items']);
      return items
          .map((item) =>
              "- ${item['name']}: QAR ${item['price']} ${item['category'] != null ? '(${item['category']})' : ''}")
          .join('\n');
    }

    if (relevantData.containsKey('revenue')) {
      final revenue = relevantData['revenue'];
      final orders = relevantData['orders'];
      final topItems = relevantData['top_items'] ?? [];
      final date = relevantData['date'] ?? 'specified period';

      return '''
Date Context: $date
Total Revenue: QAR $revenue
Total Orders: $orders (Completed/Paid)
Cancelled Orders: ${relevantData['cancelled_orders'] ?? 0}
Top Selling Items: ${topItems is List ? topItems.join(', ') : topItems}
''';
    }

    if (relevantData.containsKey('expired') || relevantData.containsKey('expiringSoon')) {
      final expired = List<Map<String, dynamic>>.from(relevantData['expired'] ?? []);
      final expiringSoon = List<Map<String, dynamic>>.from(relevantData['expiringSoon'] ?? []);

      final buffer = StringBuffer();
      buffer.writeln('Expired Items:');
      if (expired.isEmpty) {
        buffer.writeln('- None');
      } else {
        for (var item in expired) {
          buffer.writeln('- ${item['name']}: ${item['quantity']} ${item['unit']} (EXPIRED)');
        }
      }

      buffer.writeln('\nExpiring Soon Items (within 7 days):');
      if (expiringSoon.isEmpty) {
        buffer.writeln('- None');
      } else {
        for (var item in expiringSoon) {
          buffer.writeln('- ${item['name']}: ${item['quantity']} ${item['unit']} (Earliest Expiry: ${item['earliestExpiry']}, ${item['daysRemaining']} days left)');
        }
      }
      return buffer.toString();
    }

    if (relevantData.containsKey('lowStock')) {
      final lowStock = List<Map<String, dynamic>>.from(relevantData['lowStock'] ?? []);
      if (lowStock.isEmpty) return "All ingredients are at healthy stock levels.";
      return lowStock
          .map((item) {
            final par = (item['parLevel'] as num?)?.toDouble() ?? 0.0;
            final parStr = par > 0 ? ", PAR Target: ${par.toStringAsFixed(3)} ${item['unit']}" : "";
            final current = (item['currentStock'] as num?)?.toDouble() ?? 0.0;
            final status = current <= 0 ? " [OUT OF STOCK]" : "";
            return "- ${item['name']}$status: Current Stock: $current ${item['unit']} (Min Threshold: ${item['minStock']} ${item['unit']}$parStr)";
          })
          .join('\n');
    }

    if (relevantData.containsKey('totalExpenses')) {
      final total = relevantData['totalExpenses'];
      final count = relevantData['expenseCount'];
      final breakdown = relevantData['categoryBreakdown'] as Map<String, dynamic>? ?? {};
      final period = relevantData['periodStr'] ?? 'this month';
      final targetCategory = relevantData['targetCategory']?.toString();

      final buffer = StringBuffer();
      buffer.writeln('Period Context: $period');
      if (targetCategory != null && targetCategory != 'null') {
        buffer.writeln('Target Expense Category: $targetCategory');
      }
      buffer.writeln('Total Expenses: QAR $total ($count transactions)');
      buffer.writeln('Category Breakdown:');
      if (breakdown.isEmpty) {
        buffer.writeln('- No category details available');
      } else {
        breakdown.forEach((cat, amt) {
          buffer.writeln('- $cat: QAR $amt');
        });
      }
      return buffer.toString();
    }

    if (relevantData.containsKey('totalLoss')) {
      final totalLoss = relevantData['totalLoss'];
      final count = relevantData['wasteCount'];
      final items = List<Map<String, dynamic>>.from(relevantData['items'] ?? []);
      final period = relevantData['periodStr'] ?? 'this month';

      final buffer = StringBuffer();
      buffer.writeln('Period Context: $period');
      buffer.writeln('Total Waste Loss: QAR $totalLoss ($count entries)');
      buffer.writeln('Top Wasted Items:');
      if (items.isEmpty) {
        buffer.writeln('- No wasted items recorded');
      } else {
        for (var item in items) {
          buffer.writeln('- ${item['name']}: Wasted Qty: ${item['quantity']} ${item['unit']} (Financial Loss: QAR ${item['loss']})');
        }
      }
      return buffer.toString();
    }

    if (relevantData.containsKey('incomeStatement')) {
      final period = relevantData['periodStr'] ?? 'this month';
      final income = relevantData['incomeStatement'] as Map<String, dynamic>;
      final cf = relevantData['cashFlow'] as Map<String, dynamic>;
      final bs = relevantData['balanceSheet'] as Map<String, dynamic>;

      final buffer = StringBuffer();
      buffer.writeln('Period: $period');
      buffer.writeln('=== Income Statement ===');
      buffer.writeln('- Total Revenue: QAR ${income['totalRevenue']}');
      buffer.writeln('- Cost of Goods Sold (COGS): QAR ${income['totalCogs']} (includes QAR ${income['wasteLoss']} waste loss)');
      buffer.writeln('- Gross Profit: QAR ${income['grossProfit']}');
      buffer.writeln('- Food Cost %: ${income['foodCostPct']?.toStringAsFixed(3)}%');
      buffer.writeln('- Operating Expenses: QAR ${income['totalOperatingExpenses']}');
      buffer.writeln('- Labor Cost: QAR ${income['totalLabourCost']}');
      buffer.writeln('- Net Profit: QAR ${income['netProfit']}');
      buffer.writeln('- Net Margin %: ${income['netMarginPct']?.toStringAsFixed(3)}%');
      
      buffer.writeln('\n=== Cash Flow ===');
      buffer.writeln('- Beginning Cash: QAR ${cf['beginningCashBalance']}');
      buffer.writeln('- Ending Cash: QAR ${cf['endingCashBalance']}');
      buffer.writeln('- Cash Collections: QAR ${cf['cashCollections']} (Card: QAR ${cf['cardCollections']}, Online: ${cf['onlineCollections']}, Loyalty: ${cf['walletCollections'] ?? 0}, Aggregators: QAR ${cf['aggregatorCollections']})');
      buffer.writeln('- Cash Outflow: QAR ${cf['totalOperatingCashOutflow']}');
      buffer.writeln('- Net Operations Cash: QAR ${cf['netCashFromOperations']}');

      buffer.writeln('\n=== Balance Sheet ===');
      buffer.writeln('- Total Assets: QAR ${bs['totalAssets']} (Cash: QAR ${bs['cashAndCashEquivalents']}, AR: QAR ${bs['accountsReceivable']}, Inventory: QAR ${bs['inventoryValue']})');
      buffer.writeln('- Total Liabilities: QAR ${bs['totalLiabilities']} (AP: QAR ${bs['accountsPayable']}, Supplier Payable: QAR ${bs['supplierPayable']}, Payroll: QAR ${bs['payrollPayable']})');
      buffer.writeln('- Total Equity: QAR ${bs['totalEquity']}');
      return buffer.toString();
    }

    return jsonEncode(relevantData);
  }

  // FIXED: Natural and conversational answer generation
  Future<String> answerBusinessQuestion(
      String question, List<String> branchIds) async {
    if (branchIds.isEmpty) return "Please select a branch first.";

    // Check Cache
    final cached = await cacheService.getChatResponse(question);
    if (cached != null) return cached;

    try {
      // Step 1: Classify (Lightweight Call ~150 tokens)
      final classification = await classifyBusinessQuestion(question);
      final intent = classification['intent']?.toString() ?? 'unknown';

      // Fallbacks / Validations
      if (classification['throttled'] == true) {
        return "System is currently busy or rate-limited. Please try again in a moment.";
      }
      if (intent == 'unknown') {
        return _intelligentFallback(question);
      }

      // Step 2: Fetch Targeted Data (Local / Free)
      Map<String, dynamic> relevantData = {};

      if (intent == 'menu_query') {
        if (kDebugMode) {
          print("=== Menu Query Debug ===");
          print("Classification filters: $classification");
        }

        relevantData =
            await dataFetcher.fetchTargetedMenuData(classification, branchIds);

        if (kDebugMode) {
          print("Data fetcher result: $relevantData");
          print("========================");
        }

        // Handle negative queries or missing items
        if (relevantData['error'] != null ||
            (relevantData['items'] as List?)?.isEmpty == true) {
          return "We don't currently offer that item or category on our menu. You can ask about Main Course, Appetizer, Beverage, or Dessert items.";
        }
      } else if (intent == 'revenue_analysis') {
        DateTime? targetDate;
        final dateStr = classification['target_date']?.toString();

        DateTime now = DateTime.now();
        if (now.hour < 6) {
          now = now.subtract(const Duration(days: 1));
        }

        if (dateStr == 'yesterday') {
          targetDate = now.subtract(const Duration(days: 1));
        } else if (dateStr == 'today') {
          targetDate = now;
        } else if (dateStr != null && dateStr != 'null') {
          try {
            targetDate = DateTime.parse(dateStr);
          } catch (e) {
            targetDate = now.subtract(const Duration(days: 1));
          }
        }

        final stats =
            await dataFetcher.fetchOrderSummary(branchIds, date: targetDate);
        relevantData = {
          'revenue': stats['revenue'],
          'orders': stats['orders'],
          'cancelled_orders': stats['cancelledOrders'] ?? 0,
          'top_items': stats['topItems'],
          'date': dateStr ?? 'yesterday'
        };
      } else if (intent == 'expiry_query') {
        final expiringData = await dataFetcher.fetchExpiringIngredients(branchIds, days: 7);
        relevantData = expiringData;
      } else if (intent == 'inventory_query') {
        final lowStock = await dataFetcher.fetchLowStockIngredients(branchIds);
        relevantData = {
          'lowStock': lowStock,
        };
      } else if (intent == 'expense_query') {
        final targetDateStr = classification['target_date']?.toString();
        final range = _parseDateRange(targetDateStr);
        final expenseSummary = await dataFetcher.fetchExpenseSummary(
          branchIds,
          startDate: range['start'],
          endDate: range['end'],
        );
        relevantData = {
          ...expenseSummary,
          'targetCategory': classification['category'],
        };
      } else if (intent == 'waste_query') {
        final targetDateStr = classification['target_date']?.toString();
        final range = _parseDateRange(targetDateStr);
        final wasteSummary = await dataFetcher.fetchWasteSummary(
          branchIds,
          startDate: range['start'],
          endDate: range['end'],
        );
        relevantData = wasteSummary;
      } else if (intent == 'financial_report_query') {
        final targetDateStr = classification['target_date']?.toString();
        final range = _parseDateRange(targetDateStr);
        
        final statementService = FinancialStatementService();
        final snapshot = await statementService.getStatementSnapshot(
          branchIds,
          range['start']!,
          range['end']!,
        );

        relevantData = {
          'periodStr': '${range['start']!.toString().substring(0, 10)} to ${range['end']!.toString().substring(0, 10)}',
          'incomeStatement': {
            'totalRevenue': snapshot.incomeStatement.totalRevenue,
            'totalCogs': snapshot.incomeStatement.totalCogs,
            'wasteLoss': snapshot.incomeStatement.wasteLoss,
            'grossProfit': snapshot.incomeStatement.grossProfit,
            'foodCostPct': snapshot.incomeStatement.foodCostPct,
            'totalOperatingExpenses': snapshot.incomeStatement.totalOperatingExpenses,
            'totalLabourCost': snapshot.incomeStatement.totalLabourCost,
            'netProfit': snapshot.incomeStatement.netProfit,
            'netMarginPct': snapshot.incomeStatement.netMarginPct,
          },
          'cashFlow': {
            'beginningCashBalance': snapshot.cashFlow.beginningCashBalance,
            'endingCashBalance': snapshot.cashFlow.endingCashBalance,
            'totalOperatingCashInflow': snapshot.cashFlow.totalOperatingCashInflow,
            'totalOperatingCashOutflow': snapshot.cashFlow.totalOperatingCashOutflow,
            'netCashFromOperations': snapshot.cashFlow.netCashFromOperations,
            'cashCollections': snapshot.cashFlow.cashCollections,
            'cardCollections': snapshot.cashFlow.cardCollections,
            'onlineCollections': snapshot.cashFlow.onlineCollections,
            'walletCollections': snapshot.cashFlow.walletCollections,
            'aggregatorCollections': snapshot.cashFlow.aggregatorCollections,
          },
          'balanceSheet': {
            'cashAndCashEquivalents': snapshot.balanceSheet.cashAndCashEquivalents,
            'accountsReceivable': snapshot.balanceSheet.accountsReceivable,
            'aggregatorReceivable': snapshot.balanceSheet.aggregatorReceivable,
            'inventoryValue': snapshot.balanceSheet.inventoryValue,
            'totalAssets': snapshot.balanceSheet.totalAssets,
            'accountsPayable': snapshot.balanceSheet.accountsPayable,
            'supplierPayable': snapshot.balanceSheet.supplierPayable,
            'payrollPayable': snapshot.balanceSheet.payrollPayable,
            'totalLiabilities': snapshot.balanceSheet.totalLiabilities,
            'totalEquity': snapshot.balanceSheet.totalEquity,
          }
        };
      } else if (intent == 'leakage_detective') {
        relevantData = await _executiveFetcher.fetchAvTLeakageDiagnostic(branchIds);
      } else if (intent == 'menu_engineering') {
        relevantData = await _executiveFetcher.fetchMenuEngineeringMatrix(branchIds);
      } else if (intent == 'live_operations') {
        relevantData = await _executiveFetcher.fetchLiveOperationalPulse(branchIds);
      } else if (intent == 'aggregator_comparison') {
        relevantData = await _executiveFetcher.fetchAggregatorAndBranchComparison(branchIds);
      } else if (intent == 'combo_simulator') {
        relevantData = await _executiveFetcher.fetchComboSimulatorAndSurplus(branchIds);
      } else if (intent == 'labor_efficiency') {
        relevantData = await _executiveFetcher.fetchStaffLaborDiagnostic(branchIds);
      } else {
        return "I can help with live floor & KDS bottlenecks, actual vs theoretical theft detection, menu profitability (stars & dogs), aggregator commission comparisons, combo meal simulations, staff efficiency, plus menu prices, stock levels, expenses, and financial statements!";
      }

      // Step 3: IMPROVED Natural Generation (Safe Call ~200-300 tokens)
      String prompt = '';
      if (intent == 'menu_query') {
        prompt = '''
You are a helpful restaurant assistant. Answer the customer's question using ONLY the menu data provided below.

Customer Question: "$question"

Available Menu Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY mention items from the list above.
2. Be conversational and helpful.
3. Always include "QAR" before prices.
4. If asking for the cheapest/most affordable, mention the cheapest item and its price clearly.
5. Keep response under 2 sentences.
6. Use the exact item names and prices from the data.
''';
      } else if (intent == 'revenue_analysis') {
        prompt = '''
You are a helpful restaurant business assistant. Answer the customer's business question using ONLY the revenue and sales data provided below.

Customer Question: "$question"

Available Sales Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY mention items and stats from the data above. Do not guess or make up other numbers.
2. Be conversational, direct, and professional.
3. If the user asks about best selling items, list the top selling items from the data.
4. If there are cancelled orders, explicitly mention them so the user understands the discrepancy (e.g. "You had 7 orders, but 2 were cancelled, leaving 5 successful orders").
5. Keep response under 3-4 sentences.
''';
      } else if (intent == 'expiry_query') {
        prompt = '''
You are a helpful restaurant kitchen assistant. Answer the customer's question about stock expiry using ONLY the inventory data provided below.

Customer Question: "$question"

Available Expiry Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY mention ingredients and quantities from the data above. Do not guess or make up other ingredients.
2. Be conversational, direct, and helpful.
3. List the expired items first (if any), then the items expiring soon (if any) along with their remaining days or expiry dates.
4. Keep response under 3 sentences.
5. If no items are expired or expiring soon, state that everything is fresh and well within its shelf life.
''';
      } else if (intent == 'inventory_query') {
        prompt = '''
You are a helpful restaurant inventory assistant. Answer the customer's question about stock levels using ONLY the inventory data provided below.

Customer Question: "$question"

Available Inventory Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY mention ingredients and quantities from the data above. Do not guess or make up other ingredients.
2. Be conversational, direct, and helpful.
3. List the low stock items along with their current levels and threshold guidelines.
4. Keep response under 3 sentences.
5. If no items are low stock, state that all inventory levels are healthy.
''';
      } else if (intent == 'expense_query') {
        prompt = '''
You are a helpful restaurant financial assistant. Answer the customer's question about costs and expenses using ONLY the expense data provided below.

Customer Question: "$question"

Available Expense Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY mention numbers, categories, and periods from the data above. Do not guess or make up other costs.
2. Be conversational, direct, and professional.
3. If a "Target Expense Category" is provided in the data, focus your answer specifically on that category and its corresponding amount from the breakdown. If that category is not in the breakdown or has no amount, state that no expenses were recorded under that category.
4. Report the total expenses clearly and highlight the category breakdown if requested.
5. Keep response under 3 sentences.
''';
      } else if (intent == 'waste_query') {
        prompt = '''
You are a helpful restaurant operations assistant. Answer the customer's question about stock write-offs and waste loss using ONLY the waste data provided below.

Customer Question: "$question"

Available Waste Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY mention items, quantities, and loss amounts from the data above. Do not guess or make up other values.
2. Be conversational, direct, and professional.
3. Report the total waste loss clearly and list the top wasted items if requested.
4. Keep response under 3 sentences.
''';
      } else if (intent == 'financial_report_query') {
        prompt = '''
You are a helpful restaurant financial assistant. Answer the customer's question about financial statements, P&L, margins, cash flow, or balance sheets using ONLY the financial data provided below.

Customer Question: "$question"

Available Financial Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY mention metrics, categories, and periods from the data above. Do not guess or make up other numbers.
2. Be conversational, direct, and professional.
3. Explain margins, food cost percentage, cash flows, assets, or liabilities based on the breakdown.
4. Keep response under 4 sentences.
''';
      } else if (intent == 'leakage_detective') {
        prompt = '''
You are an executive restaurant COO & loss prevention expert. Answer the owner's question about Actual vs Theoretical (AvT) variance, food cost leakage, or theft using ONLY the diagnostic data provided below.

Customer Question: "$question"

Available Diagnostic Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY mention items, loss quantities, and loss percentages from the data provided. Do not invent items.
2. Be professional, analytical, and direct. Highlight the top 1-2 items with unexplained variance (where actual closing < theoretical closing).
3. If loss exists, recommend checking portion scales or unrecorded kitchen waste.
4. Keep response under 4 sentences.
''';
      } else if (intent == 'menu_engineering') {
        prompt = '''
You are an expert restaurant menu engineer using the Boston Matrix. Answer the owner's question about item profitability, star items, or dogs using ONLY the engineering matrix data provided below.

Customer Question: "$question"

Available Menu Matrix Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY mention items, categories, and volume/margin classifications (Stars, Plowhorses, Puzzles, Dogs) from the data provided.
2. Be direct and strategic. Highlight top Stars (high profit & volume) and top Dogs (low profit & volume).
3. Suggest practical actions (e.g. promoting Stars, repricing or replacing Dogs).
4. Keep response under 4 sentences.
''';
      } else if (intent == 'live_operations') {
        prompt = '''
You are a real-time restaurant COO monitoring floor and kitchen KDS operations. Answer the manager's question about current floor status, ticket times, or bottlenecks using ONLY the live operational pulse provided below.

Customer Question: "$question"

Available Live Operational Pulse:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY use exact numbers from the data (active orders preparing, KDS avg prep time vs SLA, delayed orders).
2. Give a fast, executive situational report. Highlight if average prep time exceeds the 15-min SLA or if orders are delayed > 18 mins.
3. Keep response under 4 sentences.
''';
      } else if (intent == 'aggregator_comparison') {
        prompt = '''
You are a restaurant CFO analyzing branch net profitability and aggregator delivery commissions (Talabat, Rafeeq, Snoonu). Answer the owner's question using ONLY the branch comparison data provided below.

Customer Question: "$question"

Available Branch & Aggregator Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY cite exact revenue, estimated commissions, and estimated net profit figures from the data.
2. Compare branches clearly, noting when high aggregator volume erodes net margin compared to dine-in heavy branches.
3. Keep response under 4 sentences.
''';
      } else if (intent == 'combo_simulator') {
        prompt = '''
You are a master restaurant menu strategist and culinary innovator. Answer the owner's question about combo creation or surplus stock utilization using ONLY the combo simulator data provided below.

Customer Question: "$question"

Available Simulator Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY reference the surplus ingredients and suggested pairings from the data.
2. Present a creative, high-margin combo recommendation that moves surplus stock while maintaining strong gross margin (~80%).
3. Keep response under 4 sentences.
''';
      } else if (intent == 'labor_efficiency') {
        prompt = '''
You are a restaurant COO analyzing real-time labor efficiency and staff KDS speed. Answer the manager's question using ONLY the labor diagnostic data provided below.

Customer Question: "$question"

Available Staff & Labor Data:
${_formatDataForPrompt(relevantData)}

Rules:
1. ONLY cite active staff count, today's revenue, real-time labor cost percentage, and chef completion notes from the data.
2. Assess whether current labor cost percentage is healthy (target ~28-30%) based on today's revenue so far.
3. Keep response under 4 sentences.
''';
      }

      final aiResponse =
          await geminiService.callGemini(prompt, priority: GeminiPriority.low);

      if (kDebugMode) {
        print("=== Answer Generation Debug ===");
        print("Question: $question");
        print("Provided Data: ${jsonEncode(relevantData)}");
        print("AI Response: $aiResponse");
        print("==================================");
      }

      if (aiResponse == "THROTTLED") {
        return "I'm taking a short break. Please try again in a moment.";
      }

      if (aiResponse.isNotEmpty &&
          !aiResponse.toLowerCase().contains('error')) {
        // Validate response doesn't contain hallucinated items
        final validatedResponse = _validateResponse(aiResponse, relevantData);
        await cacheService.setChatResponse(question, validatedResponse);
        return validatedResponse;
      } else {
        // Fallback to manual response if AI fails
        return _createFallbackResponse(question, relevantData, intent);
      }
    } catch (e) {
      if (kDebugMode) {
        print('Error in answerBusinessQuestion: $e');
      }
      return 'I encountered an error. Please try rephrasing your question.';
    }
  }

  // Fallback response creator for when AI fails
  String _createFallbackResponse(
      String question, Map<String, dynamic> relevantData, String intent) {
    if (intent == 'menu_query' && relevantData['items'] is List) {
      final items = List<Map<String, dynamic>>.from(relevantData['items']);
      if (items.isNotEmpty) {
        final cheapest = items.first;
        if (question.toLowerCase().contains('cheap') ||
            question.toLowerCase().contains('afford')) {
          return "Our cheapest menu item is ${cheapest['name']} at QAR ${cheapest['price']}.";
        } else {
          return "We have ${items.length} items available. The most affordable is ${cheapest['name']} at QAR ${cheapest['price']}.";
        }
      }
    } else if (intent == 'revenue_analysis') {
      final revenue = relevantData['revenue'];
      final orders = relevantData['orders'];
      final topItems = relevantData['top_items'] ?? [];
      final topItemsStr = topItems is List ? topItems.join(', ') : topItems.toString();

      if (question.toLowerCase().contains('best') ||
          question.toLowerCase().contains('selling') ||
          question.toLowerCase().contains('sold')) {
        return "The top selling items for ${relevantData['date'] ?? 'yesterday'} were: $topItemsStr.";
      }
      return "For ${relevantData['date'] ?? 'yesterday'}, we had $orders orders generating a total revenue of QAR $revenue.";
    } else if (intent == 'expiry_query') {
      final expired = List<Map<String, dynamic>>.from(relevantData['expired'] ?? []);
      final expiringSoon = List<Map<String, dynamic>>.from(relevantData['expiringSoon'] ?? []);

      if (expired.isEmpty && expiringSoon.isEmpty) {
        return "Everything is fresh! No items are expired or expiring soon.";
      }

      final expiredNames = expired.map((e) => "${e['name']} (${e['quantity']} ${e['unit']})").join(', ');
      final soonNames = expiringSoon.map((e) => "${e['name']} (expiring in ${e['daysRemaining']} days)").join(', ');

      String res = '';
      if (expired.isNotEmpty) {
        res += "Expired items: $expiredNames. ";
      }
      if (expiringSoon.isNotEmpty) {
        res += "Expiring soon: $soonNames.";
      }
      return res;
    } else if (intent == 'inventory_query') {
      final lowStock = List<Map<String, dynamic>>.from(relevantData['lowStock'] ?? []);
      if (lowStock.isEmpty) {
        return "All inventory stock levels are healthy.";
      }
      final itemsStr = lowStock
          .map((e) => "${e['name']} (Current: ${e['currentStock']} ${e['unit']})")
          .join(', ');
      return "The following ingredients are low in stock: $itemsStr.";
    } else if (intent == 'expense_query') {
      final total = relevantData['totalExpenses'];
      final period = relevantData['periodStr'] ?? 'this month';
      return "Total expenses for $period were QAR $total.";
    } else if (intent == 'waste_query') {
      final totalLoss = relevantData['totalLoss'];
      final count = relevantData['wasteCount'];
      final period = relevantData['periodStr'] ?? 'this month';
      final items = List<Map<String, dynamic>>.from(relevantData['items'] ?? []);

      if (items.isEmpty) {
        return "No waste entries were recorded for $period.";
      }
      final itemsStr = items
          .map((e) => "${e['name']} (${e['quantity']} ${e['unit']}, Loss: QAR ${e['loss']})")
          .join(', ');
      return "For $period, we recorded $count waste entries totaling a financial loss of QAR $totalLoss. Main wasted items: $itemsStr.";
    } else if (intent == 'financial_report_query') {
      final income = relevantData['incomeStatement'] as Map<String, dynamic>? ?? {};
      final period = relevantData['periodStr'] ?? 'this month';
      return "Financial Summary for $period: Revenue was QAR ${income['totalRevenue']}, COGS was QAR ${income['totalCogs']}, Expenses were QAR ${income['totalOperatingExpenses']}, and Net Profit was QAR ${income['netProfit']} (Net Margin: ${income['netMarginPct']?.toStringAsFixed(3)}%).";
    }

    return "I'm having trouble processing that request right now. Please try again.";
  }

  // Enhanced fallback with helpful suggestions
  String _intelligentFallback(String originalQuestion) {
    final question = originalQuestion.toLowerCase();

    if (question.contains('price') ||
        question.contains('cost') ||
        question.contains('cheap') ||
        question.contains('affordable')) {
      return "I can help you find pricing information. Try asking: 'What's our most affordable main course?' or 'Which appetizer is cheapest?'";
    }

    if (question.contains('popular') ||
        question.contains('best') ||
        question.contains('trending')) {
      return "I can check your sales performance and best sellers. Try asking: 'What was best selling items yesterday?' or 'What were our top selling items?'";
    }

    if (question.contains('yesterday') ||
        question.contains('revenue') ||
        question.contains('sales')) {
      return "I can provide business insights. Try asking: 'How did yesterday go?' or 'What was our total revenue yesterday?'";
    }

    if (question.contains('expiry') ||
        question.contains('expire') ||
        question.contains('fresh')) {
      return "I can check your perishable inventory. Try asking: 'Which items are close to expiry?' or 'Do we have any expired stock?'";
    }

    if (question.contains('spend') ||
        question.contains('expense') ||
        question.contains('cost')) {
      return "I can analyze your business expenses. Try asking: 'What are our total expenses this month?' or 'How much did we spend last month?'";
    }

    if (question.contains('stock') ||
        question.contains('inventory') ||
        question.contains('low')) {
      return "I can check your ingredient stock level. Try asking: 'What ingredients are running low?' or 'Which stock is low?'";
    }

    if (question.contains('waste') ||
        question.contains('loss') ||
        question.contains('wasted') ||
        question.contains('write off') ||
        question.contains('write-off')) {
      return "I can retrieve details on stock write-offs and waste loss. Try asking: 'how much did we waste yesterday?' or 'what is our total waste loss this month?'";
    }

    if (question.contains('profit') ||
        question.contains('margin') ||
        question.contains('cash flow') ||
        question.contains('financial') ||
        question.contains('balance sheet') ||
        question.contains('cogs') ||
        question.contains('labor cost')) {
      return "I can analyze your financial statements and profit & loss details. Try asking: 'what is our net profit this month?', 'what is our food cost percentage?', or 'show me our cash flow summary for last month.'";
    }

    return "I can help with menu questions, sales, inventory (low stock, expiry), expenses, waste entries, and financial statements. "
        "Try asking: 'What was best selling items yesterday?', 'Which items are close to expiry?', 'How much did we waste this month?', or 'What is our net margin this month?'";
  }

  // Response validation to catch any remaining hallucinations
  String _validateResponse(
      String aiResponse, Map<String, dynamic> providedData) {
    final response = aiResponse.toLowerCase();

    // Check if response mentions items from our provided data
    if (providedData['items'] is List) {
      final providedItems =
          List<Map<String, dynamic>>.from(providedData['items']);
      final providedNames = providedItems
          .map((item) => item['name'].toString().toLowerCase())
          .toSet();

      // Look for any food-related words not in our provided items
      final suspiciousWords = [
        'wrap',
        'sandwich',
        'pizza',
        'pasta',
        'noodle',
        'soup'
      ];
      for (final word in suspiciousWords) {
        if (response.contains(word) &&
            !providedNames.any((name) => name.contains(word))) {
          return "I can only provide information about items currently on our verified menu. "
              "Please ask about our available categories: Main Course, Appetizer, Beverage, or Dessert.";
        }
      }
    }

    return aiResponse; // Validation passed
  }

  // =========================================================================
  // TRENDING — Trend-First Pipeline v3
  // =========================================================================

  // -------------------------------------------------------------------------
  // Public entry point
  // -------------------------------------------------------------------------
  Future<List<TrendingSuggestion>> getTrendingFoodSuggestions(
      List<String> branchIds, {bool forceRefresh = false, bool bypassQuota = false}) async {
    // 1. Normalize branch IDs
    final normalizedIds = branchIds.toSet().toList()..sort();
    final cacheKey = 'trending_v3|trend_first|${normalizedIds.join(",")}';

    if (forceRefresh) {
      if (!bypassQuota) {
        final lastGen = await cacheService.getLastTrendingGenerationTime(cacheKey);
        if (lastGen != null && DateTime.now().difference(lastGen) < const Duration(days: 7)) {
          final remaining = const Duration(days: 7) - DateTime.now().difference(lastGen);
          final days = remaining.inDays;
          final hours = remaining.inHours % 24;
          final timeStr = days > 0 ? '$days days and $hours hrs' : '$hours hrs';
          trendingError = 'Weekly Limit Reached: New trends can only be generated once every 7 days (next available in $timeStr).';
          notifyListeners();
          return trendingSuggestions;
        }
      }
      _trendingLoadedForBranchKey = null;
      await cacheService.invalidate(cacheKey);
    } else {
      // 2. FAST in-memory guard — if we already have data for this branch scope
      //    and it hasn't expired, return immediately without any async work.
      if (_trendingLoadedForBranchKey == cacheKey &&
          trendingSuggestions.isNotEmpty &&
          !isTrendingLoading) {
        final expiry = trendingCacheExpiry;
        if (expiry == null || DateTime.now().isBefore(expiry)) {
          return trendingSuggestions;
        }
      }

      // 3. Check persistent SharedPreferences cache (cold start / after restart)
      final cacheEntry = await cacheService.getCacheWithExpiry(cacheKey);
      final cachedData = cacheEntry?['data'];
      final cachedExpiry = cacheEntry?['expiry'];

      if (cachedData is List && cachedData.isNotEmpty) {
        try {
          final parsed = cachedData
              .whereType<Map<String, dynamic>>()
              .map(TrendingSuggestion.fromJson)
              .toList();
          if (parsed.isNotEmpty) {
            trendingSuggestions = parsed;
            trendingCacheExpiry = cachedExpiry;
            _trendingLoadedForBranchKey = cacheKey; // Mark as loaded in memory
            isFromCache = true;
            trendingError = null;
            isTrendingLoading = false;
            notifyListeners();
            return trendingSuggestions;
          }
        } catch (_) {}
      }
    }

    // Cache miss - proceed with background load/loading state
    trendingError = null;
    isTrendingLoading = true;
    isFromCache = false;
    notifyListeners();

    try {
      if (kDebugMode) print('=== Trending v3 (trend-first) ===');

      // 3. PRE-LOAD ALL INVENTORY ONCE
      final allInventory = await _fetchNormalizedIngredients(normalizedIds);
      if (kDebugMode) {
        print('Trending: loaded ${allInventory.length} active ingredients');
      }

      // 4. Build compact prompt (no inventory list — saves ~500-1500 tokens)
      final prompt = _buildTrendPrompt();

      // 5. Call Gemini with tool-calling loop and variety temperature
      final tools = _getTrendingTools();
      final response = await geminiService.callGeminiWithTools(
        prompt: prompt,
        tools: tools,
        onFunctionCall: (name, params) => _handleIngredientFunctions(
            name, params, normalizedIds, allInventory),
        priority: GeminiPriority.low,
        temperature: 0.75,
      );

      if (kDebugMode) {
        print('Trending: response length=${response.length}');
      }

      // 6. Handle throttle
      if (response == 'THROTTLED') {
        isThrottled = true;
        trendingError = 'Service busy';
        if (kDebugMode) print('Trending: throttled');
        return trendingSuggestions;
      }

      if (response.trim().isEmpty) {
        trendingError = 'Empty response from AI.';
        return trendingSuggestions;
      }

      // 7. Parse structured JSON
      final parsed = _parseTrendingStructured(response);
      if (kDebugMode) print('Trending: parsed ${parsed.length} suggestions');

      // 8. Validate — run strict programmatic anti-hallucination and completeness checks
      final valid = _validateTrendingSuggestions(parsed, allInventory);

      if (valid.isEmpty) {
        trendingError =
            'No valid trending suggestions found. Please try again.';
        if (kDebugMode) {
          print('Trending: no valid suggestions after validation');
        }
        return trendingSuggestions;
      }

      // 9. Cache and publish
      trendingSuggestions = valid;
      trendingError = null;
      trendingCacheExpiry = DateTime.now().add(AICacheService.trendingTtl);
      _trendingLoadedForBranchKey = cacheKey; // Mark as loaded in memory
      await cacheService.setCache(cacheKey,
          valid.map((e) => e.toJson()).toList(), AICacheService.trendingTtl);
      await cacheService.setLastTrendingGenerationTime(cacheKey);

      return valid;
    } catch (e) {
      trendingError = 'Processing error: $e';
      if (kDebugMode) print('Trending error: $e');
      return trendingSuggestions;
    } finally {
      isTrendingLoading = false;
      notifyListeners();
    }
  }

  // -------------------------------------------------------------------------
  // Trend-first prompt — compact, no inventory list injected
  // -------------------------------------------------------------------------
  String _buildTrendPrompt() {
    final today = DateTime.now().toIso8601String().split('T')[0];
    final rotatingAngles = [
      'Modern Khaleeji fusion & street-food updates',
      'Seasonal refreshing beverages, craft mocktails & signature cooling desserts',
      'High-margin specialty grilled, smoked & savory main dish innovations',
      'Trending artisanal bakery, specialty coffee shop & premium cafe bites',
      'Healthy protein bowls, vibrant salads & modern Levantine twists',
      'Creative appetizer sharing plates & late-night dining sensations',
    ];
    final todayAngle = rotatingAngles[DateTime.now().microsecondsSinceEpoch % rotatingAngles.length];

    return '''
You are a Qatar culinary trend analyst for a restaurant management system.
Today: $today.
Focus Theme/Angle: "$todayAngle".

Task (3 steps):
1. Choose exactly 3 distinctive dishes currently trending or gaining exciting momentum in Qatar/GCC/Middle East RIGHT NOW that align with our focus theme.
   Rules:
   - Must be halal-only and realistic for a modern restaurant menu.
   - VARIETY AND CREATIVITY REQUIREMENT: Do NOT suggest repetitive/cliché defaults (like basic Karak Chai, standard Majboos, or basic Chicken Shawarma) unless introducing a unique, high-value culinary twist. Provide fresh, engaging, and highly marketable ideas every time.
2. For each dish write a practical recipe: ingredient list with realistic measurements + concise numbered steps.
3. Call check_recipe_ingredients ONCE with all 3 dishes batched (use dishName to group them).
   Then call search_similar_ingredients for any missing ingredients if needed.

CRITICAL ANTI-HALLUCINATION & RECIPE VALIDATION RULES:
1. REAL TRENDS ONLY: Every suggested dish MUST be an actual, documented food item with established demand across Qatar/GCC restaurants or food delivery platforms (Snoonu, Talabat). Do NOT invent fantasy food names or imaginary fusion combinations.
2. VERIFIED RECIPES ONLY: Recipe ingredients and measurements must be precisely what a professional kitchen uses for a standard yield (4-6 servings). Do NOT include vague measurements ("some", "a pinch") or fake/hallucinated ingredients.
3. CULINARY CONSISTENCY: The recipe steps must strictly correspond to the ingredients listed in `recipeIngredients`. Every ingredient in `recipeIngredients` must be used in `recipeSteps`.

Return ONLY a single JSON object with no text outside it:
{"suggestions":[{"name":"...","description":"...","whyTrending":"...","difficulty":"Easy|Medium|Hard","isHalalConfirmed":true,"marketingAngle":"...","recipeIngredients":[{"name":"...","measurement":"..."}],"availableIngredients":[{"recipeName":"...","matchedInventoryName":"...","measurement":"...","matchType":"exact|fuzzy","stock":0,"unit":"...","category":"...","matchedBranches":[]}],"missingIngredients":[{"name":"...","measurement":"..."}],"substituteIngredients":[{"missingIngredient":"...","substituteName":"...","reason":"...","category":"...","stock":0,"unit":"..."}],"recipeSteps":["Step 1...","Step 2..."]}]}
''';
  }

  // Strict programmatic anti-hallucination validation before caching
  List<TrendingSuggestion> _validateTrendingSuggestions(
      List<TrendingSuggestion> suggestions, List<_NormalizedIngredient> inventory) {
    final valid = <TrendingSuggestion>[];
    for (final s in suggestions) {
      if (s.name.trim().isEmpty || s.name.contains('...') || s.description.trim().isEmpty) continue;
      if (s.recipeIngredients.length < 2 || s.recipeSteps.length < 2) continue;

      bool hasInvalidIngredient = false;
      for (final ing in s.recipeIngredients) {
        if (ing.name.trim().isEmpty || ing.name.contains('...') || ing.measurement.trim().isEmpty) {
          hasInvalidIngredient = true;
          break;
        }
      }
      if (hasInvalidIngredient) continue;

      bool hasInvalidStep = false;
      for (final step in s.recipeSteps) {
        if (step.trim().length < 8 || step.contains('Step 1...') || step.contains('...')) {
          hasInvalidStep = true;
          break;
        }
      }
      if (hasInvalidStep) continue;

      valid.add(s);
    }
    return valid;
  }

  // -------------------------------------------------------------------------
  // Tool declarations — minimal descriptions to save tokens
  // -------------------------------------------------------------------------
  List<Tool> _getTrendingTools() {
    return [
      Tool(functionDeclarations: [
        // Tool 1: batch-check all 3 dishes in one call
        FunctionDeclaration(
          'check_recipe_ingredients',
          'Checks a list of recipe ingredients against current restaurant inventory. You must provide a list of dishes, each containing its specific ingredients.',
          Schema(
            SchemaType.object,
            properties: {
              'dishes': Schema(
                SchemaType.array,
                description: 'A list of dishes to check.',
                items: Schema(
                  SchemaType.object,
                  properties: {
                    'dishName': Schema(
                      SchemaType.string,
                      description: 'The name of the trending dish.',
                    ),
                    'ingredients': Schema(
                      SchemaType.array,
                      description:
                          'List of ingredients required for this dish.',
                      items: Schema(
                        SchemaType.object,
                        properties: {
                          'name': Schema(
                            SchemaType.string,
                            description: 'Name of the ingredient.',
                          ),
                          'measurement': Schema(
                            SchemaType.string,
                            description:
                                'Measurement (e.g., "500g", "2 pieces").',
                          ),
                        },
                        requiredProperties: ['name', 'measurement'],
                      ),
                    ),
                  },
                  requiredProperties: ['dishName', 'ingredients'],
                ),
              ),
            },
            requiredProperties: ['dishes'],
          ),
        ),
        // Tool 2: direct availability check
        FunctionDeclaration(
          'check_ingredient_availability',
          'Checks specific ingredients for real-time stock levels across all branches.',
          Schema(
            SchemaType.object,
            properties: {
              'ingredients': Schema(
                SchemaType.array,
                description: 'List of ingredient names to check.',
                items: Schema(SchemaType.string),
              ),
            },
            requiredProperties: ['ingredients'],
          ),
        ),
        // Tool 3: substitute search
        FunctionDeclaration(
          'search_similar_ingredients',
          'Searches the current inventory for stocked substitutes for an out-of-stock item.',
          Schema(
            SchemaType.object,
            properties: {
              'ingredient': Schema(
                SchemaType.string,
                description: 'The name of the missing ingredient.',
              ),
              'category': Schema(
                SchemaType.string,
                description:
                    'The category (e.g., "meat", "dairy") to narrow the search.',
                nullable: true,
              ),
            },
            requiredProperties: ['ingredient'],
          ),
        ),
      ]),
    ];
  }

  // -------------------------------------------------------------------------
  // Tool handler dispatcher — purely in-memory, no Firestore calls
  // -------------------------------------------------------------------------
  Future<Map<String, dynamic>> _handleIngredientFunctions(
    String functionName,
    Map<String, dynamic> parameters,
    List<String> branchIds,
    List<_NormalizedIngredient> inventory,
  ) async {
    if (kDebugMode) print('Trending tool call: $functionName');
    switch (functionName) {
      case 'check_recipe_ingredients':
        return _checkRecipeIngredients(parameters, branchIds, inventory);
      case 'check_ingredient_availability':
        return _checkIngredientAvailability(parameters, branchIds, inventory);
      case 'search_similar_ingredients':
        return _searchSimilarIngredients(parameters, branchIds, inventory);
      default:
        return {'error': 'Unknown function: $functionName'};
    }
  }

  // -------------------------------------------------------------------------
  // Tool: check_recipe_ingredients (batched — all 3 dishes at once)
  // -------------------------------------------------------------------------
  Map<String, dynamic> _checkRecipeIngredients(
    Map<String, dynamic> parameters,
    List<String> branchIds,
    List<_NormalizedIngredient> inventory,
  ) {
    final dishes = parameters['dishes'] as List? ?? [];
    final results = <Map<String, dynamic>>[];

    for (final dish in dishes) {
      if (dish is! Map) continue;
      final dishName = dish['dishName']?.toString() ?? '';
      final ingredients = dish['ingredients'] as List? ?? [];

      final available = <Map<String, dynamic>>[];
      final missing = <Map<String, dynamic>>[];
      final substitutes = <Map<String, dynamic>>[];

      for (final ing in ingredients) {
        if (ing is! Map) continue;
        final name = ing['name']?.toString() ?? '';
        final measurement = ing['measurement']?.toString() ?? '';
        if (name.isEmpty) continue;

        final match = _findBestIngredientMatch(name, inventory, branchIds);
        if (match != null) {
          final inv = match['ingredient'] as _NormalizedIngredient;
          final stock = _computeStockForBranches(inv, branchIds);
          final matchedBranches =
              branchIds.where((b) => (inv.branchStocks[b] ?? 0) > 0).toList();
          available.add({
            'recipeName': name,
            'matchedInventoryName': inv.name,
            'measurement': measurement,
            'matchType': match['matchType'],
            'stock': stock,
            'unit': inv.unit,
            'category': inv.category,
            'matchedBranches': matchedBranches,
            'usesBranchSpecificStock': inv.branchStocks.isNotEmpty,
            'usesGlobalStockFallback':
                inv.branchStocks.isEmpty && inv.fallbackCurrentStock != null,
          });
        } else {
          missing.add({'name': name, 'measurement': measurement});
          // Proactively find substitutes for missing ingredients
          final subs = _findSubstituteCandidates(name, inventory, branchIds);
          substitutes.addAll(subs);
        }
      }

      results.add({
        'dishName': dishName,
        'available': available,
        'missing': missing,
        'substitutes': substitutes,
        'summary': {
          'totalRecipeIngredients': ingredients.length,
          'availableCount': available.length,
          'missingCount': missing.length,
        },
      });
    }
    return {'results': results};
  }

  // -------------------------------------------------------------------------
  // Tool: check_ingredient_availability
  // -------------------------------------------------------------------------
  Map<String, dynamic> _checkIngredientAvailability(
    Map<String, dynamic> parameters,
    List<String> branchIds,
    List<_NormalizedIngredient> inventory,
  ) {
    final names = (parameters['ingredients'] as List? ?? [])
        .map((e) => e.toString())
        .toList();
    final results = <Map<String, dynamic>>[];

    for (final name in names) {
      final match = _findBestIngredientMatch(name, inventory, branchIds);
      if (match != null) {
        final inv = match['ingredient'] as _NormalizedIngredient;
        final stock = _computeStockForBranches(inv, branchIds);
        results.add({
          'requestedName': name,
          'found': true,
          'matchedInventoryName': inv.name,
          'matchType': match['matchType'],
          'stock': stock,
          'unit': inv.unit,
          'category': inv.category,
        });
      } else {
        results.add({'requestedName': name, 'found': false});
      }
    }
    return {'results': results};
  }

  // -------------------------------------------------------------------------
  // Tool: search_similar_ingredients
  // -------------------------------------------------------------------------
  Map<String, dynamic> _searchSimilarIngredients(
    Map<String, dynamic> parameters,
    List<String> branchIds,
    List<_NormalizedIngredient> inventory,
  ) {
    final ingredient = parameters['ingredient']?.toString() ?? '';
    final category = parameters['category']?.toString();
    final candidates = _findSubstituteCandidates(
        ingredient, inventory, branchIds,
        category: category);
    return {'candidates': candidates};
  }

  // -------------------------------------------------------------------------
  // Inventory fetch — single Firestore hit per trending run
  // -------------------------------------------------------------------------
  Future<List<_NormalizedIngredient>> _fetchNormalizedIngredients(
      List<String> branchIds) async {
    final db = FirebaseFirestore.instance;
    try {
      final snapshot =
          await db.collection(AppConstants.collectionIngredients).get();
      final results = <_NormalizedIngredient>[];

      for (final doc in snapshot.docs) {
        final data = doc.data();
        final isActive = data['isActive'] as bool? ?? true;
        if (!isActive) continue;

        // Collect branch IDs from all schema variants
        final bIds = <String>{
          ...List<String>.from(data['branchIds'] ?? []),
          ...List<String>.from(data['branchids'] ?? []),
          if (data['branchStocks'] is Map)
            ...(data['branchStocks'] as Map).keys.map((e) => e.toString()),
        }.toList();

        // Skip if no intersection with selected branches
        if (!bIds.any(branchIds.contains)) continue;

        // Parse branchStocks
        final rawStocks = data['branchStocks'];
        final branchStocks = rawStocks is Map
            ? rawStocks.map((k, v) =>
                MapEntry(k.toString(), (v as num?)?.toDouble() ?? 0.0))
            : <String, double>{};

        // Parse branchMinThresholds (support both field name variants)
        final rawThresholds =
            data['branchMinThresholds'] ?? data['branchStockThresholds'];
        final branchMinThresholds = rawThresholds is Map
            ? rawThresholds.map((k, v) =>
                MapEntry(k.toString(), (v as num?)?.toDouble() ?? 0.0))
            : <String, double>{};

        final name = (data['name'] ?? '').toString();
        if (name.isEmpty) continue;

        results.add(_NormalizedIngredient(
          id: doc.id,
          name: name,
          normalizedName: _normalizeIngredientName(name),
          category: (data['category'] ?? 'other').toString(),
          unit: (data['unit'] ?? 'pcs').toString(),
          costPerUnit: (data['costPerUnit'] as num?)?.toDouble() ?? 0.0,
          isActive: isActive,
          branchIds: bIds,
          branchStocks: Map<String, double>.from(branchStocks),
          branchMinThresholds: Map<String, double>.from(branchMinThresholds),
          fallbackCurrentStock: (data['currentStock'] as num?)?.toDouble(),
          fallbackLowStockThreshold:
              (data['lowStockThreshold'] as num?)?.toDouble(),
        ));
      }
      return results;
    } catch (e) {
      if (kDebugMode) print('_fetchNormalizedIngredients error: $e');
      return [];
    }
  }

  // -------------------------------------------------------------------------
  // Inventory computation helpers
  // -------------------------------------------------------------------------

  /// Stock precedence: branchStocks sum → fallback currentStock → 0
  double _computeStockForBranches(
      _NormalizedIngredient ing, List<String> branchIds) {
    double total = 0.0;
    bool anyBranchPresent = false;
    for (final b in branchIds) {
      if (ing.branchStocks.containsKey(b)) {
        total += ing.branchStocks[b]!;
        anyBranchPresent = true;
      }
    }
    return anyBranchPresent ? total : (ing.fallbackCurrentStock ?? 0.0);
  }

  bool _matchesBranch(_NormalizedIngredient ing, List<String> branchIds) {
    return ing.branchIds.any(branchIds.contains);
  }

  /// Normalize: lowercase, trim, collapse spaces, strip punctuation
  String _normalizeIngredientName(String value) {
    return value
        .toLowerCase()
        .trim()
        .replaceAll(RegExp(r'[^\w\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Levenshtein-based string similarity [0.0 – 1.0]
  double _calculateSimilarity(String a, String b) {
    if (a == b) return 1.0;
    if (a.isEmpty || b.isEmpty) return 0.0;
    final maxLen = math.max(a.length, b.length);
    return 1.0 - _levenshteinDistance(a, b) / maxLen;
  }

  int _levenshteinDistance(String a, String b) {
    final m = a.length, n = b.length;
    final v0 = List<int>.generate(n + 1, (i) => i);
    final v1 = List<int>.filled(n + 1, 0);
    for (int i = 0; i < m; i++) {
      v1[0] = i + 1;
      for (int j = 0; j < n; j++) {
        final cost = a[i] == b[j] ? 0 : 1;
        v1[j + 1] = math.min(math.min(v1[j] + 1, v0[j + 1] + 1), v0[j] + cost);
      }
      for (int j = 0; j <= n; j++) {
        v0[j] = v1[j];
      }
    }
    return v1[n];
  }

  // Similarity thresholds (tune after live testing)
  static const double _exactThreshold = 0.85;
  static const double _fuzzyThreshold = 0.55;

  /// Find the best inventory match for a recipe ingredient name.
  /// Returns null | {ingredient, matchType: 'exact'|'fuzzy', score}
  Map<String, dynamic>? _findBestIngredientMatch(
    String recipeIngredient,
    List<_NormalizedIngredient> inventory,
    List<String> branchIds,
  ) {
    final normalized = _normalizeIngredientName(recipeIngredient);
    Map<String, dynamic>? best;
    double bestScore = 0.0;

    for (final inv in inventory) {
      if (!_matchesBranch(inv, branchIds)) continue;
      if (_computeStockForBranches(inv, branchIds) <= 0) continue;

      double score;
      // Fast-path: exact or contains match
      if (inv.normalizedName == normalized ||
          inv.normalizedName.contains(normalized) ||
          normalized.contains(inv.normalizedName)) {
        score = 1.0;
      } else {
        score = _calculateSimilarity(normalized, inv.normalizedName);
        // Word-level similarity for multi-word ingredient names
        final ingWords = normalized.split(' ');
        final invWords = inv.normalizedName.split(' ');
        for (final iw in ingWords) {
          if (iw.length < 3) continue;
          for (final vw in invWords) {
            final ws = _calculateSimilarity(iw, vw);
            if (ws > score) score = ws;
          }
        }
      }

      if (score >= _exactThreshold && score > bestScore) {
        bestScore = score;
        best = {'ingredient': inv, 'matchType': 'exact', 'score': score};
      } else if (score >= _fuzzyThreshold && score > bestScore) {
        bestScore = score;
        best = {'ingredient': inv, 'matchType': 'fuzzy', 'score': score};
      }
    }
    return best;
  }

  /// Return up to 5 substitute candidates (same category preferred).
  List<Map<String, dynamic>> _findSubstituteCandidates(
    String recipeIngredient,
    List<_NormalizedIngredient> inventory,
    List<String> branchIds, {
    String? category,
  }) {
    final normalized = _normalizeIngredientName(recipeIngredient);
    final scored = <Map<String, dynamic>>[];

    for (final inv in inventory) {
      if (!_matchesBranch(inv, branchIds)) continue;
      if (_computeStockForBranches(inv, branchIds) <= 0) continue;

      final score = _calculateSimilarity(normalized, inv.normalizedName);
      final categoryBonus = (category != null &&
              inv.category.toLowerCase() == category.toLowerCase())
          ? 0.1
          : 0.0;
      scored.add({'ingredient': inv, 'score': score + categoryBonus});
    }

    scored
        .sort((a, b) => (b['score'] as double).compareTo(a['score'] as double));

    return scored.take(5).map((e) {
      final inv = e['ingredient'] as _NormalizedIngredient;
      return {
        'missingIngredient': recipeIngredient,
        'substituteName': inv.name,
        'category': inv.category,
        'stock': _computeStockForBranches(inv, branchIds),
        'unit': inv.unit,
        'reason': 'Closest available ${inv.category} ingredient',
        'matchType': 'substitute',
      };
    }).toList();
  }

  // -------------------------------------------------------------------------
  // Structured JSON parser for Gemini final output
  // -------------------------------------------------------------------------
  List<TrendingSuggestion> _parseTrendingStructured(String response) {
    try {
      var s = response.trim();
      // Strip markdown fences if present
      s = s
          .replaceAll(RegExp(r'```(?:json)?', caseSensitive: false), '')
          .replaceAll('```', '')
          .trim();
      // Find outermost JSON object
      final start = s.indexOf('{');
      final end = s.lastIndexOf('}');
      if (start == -1 || end == -1 || end <= start) return [];
      s = s.substring(start, end + 1);

      final decoded = jsonDecode(s) as Map<String, dynamic>;
      final suggestions = decoded['suggestions'] as List? ?? [];
      return suggestions
          .whereType<Map<String, dynamic>>()
          .map(TrendingSuggestion.fromJson)
          .toList();
    } catch (e) {
      if (kDebugMode) print('_parseTrendingStructured error: $e');
      return [];
    }
  }

  Future<List<AnomalyAlert>> detectAnomalies(List<String> branchIds) async {
    await fetchUnifiedDailyInsights(branchIds);
    return anomalyAlerts;
  }

  /// Retrieves the persisted chat history, automatically invalidating it if it is from a prior calendar day.
  Future<List<ChatMessage>> getChatHistory() async {
    const key = 'qore_chat_history';
    final cached = await cacheService.getCache(key);
    if (cached is Map<String, dynamic>) {
      final dateStr = cached['date']?.toString();
      final today = DateTime.now().toIso8601String().split('T')[0];
      if (dateStr == today) {
        final List<dynamic> list = cached['messages'] ?? [];
        return list.map((m) {
          final map = Map<String, dynamic>.from(m);
          return ChatMessage(
            text: map['text'] ?? '',
            role: map['role'] ?? 'ai',
            timestamp: map['timestamp'] != null
                ? DateTime.parse(map['timestamp'])
                : DateTime.now(),
          );
        }).toList();
      } else {
        // Different day, clear the cache
        await cacheService.invalidate(key);
      }
    }
    return [];
  }

  /// Persists the list of chat messages for the current calendar day.
  Future<void> saveChatHistory(List<ChatMessage> messages) async {
    const key = 'qore_chat_history';
    final today = DateTime.now().toIso8601String().split('T')[0];
    final list = messages
        .where((m) => !m.isLoading)
        .map((m) => {
              'text': m.text,
              'role': m.role,
              'timestamp': m.timestamp.toIso8601String(),
            })
        .toList();

    await cacheService.setCache(
      key,
      {'date': today, 'messages': list},
      const Duration(hours: 24),
    );
  }
}
