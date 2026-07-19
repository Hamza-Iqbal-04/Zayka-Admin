import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

enum GeminiPriority { high, medium, low }

class GeminiService {
  static String? _cachedApiKey;

  static const int _maxCallsPerHour = 120;
  static const int _dailyTokenLimit = 500000; // Target daily budget (500k tokens)

  final List<DateTime> _callTimestamps = [];
  int _dailyTokensUsed = 0;
  DateTime _lastTokenReset = DateTime.now();

  GeminiService();

  Future<String> _getApiKey() async {
    if (_cachedApiKey != null && _cachedApiKey!.isNotEmpty) {
      return _cachedApiKey!;
    }
    try {
      final doc = await FirebaseFirestore.instance.collection('config').doc('secrets').get();
      if (doc.exists) {
        _cachedApiKey = doc.data()?['geminiApiKey']?.toString() ?? '';
      }
    } catch (e) {
      debugPrint('⚠️ Error fetching Gemini API key: $e');
    }
    return _cachedApiKey ?? '';
  }

  void _resetDailyBudgetIfNeeded() {
    final now = DateTime.now();
    if (now.day != _lastTokenReset.day) {
      _dailyTokensUsed = 0;
      _lastTokenReset = now;
    }
  }

  bool _isRateLimited(GeminiPriority priority) {
    _resetDailyBudgetIfNeeded();

    final now = DateTime.now();
    _callTimestamps.removeWhere((ts) => now.difference(ts).inHours >= 1);

    if (_callTimestamps.length >= _maxCallsPerHour) return true;

    // Budget-based throttling
    if (_dailyTokensUsed >= _dailyTokenLimit) {
      // Only allow high priority (Alerts) if slightly over budget
      if (priority != GeminiPriority.high) return true;
      // Hard cap at 120% of budget
      if (_dailyTokensUsed >= _dailyTokenLimit * 1.2) return true;
    }

    return false;
  }

  void _recordCall(int estimatedTokens) {
    _callTimestamps.add(DateTime.now());
    _dailyTokensUsed += estimatedTokens;
  }

  /// Main method to interact with Gemini with backoff and priority
  Future<String> callGemini(String prompt,
      {GeminiPriority priority = GeminiPriority.medium,
      double? temperature}) async {
    final apiKey = await _getApiKey();
    if (apiKey.isEmpty || apiKey == 'MISSING_API_KEY') return "";

    if (_isRateLimited(priority)) {
      debugPrint("⚠️ Gemini Throttled: Budget exceeded or rate limited.");
      return "THROTTLED";
    }

    // Estimate tokens: ~4 chars per token
    int estimatedTokens =
        (prompt.length / 4).ceil() + 100; // 100 for expected output

    int retryCount = 0;
    const maxRetries = 3;
    final baseDelay = Duration(seconds: 2);

    final model = GenerativeModel(
      model: 'gemini-2.5-flash-lite',
      apiKey: apiKey,
      generationConfig: temperature != null
          ? GenerationConfig(temperature: temperature)
          : null,
    );

    while (retryCount <= maxRetries) {
      try {
        _recordCall(estimatedTokens);
        final content = [Content.text(prompt)];
        final response = await model
            .generateContent(content)
            .timeout(const Duration(seconds: 30));

        return response.text ?? "";
      } on TimeoutException {
        retryCount++;
        if (retryCount > maxRetries) return "";
      } catch (e) {
        retryCount++;
        if (retryCount > maxRetries) return "";
      }

      if (retryCount <= maxRetries) {
        await Future.delayed(baseDelay * retryCount);
      }
    }

    return "";
  }

  /// Gemini multi-turn tool-calling loop.
  ///
  /// Returns:
  /// - `"THROTTLED"` when rate-limited (same contract as [callGemini])
  /// - `""` on unrecoverable error
  /// - Final text answer from Gemini on success
  Future<String> callGeminiWithTools({
    required String prompt,
    required List<Tool> tools,
    required Future<Map<String, dynamic>> Function(
      String functionName,
      Map<String, dynamic> parameters,
    ) onFunctionCall,
    GeminiPriority priority = GeminiPriority.medium,
    double? temperature,
  }) async {
    final apiKey = await _getApiKey();
    if (apiKey.isEmpty || apiKey == 'MISSING_API_KEY') return '';

    if (_isRateLimited(priority)) {
      debugPrint('⚠️ Gemini Throttled (tools): Budget exceeded or rate limited.');
      return 'THROTTLED';
    }

    // Token estimate: prompt + tool declarations overhead + multi-turn output
    final estimatedTokens = (prompt.length / 4).ceil() + 400;
    _recordCall(estimatedTokens);

    // Prioritized list of models for different API versions (v1, v1beta, exp)
    const modelOptions = [
      'gemini-2.5-flash-lite',
      'gemini-2.0-flash-lite',
      'gemini-2.0-flash-lite-preview-02-05',
      'gemini-1.5-flash',
      'gemini-1.5-flash-latest',
      'gemini-1.5-pro',
      'gemini-2.0-flash-exp',
      'gemini-pro',
      'gemini-1.0-pro'
    ];
    
    for (var modelName in modelOptions) {
      try {
        if (kDebugMode) {
          print('--- Attempting Tool Call with: $modelName ---');
        }

        // Instantiate a temporary model with tool declarations
        final toolModel = GenerativeModel(
          model: modelName,
          apiKey: apiKey,
          tools: tools,
          generationConfig: temperature != null
              ? GenerationConfig(temperature: temperature)
              : null,
        );

        const maxTurns = 10;
        int turns = 0;

        final chat = toolModel.startChat();
        var response = await chat
            .sendMessage(Content.text(prompt))
            .timeout(const Duration(seconds: 45));

        while (turns < maxTurns) {
          turns++;

          // Collect any function-call parts from all candidates
          final functionCalls = <FunctionCall>[];
          for (final candidate in response.candidates) {
            for (final part in candidate.content.parts) {
              if (part is FunctionCall) functionCalls.add(part);
            }
          }

          if (functionCalls.isEmpty) {
            // No more tool calls — return the final text answer
            return response.text ?? '';
          }

          // Execute tool calls serially and collect responses
          final functionResponses = <FunctionResponse>[];
          for (final fc in functionCalls) {
            final result = await onFunctionCall(
              fc.name,
              Map<String, dynamic>.from(fc.args),
            );
            functionResponses.add(FunctionResponse(fc.name, result));
          }

          // Send function results back to continue the conversation
          response = await chat
              .sendMessage(Content.functionResponses(functionResponses))
              .timeout(const Duration(seconds: 45));
        }

        // Hit max turns — return whatever text is available
        return response.text ?? '';
      } catch (e) {
        final errStr = e.toString().toLowerCase();
        
        // Handle specific "model not found" or "method not supported" by continuing to next model
        if (errStr.contains('not found') || 
            errStr.contains('404') || 
            errStr.contains('not supported') || 
            errStr.contains('invalid model')) {
          debugPrint('⚠️ Model $modelName failed: $e. Trying next candidate...');
          continue; 
        }

        // Fatal/Throttling errors — don't retry with other models
        if (errStr.contains('quota') || errStr.contains('429') || errStr.contains('limit')) {
          debugPrint('❌ Gemini Quota Error: $e');
          return 'THROTTLED';
        }

        debugPrint('GeminiService.callGeminiWithTools critical error ($modelName): $e');
        // If it's the last model, we give up. Otherwise, we try the next one in case it's a model-specific capability error.
        if (modelName == modelOptions.last) {
          return '';
        }
      }
    }
    return '';
  }

  int get dailyTokensUsed => _dailyTokensUsed;
  int get dailyTokenLimit => _dailyTokenLimit;
}
