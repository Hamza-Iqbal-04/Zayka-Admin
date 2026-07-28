import 'dart:typed_data';
import 'package:excel/excel.dart';
import '../../Models/IngredientModel.dart';

class BulkUploadSampleBuilder {
  static Future<Uint8List> buildSampleWorkbookBytes() async {
    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null) {
      excel.rename(defaultSheet, 'Instructions');
    }

    // ─── Sheet 1: Instructions ────────────────────────────────────────────────
    final instructions = excel['Instructions'];
    instructions.appendRow([TextCellValue('Zayka Multi-Entity Bulk Upload Guide')]);
    instructions.appendRow([TextCellValue('')]);
    instructions.appendRow([TextCellValue('1. Fill in one or more sheets: Staff, Ingredients, Recipes, Menu Items.')]);
    instructions.appendRow([TextCellValue('2. Column names must match the template header row (case-insensitive).')]);
    instructions.appendRow([TextCellValue('3. Staff: Required = name, email. (Email is used as unique ID)')]);
    instructions.appendRow([TextCellValue('4. Ingredients: Required = name, cost_per_unit.')]);
    instructions.appendRow([TextCellValue('5. Recipes: Required = name, ingredient_name_1, ingredient_qty_1, ingredient_unit_1.')]);
    instructions.appendRow([TextCellValue('6. Menu Items: Required = name, price, category.')]);
    instructions.appendRow([TextCellValue('7. Cross-linking: Recipe ingredients link by name. Menu items link recipes by name.')]);
    instructions.appendRow([TextCellValue('8. Images (ZIP Upload): Place all images in a folder with this Excel file, select them all, and compress them into a .zip file. Upload the .zip file in the studio.')]);
    instructions.appendRow([TextCellValue('9. See "Format Examples" sheet for comprehensive formatting rules.')]);

    // ─── Sheet 2: Accepted Values ──────────────────────────────────────────────
    final accepted = excel['Accepted Values'];
    accepted.appendRow([TextCellValue('Field'), TextCellValue('Accepted Values / Formats')]);
    accepted.appendRow([
      TextCellValue('category (ingredients)'),
      TextCellValue(IngredientModel.categories.join(', ')),
    ]);
    accepted.appendRow([
      TextCellValue('unit (ingredients & recipes)'),
      TextCellValue(IngredientModel.units.join(', ')),
    ]);
    accepted.appendRow([
      TextCellValue('allergens'),
      TextCellValue('gluten, dairy, nuts, shellfish, soy, eggs, sesame (comma-separated)'),
    ]);
    accepted.appendRow([
      TextCellValue('booleans'),
      TextCellValue('yes/no, true/false, active/inactive, 1/0'),
    ]);
    accepted.appendRow([
      TextCellValue('date'),
      TextCellValue('YYYY-MM-DD or DD/MM/YYYY'),
    ]);
    accepted.appendRow([
      TextCellValue('difficulty'),
      TextCellValue('easy, medium, hard'),
    ]);
    accepted.appendRow([
      TextCellValue('instructions (recipes)'),
      TextCellValue('Pipe-separated steps: Step 1|Step 2|Step 3'),
    ]);
    accepted.appendRow([
      TextCellValue('variants (menu items)'),
      TextCellValue('Pipe-separated Name:Price pairs: Small:8.00|Regular:12.50|Large:16.00'),
    ]);

    // ─── Sheet 3: Staff Template ─────────────────────────────────────────────
    final staffSheet = excel['Staff'];
    staffSheet.appendRow([
      'name',
      'email',
      'phone',
      'role',
      'salary',
      'qid',
      'passport',
      'joining_date',
      'is_active',
      'image_url',
    ].map(TextCellValue.new).toList());
    staffSheet.appendRow([
      'John Doe',
      'john.doe@example.com',
      '+1234567890',
      'Manager',
      '5000',
      '12345678901',
      'A1234567',
      '2026-01-15',
      'yes',
      'john_profile.jpg',
    ].map(TextCellValue.new).toList());
    staffSheet.appendRow([
      'Jane Smith',
      'jane.smith@example.com',
      '+1987654321',
      'driver',
      '3000',
      '10987654321',
      'B7654321',
      '2026-02-01',
      'yes',
      '',
    ].map(TextCellValue.new).toList());

    // ─── Sheet 4: Ingredients Template ─────────────────────────────────────────
    final ingSheet = excel['Ingredients'];
    ingSheet.appendRow([
      'name',
      'cost_per_unit',
      'category',
      'unit',
      'stock',
      'min_stock',
      'par_level',
      'is_perishable',
      'shelf_life_days',
      'expiry_date',
      'allergens',
      'supplier',
      'is_active',
      'image_url',
      'sku',
      'barcode',
    ].map(TextCellValue.new).toList());
    ingSheet.appendRow([
      'Tomato',
      '4.50',
      'produce',
      'kg',
      '12',
      '4',
      '20',
      'yes',
      '3',
      '',
      '',
      'Fresh Foods Co.',
      'active',
      'https://example.com/tomato.jpg',
      'ING-001',
      '1234567890123',
    ].map(TextCellValue.new).toList());
    ingSheet.appendRow([
      'Milk',
      '6.00',
      'dairy',
      'L',
      '8',
      '2',
      '10',
      'true',
      '',
      '2026-12-31',
      'dairy',
      '',
      'true',
      '',
      'ING-002',
      '',
    ].map(TextCellValue.new).toList());

    // ─── Sheet 4: Recipes Template ─────────────────────────────────────────────
    final recSheet = excel['Recipes'];
    recSheet.appendRow([
      'name',
      'description',
      'difficulty',
      'prep_time_minutes',
      'serving_size',
      'yield',
      'instructions',
      'ingredient_name_1',
      'ingredient_qty_1',
      'ingredient_unit_1',
      'ingredient_name_2',
      'ingredient_qty_2',
      'ingredient_unit_2',
      'ingredient_name_3',
      'ingredient_qty_3',
      'ingredient_unit_3',
      'linked_menu_item',
      'image_url',
      'is_active',
    ].map(TextCellValue.new).toList());
    recSheet.appendRow([
      'Tomato Pasta',
      'Classic pasta with fresh tomatoes',
      'medium',
      '20',
      '1 plate',
      '2 servings',
      'Boil pasta|Sauté tomatoes|Combine and serve',
      'Tomato',
      '0.2',
      'kg',
      'Flour',
      '0.15',
      'kg',
      '',
      '',
      '',
      'Tomato Pasta',
      'https://example.com/recipe_tomato_pasta.jpg',
      'yes',
    ].map(TextCellValue.new).toList());

    // ─── Sheet 5: Menu Items Template ──────────────────────────────────────────
    final menuSheet = excel['Menu Items'];
    menuSheet.appendRow([
      'name',
      'price',
      'category',
      'description',
      'is_available',
      'is_popular',
      'is_veg',
      'sort_order',
      'calories',
      'image_url',
      'tags',
      'estimated_time',
      'linked_recipe',
      'discounted_price',
      'variants',
      'allergens',
    ].map(TextCellValue.new).toList());
    menuSheet.appendRow([
      'Tomato Pasta',
      '12.50',
      'Mains',
      'Fresh pasta with tomatoes',
      'yes',
      'true',
      'yes',
      '1',
      '450',
      'https://example.com/tomato_pasta.jpg',
      'Healthy',
      '20-25',
      'Tomato Pasta',
      '',
      'Small:8.00|Regular:12.50|Large:16.00',
      'gluten',
    ].map(TextCellValue.new).toList());

    // ─── Sheet 6: Format Examples ──────────────────────────────────────────────
    final exampleSheet = excel['Format Examples'];
    exampleSheet.appendRow([TextCellValue('ENTITY'), TextCellValue('FIELD'), TextCellValue('EXAMPLE VALUE'), TextCellValue('EXPLANATION')]);
    exampleSheet.appendRow([TextCellValue('Ingredients'), TextCellValue('is_perishable'), TextCellValue('yes / true / 1'), TextCellValue('Accepts yes, true, active, 1')]);
    exampleSheet.appendRow([TextCellValue('Ingredients'), TextCellValue('expiry_date'), TextCellValue('2026-12-31'), TextCellValue('YYYY-MM-DD format')]);
    exampleSheet.appendRow([TextCellValue('Recipes'), TextCellValue('instructions'), TextCellValue('Boil pasta|Make sauce|Mix'), TextCellValue('Separate steps with pipe (|)')]);
    exampleSheet.appendRow([TextCellValue('Recipes'), TextCellValue('ingredient_triplets'), TextCellValue('Tomato | 0.2 | kg'), TextCellValue('Name must match ingredient name')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('variants'), TextCellValue('Small:8.00|Large:16.00'), TextCellValue('Pipe-separated Name:Price pairs')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('linked_recipe'), TextCellValue('Tomato Pasta'), TextCellValue('Name of recipe in Recipes sheet or Firestore')]);

    final bytes = excel.encode();
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException('Unable to generate sample workbook.');
    }
    return Uint8List.fromList(bytes);
  }
}
