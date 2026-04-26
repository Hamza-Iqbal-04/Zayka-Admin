import 'dart:async';
import 'package:google_generative_ai/google_generative_ai.dart';

void main() async {
  // Use the key found in GeminiService.dart
  const apiKey = 'AIzaSyCjPk23sh75JewojeKg5tkZVuEov6LmT-s';
  
  final model = GenerativeModel(
    model: 'gemini-1.5-flash',
    apiKey: apiKey,
  );

  print('Listing available models for the API key...');
  try {
    // The google_generative_ai SDK might not have a direct listModels on the GenerativeModel class?
    // Actually, it's usually on a separate client or not exposed easily in the basic SDK.
    // Let's try to just call move to a model that definitely exists or try -latest.
    print('Testing gemini-1.5-flash-latest...');
    final testModel = GenerativeModel(model: 'gemini-1.5-flash-latest', apiKey: apiKey);
    final response = await testModel.generateContent([Content.text('hi')]);
    print('gemini-1.5-flash-latest works: ${response.text}');
  } catch (e) {
    print('gemini-1.5-flash-latest failed: $e');
    
    try {
      print('Testing gemini-pro...');
      final testModel = GenerativeModel(model: 'gemini-pro', apiKey: apiKey);
      final response = await testModel.generateContent([Content.text('hi')]);
      print('gemini-pro works: ${response.text}');
    } catch (e2) {
      print('gemini-pro failed: $e2');
    }
  }
}
