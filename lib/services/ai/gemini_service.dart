import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

enum GeminiPriority { high, medium, low }

class GeminiService {
  static String? _cachedApiKey;
  /// Machine-readable reason for the most recent AI failure (never contains secrets).
  String? lastErrorCode;
  String? lastErrorMessage;

  static const List<String> _modelCandidates = [
    'gemini-3.5-flash-lite',
    'gemini-3.1-flash-lite',
    'gemini-2.5-flash-lite',
  ];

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
      if (!doc.exists) {
        lastErrorCode = 'missing_key';
        lastErrorMessage = 'QoreAI is not configured yet. Add geminiApiKey to config/secrets in Firestore.';
        debugPrint('⚠️ GeminiService: config/secrets document does not exist.');
        return '';
      }
      final key = doc.data()?['geminiApiKey']?.toString().trim() ?? '';
      if (key.isEmpty || key == 'MISSING_API_KEY') {
        lastErrorCode = 'missing_key';
        lastErrorMessage = 'QoreAI API key is empty or missing in config/secrets.';
        debugPrint('⚠️ GeminiService: config/secrets.geminiApiKey is missing or placeholder.');
        return '';
      }
      _cachedApiKey = key;
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        lastErrorCode = 'permission_denied';
        lastErrorMessage = 'Your account cannot access QoreAI configuration. Contact an administrator.';
      } else {
        lastErrorCode = 'config_error';
        lastErrorMessage = 'Could not load QoreAI configuration right now.';
      }
      debugPrint('⚠️ GeminiService: Error fetching Gemini API key (${e.code}): ${e.message}');
    } catch (e) {
      lastErrorCode = 'config_error';
      lastErrorMessage = 'Could not load QoreAI configuration right now.';
      debugPrint('⚠️ GeminiService: Error fetching Gemini API key: $e');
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

  bool _isAuthOrKeyError(String errLower) {
    return errLower.contains('api_key_invalid') ||
        errLower.contains('api key not valid') ||
        errLower.contains('api key expired') ||
        errLower.contains('401') ||
        errLower.contains('403') ||
        errLower.contains('unauthenticated') ||
        errLower.contains('permission_denied') ||
        errLower.contains('invalid api key');
  }

  bool _isModelUnavailableError(String errLower) {
    return errLower.contains('not found') ||
        errLower.contains('404') ||
        errLower.contains('not supported') ||
        errLower.contains('invalid model');
  }

  bool _isQuotaError(String errLower) {
    return errLower.contains('quota') ||
        errLower.contains('429') ||
        errLower.contains('resource_exhausted') ||
        errLower.contains('rate limit');
  }

  /// Main method to interact with Gemini with model fallback, backoff, and error diagnostics.
  Future<String> callGemini(String prompt,
      {GeminiPriority priority = GeminiPriority.medium,
      double? temperature}) async {
    lastErrorCode = null;
    lastErrorMessage = null;
    final apiKey = await _getApiKey();
    if (apiKey.isEmpty || apiKey == 'MISSING_API_KEY') return "";

    if (_isRateLimited(priority)) {
      lastErrorCode = 'throttled';
      lastErrorMessage = 'QoreAI has hit the temporary rate limit. Please try again shortly.';
      debugPrint("⚠️ Gemini Throttled: Budget exceeded or rate limited.");
      return "THROTTLED";
    }

    // Estimate tokens: ~4 chars per token
    final int estimatedTokens = (prompt.length / 4).ceil() + 100;
    const maxRetries = 2;
    const baseDelay = Duration(seconds: 2);

    for (final modelName in _modelCandidates) {
      final model = GenerativeModel(
        model: modelName,
        apiKey: apiKey,
        generationConfig: temperature != null
            ? GenerationConfig(temperature: temperature)
            : null,
      );

      int retryCount = 0;
      while (retryCount <= maxRetries) {
        try {
          _recordCall(estimatedTokens);
          final content = [Content.text(prompt)];
          final response = await model
              .generateContent(content)
              .timeout(const Duration(seconds: 30));

          final text = response.text ?? "";
          if (text.isNotEmpty) {
            return text;
          }
          lastErrorCode = 'empty_response';
          lastErrorMessage = 'QoreAI returned an empty response. Please try again.';
          debugPrint('⚠️ GeminiService ($modelName) returned empty text.');
          break;
        } on TimeoutException {
          retryCount++;
          lastErrorCode = 'timeout';
          lastErrorMessage = 'QoreAI timed out. Please try again.';
          debugPrint('⚠️ GeminiService ($modelName) timeout (attempt $retryCount).');
          if (retryCount > maxRetries) break;
        } catch (e) {
          final errLower = e.toString().toLowerCase();
          if (_isAuthOrKeyError(errLower)) {
            _cachedApiKey = null;
            lastErrorCode = 'invalid_key';
            lastErrorMessage = 'QoreAI API key is invalid, expired, or restricted. Please update config/secrets.geminiApiKey.';
            debugPrint('❌ GeminiService auth/key error ($modelName): $e');
            return "";
          }
          if (_isQuotaError(errLower)) {
            lastErrorCode = 'quota_exceeded';
            lastErrorMessage = 'QoreAI API quota has been exceeded. Please check billing or try again later.';
            debugPrint('❌ GeminiService quota error ($modelName): $e');
            return "THROTTLED";
          }
          if (_isModelUnavailableError(errLower)) {
            lastErrorCode = 'model_not_found';
            lastErrorMessage = 'Requested QoreAI model is unavailable.';
            debugPrint('⚠️ GeminiService model $modelName unavailable: $e. Trying next candidate...');
            break;
          }
          retryCount++;
          lastErrorCode = 'request_failed';
          lastErrorMessage = 'QoreAI could not respond right now. Please try again.';
          debugPrint('⚠️ GeminiService error ($modelName, attempt $retryCount): $e');
          if (retryCount > maxRetries) break;
        }

        if (retryCount <= maxRetries) {
          await Future.delayed(baseDelay * retryCount);
        }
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
    lastErrorCode = null;
    lastErrorMessage = null;
    final apiKey = await _getApiKey();
    if (apiKey.isEmpty || apiKey == 'MISSING_API_KEY') return '';

    if (_isRateLimited(priority)) {
      lastErrorCode = 'throttled';
      lastErrorMessage = 'QoreAI has hit the temporary rate limit. Please try again shortly.';
      debugPrint('⚠️ Gemini Throttled (tools): Budget exceeded or rate limited.');
      return 'THROTTLED';
    }

    // Token estimate: prompt + tool declarations overhead + multi-turn output
    final estimatedTokens = (prompt.length / 4).ceil() + 400;
    _recordCall(estimatedTokens);

    for (var modelName in _modelCandidates) {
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

        // Fatal auth/key errors — clear cache so key rotation works immediately
        if (_isAuthOrKeyError(errStr)) {
          _cachedApiKey = null;
          lastErrorCode = 'invalid_key';
          lastErrorMessage = 'QoreAI API key is invalid, expired, or restricted. Please update config/secrets.geminiApiKey.';
          debugPrint('❌ Gemini auth/key error ($modelName): $e');
          return '';
        }
        
        // Handle specific "model not found" or "method not supported" by continuing to next model
        if (_isModelUnavailableError(errStr)) {
          lastErrorCode = 'model_not_found';
          lastErrorMessage = 'Requested QoreAI model is unavailable.';
          debugPrint('⚠️ Model $modelName failed: $e. Trying next candidate...');
          continue; 
        }

        // Fatal/Throttling errors — don't retry with other models
        if (_isQuotaError(errStr)) {
          lastErrorCode = 'quota_exceeded';
          lastErrorMessage = 'QoreAI API quota has been exceeded. Please check billing or try again later.';
          debugPrint('❌ Gemini Quota Error: $e');
          return 'THROTTLED';
        }

        lastErrorCode = 'request_failed';
        lastErrorMessage = 'QoreAI could not respond right now. Please try again.';
        debugPrint('GeminiService.callGeminiWithTools critical error ($modelName): $e');
        if (modelName == _modelCandidates.last) {
          return '';
        }
      }
    }
    return '';
  }

  int get dailyTokensUsed => _dailyTokensUsed;
  int get dailyTokenLimit => _dailyTokenLimit;
}
