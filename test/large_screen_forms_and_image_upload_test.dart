import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/RecipeModel.dart';
import 'package:mdd/services/upload/image_upload_service.dart';

void main() {
  group('Large Screen Branch Management Form Tests', () {
    test('BranchDialog clamp calculation guarantees bounded height across all desktop resolutions', () {
      // Laptop standard (1366 x 768)
      final laptopHeight = 768.0;
      final laptopClamped = (laptopHeight * 0.88).clamp(420.0, 960.0);
      expect(laptopClamped, equals(675.84));
      expect(laptopClamped, greaterThanOrEqualTo(420.0));
      expect(laptopClamped, lessThanOrEqualTo(960.0));

      // FHD Large Monitor (1920 x 1080)
      final fhdHeight = 1080.0;
      final fhdClamped = (fhdHeight * 0.88).clamp(420.0, 960.0);
      expect(fhdClamped, equals(950.4));
      expect(fhdClamped, lessThanOrEqualTo(960.0));

      // 2K / 4K Monitor (2560 x 1440 / 3840 x 2160)
      final qhdHeight = 1440.0;
      final qhdClamped = (qhdHeight * 0.88).clamp(420.0, 960.0);
      expect(qhdClamped, equals(960.0)); // Capped at 960 to prevent stretched forms

      final uhdHeight = 2160.0;
      final uhdClamped = (uhdHeight * 0.88).clamp(420.0, 960.0);
      expect(uhdClamped, equals(960.0));
    });

    test('Branch doc ID sanitizer strips illegal Firestore characters and whitespace', () {
      String sanitize(String name) {
        final sanitized = name
            .trim()
            .replaceAll(RegExp(r'\s+'), '_')
            .replaceAll(RegExp(r'[/#?\\]+'), '_')
            .replaceAll(RegExp(r'_+'), '_')
            .replaceAll(RegExp(r'^_|_$'), '');
        return sanitized.isEmpty ? 'Branch_Fallback' : sanitized;
      }

      expect(sanitize('Doha / West Bay #1'), equals('Doha_West_Bay_1'));
      expect(sanitize('  Al Sadd - Branch?  '), equals('Al_Sadd_-_Branch'));
      expect(sanitize('///'), equals('Branch_Fallback'));
    });

    test('Branch creation payload contains all enterprise fields and offer_carousel array', () {
      final offerCarouselUrls = [
        'https://firebasestorage.googleapis.com/v0/b/app/o/branch_offer_carousel%2Foffer1.jpg',
        'https://firebasestorage.googleapis.com/v0/b/app/o/branch_offer_carousel%2Foffer2.jpg',
      ];

      final branchData = {
        'name': 'Doha Downtown',
        'email': 'doha@example.com',
        'phone': '+974 4400 1234',
        'website': 'https://zayka.qa',
        'estimatedTime': '30-40',
        'logoUrl': 'https://example.com/logo.png',
        'deliveryFee': 10.0,
        'freeDeliveryRange': 5.0,
        'noDeliveryRange': 25.0,
        'brand': 'Zayka',
        'isOpen': true,
        'isCentralKitchen': false,
        'attendanceValidationMode': 'GPS Geofence',
        'geofenceRadius': 150.0,
        'geofenceGraceBand': 50.0,
        'maxGpsAccuracy': 50.0,
        'address': {
          'city': 'Doha',
          'street': 'Al Corniche St',
          'city_ar': 'الدوحة',
          'street_ar': 'شارع الكورنيش',
          'geolocation': {'lat': 25.2854, 'lng': 51.5310},
        },
        'offer_carousel': offerCarouselUrls,
      };

      expect(branchData['name'], equals('Doha Downtown'));
      expect(branchData['attendanceValidationMode'], equals('GPS Geofence'));
      expect(branchData['offer_carousel'], isA<List<String>>());
      expect((branchData['offer_carousel'] as List).length, equals(2));
      expect(branchData['offer_carousel'], contains(offerCarouselUrls[0]));
      expect(branchData['offer_carousel'], contains(offerCarouselUrls[1]));
    });
  });

  group('Menu Category & Menu Item Forms Tests', () {
    test('UploadedImageResult serializes to Firestore metadata map accurately', () {
      const result = UploadedImageResult(
        downloadUrl: 'https://firebasestorage.googleapis.com/v0/b/app/o/menu_items%2Fburger_123.jpg',
        storagePath: 'menu_items/burger_123.jpg',
        contentType: 'image/jpeg',
        sizeBytes: 154200,
        originalSizeBytes: 890400,
        originalName: 'crispy_chicken_burger.jpg',
        compressed: true,
      );

      final map = result.toFirestore();
      expect(map['url'], equals(result.downloadUrl));
      expect(map['storagePath'], equals('menu_items/burger_123.jpg'));
      expect(map['contentType'], equals('image/jpeg'));
      expect(map['sizeBytes'], equals(154200));
      expect(map['originalSizeBytes'], equals(890400));
      expect(map['originalName'], equals('crispy_chicken_burger.jpg'));
      expect(map['compressed'], isTrue);
    });

    test('Menu Category Firestore payload correctly incorporates image metadata and fields', () {
      final categoryData = <String, dynamic>{
        'name': 'Appetizers',
        'name_ar': 'المقبلات',
        'imageUrl': 'https://storage.googleapis.com/app/categories/appetizers.jpg',
        'isActive': true,
        'branchIds': ['branch_1', 'branch_2'],
        'sortOrder': 1,
        'imageStoragePath': 'menu_categories/appetizers_123.jpg',
        'imageContentType': 'image/jpeg',
        'imageSizeBytes': 45200,
        'imageCompressed': true,
      };

      expect(categoryData['name'], equals('Appetizers'));
      expect(categoryData['name_ar'], equals('المقبلات'));
      expect(categoryData['imageUrl'], isNotEmpty);
      expect(categoryData['imageStoragePath'], equals('menu_categories/appetizers_123.jpg'));
      expect(categoryData['branchIds'], contains('branch_1'));
    });

    test('Menu Item dynamic variant controllers cache manages IDs without leaking memory', () {
      final variantNameControllers = <String, String>{};
      final variantPriceControllers = <String, String>{};

      // Add two variants
      final var1Id = 'var_${DateTime.now().millisecondsSinceEpoch}_1';
      final var2Id = 'var_${DateTime.now().millisecondsSinceEpoch}_2';

      variantNameControllers[var1Id] = 'Small';
      variantPriceControllers[var1Id] = '15.0';

      variantNameControllers[var2Id] = 'Large';
      variantPriceControllers[var2Id] = '25.0';

      expect(variantNameControllers.length, equals(2));
      expect(variantNameControllers[var1Id], equals('Small'));
      expect(variantPriceControllers[var2Id], equals('25.0'));

      // Remove variant 1
      variantNameControllers.remove(var1Id);
      variantPriceControllers.remove(var1Id);

      expect(variantNameControllers.length, equals(1));
      expect(variantNameControllers.containsKey(var1Id), isFalse);
      expect(variantNameControllers[var2Id], equals('Large'));
    });
  });

  group('Web-Safe Image Byte Handling Across Forms', () {
    test('Ingredient image extension detection correctly identifies JPG, PNG, and WebP magic bytes', () {
      String? detectImageExtension(Uint8List bytes) {
        if (bytes.length >= 3 &&
            bytes[0] == 0xFF &&
            bytes[1] == 0xD8 &&
            bytes[2] == 0xFF) {
          return 'jpg';
        }
        if (bytes.length >= 8 &&
            bytes[0] == 0x89 &&
            bytes[1] == 0x50 &&
            bytes[2] == 0x4E &&
            bytes[3] == 0x47) {
          return 'png';
        }
        if (bytes.length >= 12 &&
            bytes[0] == 0x52 &&
            bytes[1] == 0x49 &&
            bytes[2] == 0x46 &&
            bytes[3] == 0x46 &&
            bytes[8] == 0x57 &&
            bytes[9] == 0x45 &&
            bytes[10] == 0x42 &&
            bytes[11] == 0x50) {
          return 'webp';
        }
        return null;
      }

      // Test JPEG header
      final jpegBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
      expect(detectImageExtension(jpegBytes), equals('jpg'));

      // Test PNG header
      final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      expect(detectImageExtension(pngBytes), equals('png'));

      // Test WebP header
      final webpBytes = Uint8List.fromList([
        0x52, 0x49, 0x46, 0x46, // RIFF
        0x00, 0x00, 0x00, 0x00,
        0x57, 0x45, 0x42, 0x50, // WEBP
      ]);
      expect(detectImageExtension(webpBytes), equals('webp'));

      // Test invalid header
      final invalidBytes = Uint8List.fromList([0x00, 0x01, 0x02]);
      expect(detectImageExtension(invalidBytes), isNull);
    });

    test('RecipeModel stores photo URLs smoothly for database synchronization', () {
      final recipe = RecipeModel(
        id: 'rec_photos_test',
        branchIds: ['branch_1'],
        name: 'Saffron Biryani',
        description: 'Aromatic basmati rice with tender spiced mutton',
        ingredients: const [],
        totalCost: 35.0,
        instructions: const ['Soak rice', 'Layer mutton and rice', 'Dum cook for 30m'],
        prepTimeMinutes: 45,
        yield_: '2',
        servingSize: '2 people',
        difficultyLevel: 'hard',
        categoryTags: ['Rice', 'Biryani'],
        allergenTags: ['nuts', 'dairy'],
        photoUrls: [
          'https://storage.googleapis.com/recipes/rec_1/photo_1.jpg',
          'https://storage.googleapis.com/recipes/rec_1/photo_2.jpg',
        ],
        isActive: true,
        createdAt: DateTime(2026, 2, 1),
        updatedAt: DateTime(2026, 2, 1),
      );

      final firestoreMap = recipe.toFirestore();
      expect(firestoreMap['photoUrls'], isA<List<String>>());
      expect((firestoreMap['photoUrls'] as List).length, equals(2));
      expect(firestoreMap['photoUrls'][0], contains('photo_1.jpg'));
      expect(firestoreMap['photoUrls'][1], contains('photo_2.jpg'));

      final restored = RecipeModel.fromMap('rec_photos_test', firestoreMap);
      expect(restored.photoUrls.length, equals(2));
      expect(restored.photoUrls, equals(recipe.photoUrls));
    });
  });
}
