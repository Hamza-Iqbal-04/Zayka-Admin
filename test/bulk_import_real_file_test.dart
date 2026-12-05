import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/core/ConnectionUtils.dart';
import 'package:mdd/services/inventory/bulk_import_image_uploader.dart';
import 'package:mdd/services/inventory/bulk_import_models.dart';
import 'package:mdd/services/inventory/bulk_import_service.dart';
import 'package:mdd/utils/excel_sanitizer.dart';

class DummyFirestore implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class DummyStorage implements FirebaseStorage {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  ConnectionUtils.isMockOnline = true;

  test('test full preview of chowking_qatar_zayka_bulk_upload.xlsx', () async {
    const filePath = r'C:\Users\admin\OneDrive\Desktop\Final\aass\chowking_qatar_zayka_bulk_upload.xlsx';
    final file = File(filePath);
    if (!file.existsSync()) return;

    final bytes = await file.readAsBytes();
    final excel = ExcelSanitizer.decode(bytes);

    final service = BulkImportService(
      firestore: DummyFirestore(),
      imageUploader: BulkImportImageUploader(storage: DummyStorage()),
    );
    try {
      final session = await service.previewImportSession(
        sessionId: 'test-session',
        branchIds: ['branch-test-1', 'branch-test-2'],
        fileName: 'chowking_qatar_zayka_bulk_upload.xlsx',
        bytes: bytes,
        onProgress: (p) => print('PROGRESS: $p'),
      );

      print('--- SESSION PREVIEW RESULTS ---');
      print('canCommit: ${session.canCommit}');
      print('totalValidRows: ${session.totalValidRows}');
      print('totalErrorRows: ${session.totalErrorRows}');
      print('totalWarningRows: ${session.totalWarningRows}');

      for (final type in session.entityPreviews.keys) {
        final prev = session.entityPreviews[type]!;
        print('Entity ${type.name}: total=${prev.totalRows}, valid=${prev.validRows}, errors=${prev.errorRows}, warnings=${prev.warningRows}');
        if (prev.errorRows > 0) {
          for (final r in prev.rows) {
            if (r.hasBlockingErrors) {
              print('  ROW ${r.rowNumber} (${r.displayName}) ERRORS:');
              for (final iss in r.issues.where((i) => i.isError)) {
                print('    - [${iss.field}] ${iss.message}');
              }
            }
          }
        }
      }

      final menuItems = session.entityPreviews[BulkImportEntityType.menuItems]!;
      for (final r in menuItems.rows) {
        print('MENU ITEM: "${r.displayName}"');
      }
    } catch (e, st) {
      print('CAUGHT EXCEPTION: $e\n$st');
      rethrow;
    }
  });

  test('test full preview of Downloads/arabic.xlsx', () async {
    final downloadsDir = Platform.environment['USERPROFILE'] != null
        ? '${Platform.environment['USERPROFILE']}\\Downloads\\arabic.xlsx'
        : '';
    final file = File(downloadsDir);
    if (!file.existsSync()) {
      print('arabic.xlsx does not exist at $downloadsDir');
      return;
    }

    final bytes = await file.readAsBytes();
    final excel = ExcelSanitizer.decode(bytes);
    final notesSheet = excel.tables['Chowking Source Notes'];
    if (notesSheet != null) {
      print('=== CHOWKING SOURCE NOTES ===');
      for (final r in notesSheet.rows) {
        print(r.map((c) => c?.value).toList());
      }
    }


    final service = BulkImportService(
      firestore: DummyFirestore(),
      imageUploader: BulkImportImageUploader(storage: DummyStorage()),
    );
    final session = await service.previewImportSession(
      sessionId: 'test-arabic-session',
      branchIds: ['branch-test-1'],
      fileName: 'arabic.xlsx',
      bytes: bytes,
      onProgress: (p) => print('PROGRESS: $p'),
    );

    print('--- ARABIC.XLSX PREVIEW RESULTS ---');
    print('canCommit: ${session.canCommit}');
    print('totalValidRows: ${session.totalValidRows}');
    print('totalErrorRows: ${session.totalErrorRows}');
    print('totalWarningRows: ${session.totalWarningRows}');

    for (final type in session.entityPreviews.keys) {
      final prev = session.entityPreviews[type]!;
      print('================= Entity ${type.name} =================');
      print('total=${prev.totalRows}, valid=${prev.validRows}, errors=${prev.errorRows}, warnings=${prev.warningRows}');
      for (int i = 0; i < prev.rows.length && i < 3; i++) {
        final r = prev.rows[i];
        print('Row ${r.rowNumber}: displayName="${r.displayName}"');
        final d = r.draft;
        if (d is dynamic) {
          try {
            print('  name: ${d.name}');
            print('  nameAr: ${d.nameAr}');
            print('  description: ${d.description}');
            print('  descriptionAr: ${d.descriptionAr}');
          } catch (_) {}
          try {
            print('  categoryName: ${d.categoryName}');
            print('  categoryAr: ${d.categoryAr}');
            print('  price: ${d.price}');
            print('  discountedPrice: ${d.discountedPrice}');
          } catch (_) {}
          try {
            print('  unit: ${d.unit}');
            print('  costPerUnit: ${d.costPerUnit}');
          } catch (_) {}
          try {
            print('  instructions: ${d.instructions}');
            print('  instructionsAr: ${d.instructionsAr}');
          } catch (_) {}
        }
      }
    }

    final menuItemsPreview = session.entityPreviews[BulkImportEntityType.menuItems]!;
    print('Menu items total rows: ${menuItemsPreview.totalRows}');
    print('Menu items createCount: ${menuItemsPreview.createCount}');
    print('Menu items updateCount: ${menuItemsPreview.updateCount}');

    final ingredientsPreview = session.entityPreviews[BulkImportEntityType.ingredients]!;
    print('Ingredients total rows: ${ingredientsPreview.totalRows}');
    print('Ingredients createCount: ${ingredientsPreview.createCount}');
    print('Ingredients updateCount: ${ingredientsPreview.updateCount}');

    final ingBarcodes = <String?>[];
    final ingSkus = <String?>[];
    for (final r in ingredientsPreview.rows) {
      final d = r.draft as dynamic;
      if (d != null) {
        ingBarcodes.add(d.barcode as String?);
        ingSkus.add(d.sku as String?);
      }
    }
    print('Total ingredient rows: ${ingBarcodes.length}');
    print('Unique ingredient barcodes: ${ingBarcodes.toSet().length}');
    print('Unique ingredient SKUs: ${ingSkus.toSet().length}');
    print('First 10 ingredient barcodes: ${ingBarcodes.take(10).toList()}');
    print('First 10 ingredient SKUs: ${ingSkus.take(10).toList()}');
  });
}


