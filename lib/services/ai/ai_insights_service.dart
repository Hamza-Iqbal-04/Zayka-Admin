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
import '../inventory/inventory_branch_query_helper.dart';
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
  DateTime? trendingLastUpdated;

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

      final scopeInstruction = normalizedBranchIds.length > 1
          ? " covering all branches"
          : "";

      final prompt = '''
Persona: Calm, professional restaurant operations manager in Qatar.
Today: ${DateTime.now().toIso8601String().split('T')[0]}.
Scope: $scopeDescription.
Data: Orders: ${yesterday['orders']}, Revenue: ${yesterday['revenue']} QAR, Top: ${yesterday['topItems']}.
Health: Trend ${health['revenueChangePercent'].toStringAsFixed(1)}% vs 7-day avg. Outliers: ${health['outliers']}.

Output format:
Return exactly two markdown sections. Put only real content under each heading; never repeat instructions or template words.

### Briefing
<plain-sentence summary of yesterday in under 45 words$scopeInstruction, no bullets or headings>

### Alerts
<one line per real outlier/issue using: category | critical or warning or low | short title | concise detail | concrete action — or write None if no issues>

Rules:
- Tone must be direct, neutral, and useful
- Avoid hype, cheerleading, and overly happy phrasing
- Do not include square brackets, angle brackets, or placeholder text in any field
- Do not output the example header or literal words like "Type", "Severity", "Title", "Description", or "Action"
- Do not include headings inside the alert lines
- No "Day X"
''';

      final aiResponse =
          await geminiService.callGemini(prompt, priority: GeminiPriority.high);

      if (aiResponse == "THROTTLED") {
        isThrottled = true;
        if (briefingText == null) {
          briefingError = geminiService.lastErrorMessage ??
              "Service is throttled. Please try again later.";
        }
      } else if (aiResponse.isNotEmpty) {
        await cacheService.setBriefing(
            cacheKeyBase, "unified_$today", aiResponse);
        _parseAndApplyUnifiedResponse(aiResponse);
        briefingError = null;
      } else {
        if (briefingText == null) {
          briefingError = geminiService.lastErrorMessage ??
              "Failed to load briefing insights.";
        }
      }
    } catch (e) {
      briefingError = e.toString();
    } finally {
      if (briefingError == null) {
        briefingLastUpdated = DateTime.now();
        _briefingLoadedForBranchKey = cacheKeyBase;
      }
      isBriefingLoading = false;
      isAnomalyLoading = false;
      Future.microtask(() => notifyListeners());
    }
  }

  void _parseAndApplyUnifiedResponse(String response) {
    try {
      String? parsedBriefing;
      final List<AnomalyAlert> parsedAlerts = [];

      // Split on markdown heading markers (`### Briefing`, `### Briefing:`, `**Briefing:**`, etc.)
      final normalized = response.replaceAll('\r\n', '\n').trim();
      final sectionRegex = RegExp(
        r'(?:^|\n)\s*(?:#{1,6}\s*|\*{2}\s*)(briefing|alerts)\s*:?\s*(?:\*{2})?\s*:?',
        caseSensitive: false,
      );
      final matches = sectionRegex.allMatches(normalized).toList();

      if (matches.isNotEmpty) {
        for (var i = 0; i < matches.length; i++) {
          final m = matches[i];
          final sectionName = (m.group(1) ?? '').toLowerCase();
          final contentStart = m.end;
          final contentEnd =
              (i + 1 < matches.length) ? matches[i + 1].start : normalized.length;
          final sectionBody =
              normalized.substring(contentStart, contentEnd).trim();

          if (sectionName == 'briefing') {
            parsedBriefing = _cleanBriefingText(sectionBody);
          } else if (sectionName == 'alerts') {
            parsedAlerts.addAll(_parseAlertLines(sectionBody));
          }
        }
      } else {
        // Fallback: strip any stray inline heading/alert pipe lines so raw formatting never leaks.
        final alertStart = normalized.indexOf(
          RegExp(r'(?:^|\n)\s*-\s*[^|\n]+\|[^|\n]+\|'),
        );
        final summaryPart =
            alertStart >= 0 ? normalized.substring(0, alertStart) : normalized;
        parsedBriefing = _cleanBriefingText(summaryPart);
        if (alertStart >= 0) {
          parsedAlerts
              .addAll(_parseAlertLines(normalized.substring(alertStart)));
        }
      }

      if (parsedBriefing != null && parsedBriefing.isNotEmpty) {
        briefingText = parsedBriefing;
      }
      anomalyAlerts = parsedAlerts;
    } catch (e) {
      debugPrint("Error parsing unified response: $e");
    }
  }

  @visibleForTesting
  void parseUnifiedResponseForTesting(String response) =>
      _parseAndApplyUnifiedResponse(response);

  @visibleForTesting
  static String cleanBriefingTextForTesting(String raw) =>
      _cleanBriefingText(raw);

  @visibleForTesting
  static List<AnomalyAlert> parseAlertLinesForTesting(String alertsText) =>
      _parseAlertLines(alertsText);

  static final List<RegExp> _leakedPromptPatterns = [
    RegExp(
      r'a concise operational summary of yesterday[^.]*\.',
      caseSensitive: false,
    ),
    RegExp(
      r'write plain sentences only(?:\s*\([^)]*\))?\.?',
      caseSensitive: false,
    ),
    RegExp(
      r'no markdown headings or bullet points(?:\s+inside this section)?\.?',
      caseSensitive: false,
    ),
    RegExp(
      r'list detected outliers or critical issues\.?\s*(?:format each line exactly as:?)?',
      caseSensitive: false,
    ),
    RegExp(
      r'format each line exactly as:?',
      caseSensitive: false,
    ),
    RegExp(
      r'^task:\s*write two sections\.?\s*',
      caseSensitive: false,
    ),
    RegExp(
      r'^persona:[^\n]*',
      caseSensitive: false,
      multiLine: true,
    ),
    RegExp(
      r'^summary:\s*',
      caseSensitive: false,
    ),
  ];

  static const Set<String> _placeholderFieldValues = {
    'type',
    'severity',
    'title',
    'short title',
    'description',
    'concise detail',
    'action',
    'concrete action',
    'suggested action',
    'category',
    'issue',
    'placeholder',
    'none',
    'n/a',
    'na',
    'null',
    '-',
  };

  static String _cleanBriefingText(String raw) {
    final cleanedLines = raw
        .split('\n')
        .map((line) => line.trim())
        .where((line) =>
            line.isNotEmpty &&
            !RegExp(r'^(?:#+\s*)?(briefing|alerts)\s*:?$',
                    caseSensitive: false)
                .hasMatch(line) &&
            !RegExp(r'^-\s*[^|]+\|[^|]+\|').hasMatch(line))
        .map((line) => line
            .replaceAll(RegExp(r'^\*{1,2}|\*{1,2}$'), '')
            .replaceAll('**', '')
            .trim())
        .toList();

    var joined = cleanedLines.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();

    // Strip any prompt instructions that Gemini echoed verbatim (including cached responses).
    for (final pattern in _leakedPromptPatterns) {
      joined = joined.replaceAll(pattern, ' ');
    }

    joined = joined
        .replaceAll(RegExp(r'^[\s:;,\-–—.]+'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return joined;
  }

  static bool _isPlaceholderField(String value) {
    final normalized = value
        .toLowerCase()
        .replaceAll(RegExp(r'^[<\[\(\s]+|[>\]\)\s:.,]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return normalized.isEmpty ||
        RegExp(r'^[-–—]+$').hasMatch(normalized) ||
        _placeholderFieldValues.contains(normalized);
  }

  static List<AnomalyAlert> _parseAlertLines(String alertsText) {
    final lines = alertsText
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.contains('|'))
        .toList();

    final parsed = <AnomalyAlert>[];
    for (final line in lines) {
      final content = line.replaceFirst(RegExp(r'^[-*•]\s*'), '').trim();
      final segments =
          content.split('|').map((s) => _cleanAiField(s.trim())).toList();
      if (segments.length < 4) continue;

      final type = segments[0];
      final severity = segments[1];
      final title = segments[2];
      final description = segments[3];
      final rawAction = segments.length > 4 ? segments[4] : '';

      // Drop echoed template header lines such as "Type | Severity | Title | Description | Action".
      if (_isPlaceholderField(type) ||
          _isPlaceholderField(severity) ||
          _isPlaceholderField(title) ||
          _isPlaceholderField(description)) {
        continue;
      }

      final suggestedAction =
          _isPlaceholderField(rawAction) ? 'Monitor closely' : rawAction;

      parsed.add(AnomalyAlert(
        type: type.toLowerCase(),
        severity: severity.toLowerCase(),
        title: title,
        description: description,
        suggestedAction: suggestedAction,
        detectedAt: DateTime.now(),
        isResolved: false,
      ));
    }
    return parsed;
  }

  static String _cleanAiField(String value) {
    return value
        .replaceAll(RegExp(r'^[\[<*]+|[\]>*]+$'), '')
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

  Map<String, dynamic> _parseDateRange(String? targetDateStr) {
    final now = DateTime.now();
    DateTime startDate;
    DateTime endDate;
    String label;

    if (targetDateStr == 'yesterday') {
      final yesterday = now.subtract(const Duration(days: 1));
      startDate = DateTime(yesterday.year, yesterday.month, yesterday.day, 0, 0, 0);
      endDate = DateTime(yesterday.year, yesterday.month, yesterday.day, 23, 59, 59);
      label = 'Yesterday (${yesterday.day} ${_monthName(yesterday.month)})';
    } else if (targetDateStr == 'today') {
      startDate = DateTime(now.year, now.month, now.day, 0, 0, 0);
      endDate = DateTime(now.year, now.month, now.day, 23, 59, 59);
      label = 'Today (${now.day} ${_monthName(now.month)})';
    } else if (targetDateStr == 'this_week' || targetDateStr == 'week') {
      final weekday = now.weekday; // 1 = Mon, 7 = Sun
      final daysSinceSunday = weekday % 7; // GCC week starts Sunday
      final weekStart = now.subtract(Duration(days: daysSinceSunday));
      startDate = DateTime(weekStart.year, weekStart.month, weekStart.day, 0, 0, 0);
      endDate = now;
      label = 'This Week (${startDate.day} ${_monthName(startDate.month)} - Today)';
    } else if (targetDateStr == 'last_week') {
      final weekday = now.weekday;
      final daysSinceSunday = weekday % 7;
      final thisWeekStart = now.subtract(Duration(days: daysSinceSunday));
      final lastWeekStart = thisWeekStart.subtract(const Duration(days: 7));
      final lastWeekEnd = thisWeekStart.subtract(const Duration(seconds: 1));
      startDate = DateTime(lastWeekStart.year, lastWeekStart.month, lastWeekStart.day, 0, 0, 0);
      endDate = lastWeekEnd;
      label = 'Last Week (${startDate.day} ${_monthName(startDate.month)} - ${endDate.day} ${_monthName(endDate.month)})';
    } else if (targetDateStr == 'last_7_days' || targetDateStr == 'past_7_days') {
      final past = now.subtract(const Duration(days: 7));
      startDate = DateTime(past.year, past.month, past.day, 0, 0, 0);
      endDate = now;
      label = 'Last 7 Days';
    } else if (targetDateStr == 'last_30_days' || targetDateStr == 'past_30_days') {
      final past = now.subtract(const Duration(days: 30));
      startDate = DateTime(past.year, past.month, past.day, 0, 0, 0);
      endDate = now;
      label = 'Last 30 Days';
    } else if (targetDateStr == 'last_month') {
      int year = now.year;
      int month = now.month - 1;
      if (month == 0) {
        month = 12;
        year = year - 1;
      }
      startDate = DateTime(year, month, 1, 0, 0, 0);
      final lastDay = DateTime(now.year, now.month, 0);
      endDate = DateTime(lastDay.year, lastDay.month, lastDay.day, 23, 59, 59);
      label = 'Last Month (${_monthName(month)} $year)';
    } else if (targetDateStr == 'this_year' || targetDateStr == 'year_to_date') {
      startDate = DateTime(now.year, 1, 1, 0, 0, 0);
      endDate = now;
      label = 'Year to Date (${now.year})';
    } else if (targetDateStr != null &&
        targetDateStr != 'null' &&
        RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(targetDateStr)) {
      try {
        final parsed = DateTime.parse(targetDateStr);
        startDate = DateTime(parsed.year, parsed.month, parsed.day, 0, 0, 0);
        endDate = DateTime(parsed.year, parsed.month, parsed.day, 23, 59, 59);
        label = '${parsed.day} ${_monthName(parsed.month)} ${parsed.year}';
      } catch (_) {
        startDate = DateTime(now.year, now.month, 1, 0, 0, 0);
        endDate = now;
        label = 'This Month (${_monthName(now.month)} ${now.year})';
      }
    } else {
      // Default: This Month
      startDate = DateTime(now.year, now.month, 1, 0, 0, 0);
      endDate = now;
      label = 'This Month (${_monthName(now.month)} ${now.year})';
    }

    return {'start': startDate, 'end': endDate, 'label': label};
  }

  // Classification method with complete executive intent taxonomy
  Future<Map<String, dynamic>> classifyBusinessQuestion(String question) async {
    final now = DateTime.now();
    final prompt = '''
Classify this restaurant business question into the most accurate executive intent.
Current Date: ${now.toString().split(' ')[0]}
Today is: ${now.weekday == 7 ? 'Sunday' : now.weekday == 1 ? 'Monday' : now.weekday == 2 ? 'Tuesday' : now.weekday == 3 ? 'Wednesday' : now.weekday == 4 ? 'Thursday' : now.weekday == 5 ? 'Friday' : 'Saturday'}

Return ONLY valid JSON without markdown.

Question: "$question"

Return exactly this JSON format:
{
  "intent": "revenue_analysis|menu_query|menu_performance|channel_analysis|branch_comparison|expiry_query|inventory_query|expense_query|waste_query|financial_report_query|leakage_detective|menu_engineering|live_operations|aggregator_comparison|combo_simulator|labor_efficiency|executive_summary|unknown",
  "search_name": null,
  "category": "extract category or null",
  "sort_by": "price|popularity|null",
  "sort_order": "lowest|highest|null",
  "target_date": "YYYY-MM-DD or 'today' or 'yesterday' or 'this_week' or 'last_week' or 'last_7_days' or 'last_30_days' or 'this_month' or 'last_month' or 'this_year'"
}

Classification Rules & Examples:
- "how much did we earn this month" / "revenue this month" / "how much did we make" → intent="revenue_analysis", target_date="this_month"
- "how much did we earn this week" / "weekly sales" / "revenue this week" → intent="revenue_analysis", target_date="this_week"
- "sales last week" / "how did we do last week" → intent="revenue_analysis", target_date="last_week"
- "how did yesterday go" / "revenue yesterday" → intent="revenue_analysis", target_date="yesterday"
- "sales today" / "how much did we make today" → intent="revenue_analysis", target_date="today"
- "average order value" / "aov" / "average ticket size" → intent="revenue_analysis", target_date="this_month"
- "what are our top selling items" / "best sellers this month" / "what dishes sell most" → intent="menu_performance", target_date="this_month"
- "which dishes are barely selling" / "worst selling items" / "dead weight items" → intent="menu_performance", target_date="this_month"
- "how much on talabat vs dine in" / "delivery breakdown" / "channel sales" → intent="channel_analysis", target_date="this_month"
- "which branch is performing best" / "compare branches" / "west bay vs al sadd" → intent="branch_comparison", target_date="this_month"
- "cheapest starter" / "most expensive dessert" / "do we have vegan options" → intent="menu_query"
- "which items are close to expiry" / "expired stock" → intent="expiry_query"
- "what is low in stock" / "show stock levels" → intent="inventory_query"
- "total expenses this month" / "how much did we spend on produce" → intent="expense_query", target_date="this_month"
- "how much did we waste this month" / "waste loss yesterday" → intent="waste_query"
- "what is our net profit this month" / "food cost percentage" / "gross margin" / "cash flow" → intent="financial_report_query", target_date="this_month"
- "give me a business update" / "how is the restaurant doing" / "executive briefing" → intent="executive_summary", target_date="this_month"
- "why is food cost high" / "are we losing meat" / "theft" → intent="leakage_detective"
- "which items are stars and dogs" / "boston matrix" → intent="menu_engineering"
- "what is happening on the floor right now" / "kitchen delay" → intent="live_operations"
- If totally unrecognizable → intent="unknown"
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

  // =========================================================================
  // ASK QORE — Natural Business Intelligence Chat
  // =========================================================================

  Future<String> answerBusinessQuestion(
      String question, List<String> branchIds) async {
    if (branchIds.isEmpty) return "Please select a branch first.";

    // Check Cache — skip cache for time-sensitive period queries
    final dateStr = question.toLowerCase();
    final isTimeSensitive = dateStr.contains('today') || dateStr.contains('right now') || dateStr.contains('live');
    if (!isTimeSensitive) {
      final cached = await cacheService.getChatResponse(question);
      if (cached != null) return cached;
    }

    try {
      // Step 1: Classify intent (uses gemini-2.5-flash-lite, lightweight)
      final classification = await classifyBusinessQuestion(question);
      final intent = classification['intent']?.toString() ?? 'unknown';

      if (classification['throttled'] == true) {
        return "System is currently busy. Please try again in a moment.";
      }
      if (intent == 'unknown') {
        return await _generateExecutiveFallback(question, branchIds);
      }

      // Step 2: Fetch targeted data from Firestore
      Map<String, dynamic> relevantData = {};

      if (intent == 'menu_query') {
        relevantData = await dataFetcher.fetchTargetedMenuData(classification, branchIds);
        if (relevantData['error'] != null ||
            (relevantData['items'] as List?)?.isEmpty == true) {
          return "We don't currently offer that item or category on our menu. You can ask about Main Course, Appetizer, Beverage, or Dessert items.";
        }
      } else if (intent == 'revenue_analysis' ||
                 intent == 'menu_performance' ||
                 intent == 'channel_analysis' ||
                 intent == 'branch_comparison') {
        final targetDateStr = classification['target_date']?.toString();
        final range = _parseDateRange(targetDateStr);
        final analytics = await dataFetcher.fetchPeriodSalesAnalytics(
          branchIds,
          startDate: range['start'] as DateTime,
          endDate: range['end'] as DateTime,
        );

        relevantData = {
          'period': range['label'],
          'totalRevenue': 'QAR ${analytics['totalRevenue'] ?? '0.00'}',
          'totalOrders': analytics['totalOrders'] ?? 0,
          'cancelledOrders': analytics['totalCancelled'] ?? 0,
          'averageOrderValue': 'QAR ${analytics['averageOrderValue'] ?? '0.00'}',
          'topSellingDishes': analytics['topItems'] ?? [],
          'slowestSellingDishes': analytics['slowestItems'] ?? [],
          'salesByChannel': analytics['channelBreakdown'] ?? {},
          'salesByBranch': analytics['branchBreakdown'] ?? {},
          'bestRevenueDay': analytics['bestDay'],
          'peakHours': analytics['peakHours'] != null
              ? (analytics['peakHours'] as List).take(3).map((e) => "${e.key} (${e.value} orders)").toList()
              : [],
        };
      } else if (intent == 'executive_summary') {
        final range = _parseDateRange('this_month');
        final monthAnalytics = await dataFetcher.fetchPeriodSalesAnalytics(
          branchIds,
          startDate: range['start'] as DateTime,
          endDate: range['end'] as DateTime,
        );
        final yesterdayStats = await dataFetcher.fetchOrderSummary(branchIds);
        final lowStock = await dataFetcher.fetchLowStockIngredients(branchIds);

        relevantData = {
          'currentPeriod': range['label'],
          'monthToDateRevenue': 'QAR ${monthAnalytics['totalRevenue'] ?? '0.00'}',
          'monthToDateOrders': monthAnalytics['totalOrders'] ?? 0,
          'averageTicketSize': 'QAR ${monthAnalytics['averageOrderValue'] ?? '0.00'}',
          'yesterdayRevenue': 'QAR ${yesterdayStats['revenue'] ?? '0.00'}',
          'yesterdayOrders': yesterdayStats['orders'] ?? 0,
          'topSellingDishes': monthAnalytics['topItems'] ?? [],
          'lowStockCount': lowStock.length,
          'channels': monthAnalytics['channelBreakdown'] ?? {},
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
You are a knowledgeable restaurant assistant. Answer the question using ONLY the verified menu data below.

Question: "$question"

Menu Data:
${_formatDataForPrompt(relevantData)}

Rules:
- Only reference items from the data above.
- Always show prices with "QAR" prefix.
- If asked for cheapest/most expensive, highlight that item and its price.
- Keep response under 2 sentences. Be direct.
''';
      } else if (intent == 'revenue_analysis') {
        prompt = '''
You are a sharp, executive-level restaurant business analyst for a restaurant in Qatar. Give an insightful, professional analysis of the sales data below.

Question: "$question"

Sales & Operations Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Lead directly with the key number the user asked for (Total Revenue, Orders, or Average Order Value with "QAR" prefix).
- Highlight key drivers (e.g. top selling dishes, sales channel mix, or best revenue day).
- If Average Order Value or peak hours are relevant to the question, highlight them.
- Tone: confident, direct, data-driven executive. 3-4 sentences max.
''';
      } else if (intent == 'menu_performance') {
        prompt = '''
You are a restaurant menu strategist. Answer the user's question about item popularity, best sellers, or slowest sellers using the verified sales data below.

Question: "$question"

Sales & Menu Performance Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- If asked for best sellers / top selling items, rank the top dishes with quantities sold and revenue generated.
- If asked for slowest items / dead weight, highlight the least ordered items and suggest a course of action.
- Mention the period covered by the data clearly.
- Tone: decisive, commercial, executive. 3-4 sentences max.
''';
      } else if (intent == 'channel_analysis') {
        prompt = '''
You are a restaurant revenue operations specialist in Qatar. Analyze order channels (Dine-in, Takeaway, Delivery platforms like Talabat, Snoonu, etc.) using the data below.

Question: "$question"

Channel Breakdown Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Break down orders and revenue by channel clearly.
- Mention which channel generates the highest revenue and largest order volume.
- Offer 1 quick operational insight regarding channel balance or delivery margin protection.
- Tone: crisp, analytical, executive. 3-4 sentences max.
''';
      } else if (intent == 'branch_comparison') {
        prompt = '''
You are a multi-unit restaurant executive director. Compare branch performance using the verified data below.

Question: "$question"

Branch Performance Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Rank and compare the branches by total revenue and order volume.
- Point out any standout performer or branch needing operational support.
- Tone: high-level, strategic, executive director persona. 3-4 sentences max.
''';
      } else if (intent == 'executive_summary') {
        prompt = '''
You are the General Manager / Chief Operating Officer of this restaurant in Qatar. Provide a concise, high-level business briefing using the verified data below.

Question: "$question"

Business Overview Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Structure your answer in 3 crisp executive bullet points:
  1. Financial Pace: Current period revenue, order volume, and AOV.
  2. Operational Drivers: Top performing dishes and sales channel health.
  3. Action Item: One immediate management recommendation (e.g. inventory restock, marketing push, or margin control).
- Tone: authoritative, calm, executive.
''';
      } else if (intent == 'expiry_query') {
        prompt = '''
You are a vigilant restaurant kitchen manager. Give a sharp, prioritized report on stock expiry.

Question: "$question"

Expiry Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- List expired items first (flag them urgently), then near-expiry items with days remaining.
- If nothing is expired or expiring, confirm confidently that stock is fresh.
- Add one brief action if items are at risk (e.g. "Use the X kg of chicken today").
- Only use data above. 3 sentences max.
''';
      } else if (intent == 'inventory_query') {
        prompt = '''
You are a sharp restaurant operations manager. Give a focused, actionable stock status report.

Question: "$question"

Inventory Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Call out out-of-stock items first (most urgent), then items below minimum threshold.
- Include current levels so the manager can act immediately.
- If all stock is healthy, confirm it confidently.
- Only use data above. 3 sentences max.
''';
      } else if (intent == 'expense_query') {
        prompt = '''
You are a meticulous restaurant CFO. Give a clear, professional expense breakdown.

Question: "$question"

Expense Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Lead with the total figure and period.
- If a specific category was asked about, highlight it. If it has no entries, say so clearly.
- Surface the largest expense category as a quick observation.
- Only use data above. 3 sentences max.
''';
      } else if (intent == 'waste_query') {
        prompt = '''
You are an operations-focused restaurant manager tackling food waste. Give an insightful waste analysis.

Question: "$question"

Waste Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- State the total financial loss and number of entries upfront.
- Name the top 1-2 most costly waste items.
- Add one brief, actionable observation (e.g. "reducing X waste by 50% would save QAR Y per month").
- Only use data above. 3-4 sentences max.
''';
      } else if (intent == 'financial_report_query') {
        prompt = '''
You are an elite restaurant CFO delivering a board-level financial summary in Qatar. Be insightful, not just descriptive.

Question: "$question"

Financial Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Lead with the single most relevant metric for the question (net profit, revenue, food cost %, etc.).
- Provide context: is the margin healthy for a QSR/restaurant in Qatar? (Healthy net margin: 10-20%, healthy food cost: 25-35%).
- If net margin or food cost is out of range, flag it and name the likely driver from the data.
- Keep it under 4 sentences. Confident, executive tone.
''';
      } else if (intent == 'leakage_detective') {
        prompt = '''
You are a restaurant COO and loss-prevention specialist. Deliver a sharp AvT variance diagnostic.

Question: "$question"

Diagnostic Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Rank the top 1-3 items by unexplained loss (highest lossQty first).
- For each, state the ingredient name, quantity lost, and loss percentage.
- Give one concrete investigation action (e.g. check portioning, run a spot count, review waste logs).
- Professional, COO-level tone. 4 sentences max.
''';
      } else if (intent == 'menu_engineering') {
        prompt = '''
You are a strategic restaurant menu engineer. Deliver a Boston Matrix analysis that drives action.

Question: "$question"

Menu Matrix Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Name the top 2 Stars and explain why they matter (high volume + high margin = promote heavily).
- Name the top 1-2 Dogs and suggest a concrete action (reprice, rework, or remove).
- Identify any Puzzles worth investing in to convert to Stars.
- Strategic, direct tone. 4 sentences max.
''';
      } else if (intent == 'live_operations') {
        prompt = '''
You are a real-time restaurant floor manager. Give a fast, situational KDS and floor status update.

Question: "$question"

Live Operational Pulse:
${_formatDataForPrompt(relevantData)}

Guidelines:
- State current floor status: how many orders are preparing, prepared, and waiting for rider.
- Call out KDS avg prep time vs the 15-min SLA — is it healthy or breached?
- List any delayed orders (>18 min) by number and type.
- Urgent, decisive tone. Under 4 sentences.
''';
      } else if (intent == 'aggregator_comparison') {
        prompt = '''
You are a restaurant CFO analyzing channel profitability and aggregator commission drag.

Question: "$question"

Branch & Aggregator Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Compare branches by estimated net profit (after COGS + commissions).
- Flag the branch where aggregator commissions are most damaging to net margin.
- Give one strategic recommendation (e.g. push direct orders, renegotiate commission tier).
- Data-driven, CFO-level tone. 4 sentences max.
''';
      } else if (intent == 'combo_simulator') {
        prompt = '''
You are a creative restaurant menu strategist. Design a high-value combo that moves surplus stock.

Question: "$question"

Simulator Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- Propose a specific combo name and what items it includes, using the surplus ingredients.
- Estimate why it's high-margin (target ~80% gross margin for a combo).
- Give a quick marketing pitch for the combo (1 sentence).
- Creative but grounded in the data. 4 sentences max.
''';
      } else if (intent == 'labor_efficiency') {
        prompt = '''
You are a restaurant COO analyzing real-time labor cost efficiency.

Question: "$question"

Staff & Labor Data:
${_formatDataForPrompt(relevantData)}

Guidelines:
- State today's revenue so far, active staff count, and real-time labor cost percentage.
- Benchmark against the ~28% labor cost target — are we over or under?
- If over target, suggest one action (e.g. send one person home early, stagger shifts).
- Data-only, COO-level tone. 4 sentences max.
''';
      }

      // Use the full Flash model for answer generation so responses are
      // richer, more insightful, and feel genuinely intelligent.
      final aiResponse = await geminiService.callGemini(
        prompt,
        priority: GeminiPriority.high,
      );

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

      if (aiResponse.isNotEmpty && !aiResponse.toLowerCase().startsWith('error')) {
        // Only apply menu hallucination guard for menu queries
        final validatedResponse = intent == 'menu_query'
            ? _validateResponse(aiResponse, relevantData)
            : aiResponse;
        if (!isTimeSensitive) {
          await cacheService.setChatResponse(question, validatedResponse);
        }
        return validatedResponse;
      } else {
        return _createFallbackResponse(question, relevantData, intent);
      }
    } catch (e) {
      if (kDebugMode) print('Error in answerBusinessQuestion: $e');
      return 'I encountered an error. Please try rephrasing your question.';
    }
  }

  /// Returns the full name of a month number (1-12).
  String _monthName(int month) {
    const names = [
      '', 'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December'
    ];
    return names[month.clamp(1, 12)];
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

    return geminiService.lastErrorMessage ??
        "I'm having trouble processing that request right now. Please try again.";
  }

  /// Intelligent dynamic fallback: synthesizes live verified business metrics
  /// to answer unclassified or complex questions instead of canned templates.
  Future<String> _generateExecutiveFallback(
      String question, List<String> branchIds) async {
    try {
      final range = _parseDateRange('this_month');
      final monthAnalytics = await dataFetcher.fetchPeriodSalesAnalytics(
        branchIds,
        startDate: range['start'] as DateTime,
        endDate: range['end'] as DateTime,
      );
      final yesterdayStats = await dataFetcher.fetchOrderSummary(branchIds);
      final lowStock = await dataFetcher.fetchLowStockIngredients(branchIds);

      final prompt = '''
You are an executive restaurant business intelligence advisor for this restaurant in Qatar.
The restaurant executive asked: "$question"

Current Verified Business Snapshot:
- Period: ${range['label']}
- Month-to-date Revenue: QAR ${monthAnalytics['totalRevenue'] ?? '0.00'} (${monthAnalytics['totalOrders'] ?? 0} orders, Average Order Value: QAR ${monthAnalytics['averageOrderValue'] ?? '0.00'})
- Top Sellers: ${monthAnalytics['topItems']}
- Sales by Channel: ${monthAnalytics['channelBreakdown']}
- Recent Sales (Yesterday): QAR ${yesterdayStats['revenue'] ?? '0.00'} (${yesterdayStats['orders'] ?? 0} orders)
- Low Stock Items: ${lowStock.length} ingredients flagged

Task:
Answer the executive's question directly, insightfully, and authoritatively using the verified data above.
If the exact granular detail asked isn't directly in the data, give the closest verified numbers, provide executive context, and state clearly what the metrics indicate.
Never give a canned template or tell the user to rephrase. Act like a knowledgeable Chief Operating Officer / General Manager.
Tone: Confident, direct, executive persona. Max 3-4 sentences.
''';

      final response =
          await geminiService.callGemini(prompt, priority: GeminiPriority.high);
      if (response == "THROTTLED" || response.isEmpty) {
        return geminiService.lastErrorMessage ??
            "QoreAI is temporarily unavailable. Please try again in a moment.";
      }
      return response;
    } catch (e) {
      return _intelligentFallback(question);
    }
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
  // Helper: Firestore Document ID for Trending
  // -------------------------------------------------------------------------
  String _trendingDocId(List<String> branchIds) {
    final normalized = branchIds.toSet().toList()..sort();
    if (normalized.isEmpty) return 'all_branches';
    return normalized.join('__').replaceAll('/', '_');
  }

  // -------------------------------------------------------------------------
  // Load saved trending suggestions from database (NEVER triggers Gemini)
  // -------------------------------------------------------------------------
  Future<List<TrendingSuggestion>> loadSavedTrendingSuggestions(
      List<String> branchIds) async {
    final docId = _trendingDocId(branchIds);
    final normalizedIds = branchIds.toSet().toList()..sort();

    // Fast in-memory check
    if (_trendingLoadedForBranchKey == docId &&
        trendingSuggestions.isNotEmpty &&
        !isTrendingLoading) {
      return trendingSuggestions;
    }

    isTrendingLoading = true;
    trendingError = null;
    notifyListeners();

    try {
      final db = FirebaseFirestore.instance;
      final doc = await db
          .collection(AppConstants.collectionAiTrendingStocks)
          .doc(docId)
          .get();

      if (doc.exists && doc.data() != null) {
        final data = doc.data()!;
        final rawList = data['suggestions'];
        if (rawList is List && rawList.isNotEmpty) {
          final parsed = rawList
              .whereType<Map<String, dynamic>>()
              .map(TrendingSuggestion.fromJson)
              .toList();

          trendingSuggestions = parsed;

          if (data['updatedAt'] is Timestamp) {
            trendingLastUpdated = (data['updatedAt'] as Timestamp).toDate();
          } else if (data['updatedAtIso'] != null) {
            trendingLastUpdated =
                DateTime.tryParse(data['updatedAtIso'].toString());
          } else {
            trendingLastUpdated = null;
          }

          _trendingLoadedForBranchKey = docId;
          isFromCache = true;
          trendingError = null;
          return trendingSuggestions;
        }
      }

      // Check legacy cache if exists to migrate seamlessly
      final legacyCacheKey =
          'trending_v3|trend_first|${normalizedIds.join(",")}';
      final legacyEntry = await cacheService.getCacheWithExpiry(legacyCacheKey);
      final legacyData = legacyEntry?['data'];
      if (legacyData is List && legacyData.isNotEmpty) {
        try {
          final parsed = legacyData
              .whereType<Map<String, dynamic>>()
              .map(TrendingSuggestion.fromJson)
              .toList();
          if (parsed.isNotEmpty) {
            final now = DateTime.now();
            await db
                .collection(AppConstants.collectionAiTrendingStocks)
                .doc(docId)
                .set({
              'branchIds': normalizedIds,
              'docId': docId,
              'suggestions': parsed.map((e) => e.toJson()).toList(),
              'count': parsed.length,
              'updatedAt': FieldValue.serverTimestamp(),
              'updatedAtIso': now.toIso8601String(),
            });
            trendingSuggestions = parsed;
            trendingLastUpdated = now;
            _trendingLoadedForBranchKey = docId;
            isFromCache = true;
            trendingError = null;
            return trendingSuggestions;
          }
        } catch (_) {}
      }

      // No saved suggestions in database — NEVER call Gemini automatically!
      trendingSuggestions = [];
      trendingLastUpdated = null;
      _trendingLoadedForBranchKey = docId;
      trendingError = null;
      return trendingSuggestions;
    } catch (e) {
      if (kDebugMode) print('Trending loadSaved error: $e');
      trendingError = 'Failed to load saved trends: $e';
      return trendingSuggestions;
    } finally {
      isTrendingLoading = false;
      notifyListeners();
    }
  }

  // -------------------------------------------------------------------------
  // Generate & Save Trending Suggestions (Updates ONLY when tapped)
  // -------------------------------------------------------------------------
  Future<List<TrendingSuggestion>> generateAndSaveTrendingSuggestions(
      List<String> branchIds) async {
    final docId = _trendingDocId(branchIds);
    final normalizedIds = branchIds.toSet().toList()..sort();

    trendingError = null;
    isTrendingLoading = true;
    isFromCache = false;
    notifyListeners();

    try {
      if (kDebugMode) print('=== Trending v3 Updating from AI ===');

      // 1. PRE-LOAD ALL INVENTORY ONCE
      final allInventory = await _fetchNormalizedIngredients(normalizedIds);
      if (kDebugMode) {
        print('Trending: loaded ${allInventory.length} active ingredients');
      }

      // 2. Build compact prompt
      final prompt = _buildTrendPrompt();

      // 3. Call Gemini with tool-calling loop and variety temperature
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

      // 4. Handle throttle
      if (response == 'THROTTLED') {
        isThrottled = true;
        trendingError = 'Service is busy. Please try updating again shortly.';
        if (kDebugMode) print('Trending: throttled');
        return trendingSuggestions;
      }

      if (response.trim().isEmpty) {
        trendingError = geminiService.lastErrorMessage ??
            'QoreAI could not generate suggestions right now. Please try again.';
        return trendingSuggestions;
      }

      // 5. Parse structured JSON
      final parsed = _parseTrendingStructured(response);
      if (kDebugMode) print('Trending: parsed ${parsed.length} suggestions');

      // 6. Validate — strict programmatic anti-hallucination and completeness checks
      final valid = _validateTrendingSuggestions(parsed, allInventory);

      if (valid.isEmpty) {
        trendingError =
            'No valid trending suggestions found matching current inventory. Please try again.';
        if (kDebugMode) {
          print('Trending: no valid suggestions after validation');
        }
        return trendingSuggestions;
      }

      // 7. Save results permanently into Firestore database
      final now = DateTime.now();
      final db = FirebaseFirestore.instance;
      await db
          .collection(AppConstants.collectionAiTrendingStocks)
          .doc(docId)
          .set({
        'branchIds': normalizedIds,
        'docId': docId,
        'suggestions': valid.map((e) => e.toJson()).toList(),
        'count': valid.length,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedAtIso': now.toIso8601String(),
      });

      // 8. Update in-memory state
      trendingSuggestions = valid;
      trendingLastUpdated = now;
      trendingCacheExpiry = now.add(const Duration(days: 30));
      _trendingLoadedForBranchKey = docId;
      trendingError = null;

      if (kDebugMode) {
        print(
            'Trending: saved ${valid.length} items to database collection ${AppConstants.collectionAiTrendingStocks} ($docId)');
      }

      return valid;
    } catch (e) {
      trendingError = 'Processing error: $e';
      if (kDebugMode) print('Trending update error: $e');
      return trendingSuggestions;
    } finally {
      isTrendingLoading = false;
      notifyListeners();
    }
  }

  // -------------------------------------------------------------------------
  // Public entry point
  // -------------------------------------------------------------------------
  Future<List<TrendingSuggestion>> getTrendingFoodSuggestions(
      List<String> branchIds,
      {bool forceRefresh = false,
      bool bypassQuota = false}) async {
    if (forceRefresh) {
      return generateAndSaveTrendingSuggestions(branchIds);
    } else {
      return loadSavedTrendingSuggestions(branchIds);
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
      'Bold Middle Eastern BBQ, grills, and mashawi platters',
      'Indulgent comfort food with a premium restaurant twist',
    ];
    // Use a day-of-year derived seed so the angle is STABLE for any given calendar
    // day but rotates to a genuinely different theme each new 7-day generation cycle.
    final now = DateTime.now();
    final dayOfYear = now.difference(DateTime(now.year, 1, 1)).inDays;
    final todayAngle = rotatingAngles[dayOfYear % rotatingAngles.length];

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

  // Programmatic anti-hallucination validation before caching.
  // Intentionally lenient on cosmetic issues; we only reject dishes that are
  // genuinely placeholder/incomplete (name is '...' or ingredient list is empty).
  List<TrendingSuggestion> _validateTrendingSuggestions(
      List<TrendingSuggestion> suggestions, List<_NormalizedIngredient> inventory) {
    final valid = <TrendingSuggestion>[];
    for (final s in suggestions) {
      // Hard reject: name or description is a placeholder or empty
      if (s.name.trim().isEmpty || s.name.trim() == '...' || s.description.trim().isEmpty) continue;
      // Hard reject: no recipe ingredients or steps at all
      if (s.recipeIngredients.isEmpty || s.recipeSteps.isEmpty) continue;

      bool hasPlaceholderIngredient = false;
      for (final ing in s.recipeIngredients) {
        // Only reject outright placeholders, not short ingredient names like 'egg'
        if (ing.name.trim().isEmpty || ing.name.trim() == '...') {
          hasPlaceholderIngredient = true;
          break;
        }
      }
      if (hasPlaceholderIngredient) continue;

      bool hasPlaceholderStep = false;
      for (final step in s.recipeSteps) {
        // Only reject steps that are literal placeholders, not short but valid
        // steps like 'Season.' or 'Rest for 5 min.'
        if (step.trim() == '...' || step.contains('Step 1...') || step.trim().isEmpty) {
          hasPlaceholderStep = true;
          break;
        }
      }
      if (hasPlaceholderStep) continue;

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
      final ingredientDocs = await InventoryBranchQueryHelper.getBranchDocs(
        baseQuery: db.collection(AppConstants.collectionIngredients),
        branchIds: branchIds,
      );
      final results = <_NormalizedIngredient>[];

      for (final doc in ingredientDocs) {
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
