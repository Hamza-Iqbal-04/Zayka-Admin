import 'dart:typed_data';
import 'package:excel/excel.dart';
import '../../Models/IngredientModel.dart';

class BulkUploadSampleBuilder {
  /// Builds the comprehensive multi-entity master demo Excel workbook containing
  /// all sheets: Instructions, Accepted Values, Staff, Ingredients, Recipes, Menu Items, and Format Examples.
  static Future<Uint8List> buildSampleWorkbookBytes() async {
    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null) {
      excel.rename(defaultSheet, 'Instructions');
    }

    // ─── Sheet 1: Instructions ────────────────────────────────────────────────
    final instructions = excel['Instructions'];
    instructions.appendRow([TextCellValue('Zayka Multi-Entity Bulk Upload Guide (Industry, Bilingual & FEFO Grade)')]);
    instructions.appendRow([TextCellValue('')]);
    instructions.appendRow([TextCellValue('1. Fill in one or more sheets: Staff, Ingredients, Recipes, Menu Items.')]);
    instructions.appendRow([TextCellValue('2. Column names match the template header row (case-insensitive and alias-resilient).')]);
    instructions.appendRow([TextCellValue('3. Bilingual Arabic Support: Use name_ar, description_ar, category_ar, and instructions_ar for bilingual receipts, POS, KDS, and online ordering.')]);
    instructions.appendRow([TextCellValue('4. Staff: Required = name, email. (Email is used as unique identifier). Supports name_ar, role, salary, QID, passport, joining date.')]);
    instructions.appendRow([TextCellValue('5. Ingredients: Required = name, cost_per_unit. Supports name_ar, FEFO batch tracking, yield %, storage zones, barcode & purchase units.')]);
    instructions.appendRow([TextCellValue('6. Recipes: Required = name, ingredient_name_1, ingredient_qty_1, ingredient_unit_1.')]);
    instructions.appendRow([TextCellValue('   - Recipe Steps: Use individual columns (step_1, step_2, step_3...) OR single-cell instructions (pipe |, newline, or numbered).')]);
    instructions.appendRow([TextCellValue('   - Recipe Quantities: Supports decimals (0.25) and fractions (1/2, 3/4, 1 1/2). Up to 50 ingredient triplets supported.')]);
    instructions.appendRow([TextCellValue('   - Arabic SOP: Use instructions_ar to provide Arabic cooking steps for kitchen display.')]);
    instructions.appendRow([TextCellValue('7. Menu Items: Required = name, price, category. Can cross-link to recipes via linked_recipe.')]);
    instructions.appendRow([TextCellValue('   - Supports name_ar, category_ar, description_ar, discounted_price, barcode, calories, variants, allergens, is_global.')]);
    instructions.appendRow([TextCellValue('8. Cross-linking: Recipes link ingredients by name. Menu items link recipes by name for automatic food costing.')]);
    instructions.appendRow([TextCellValue('9. FEFO Batches: If an ingredient has stock and is perishable (or has expiry/shelf life/lot number), active FEFO batches are automatically generated.')]);
    instructions.appendRow([TextCellValue('10. Stock Ledger: All initial stock or stock adjustments automatically log permanent records to the stock_movements ledger.')]);
    instructions.appendRow([TextCellValue('11. Multi-Branch: Use is_global = yes to make items available across all branches, or use branch_stock_<BRANCH_ID> to set branch-specific stock levels.')]);
    instructions.appendRow([TextCellValue('12. Images (ZIP Upload): Place images in the same folder with this Excel file, select them all, compress to .zip, and upload.')]);
    instructions.appendRow([TextCellValue('13. See "Format Examples" sheet for comprehensive formatting rules.')]);

    // ─── Sheet 2: Accepted Values ──────────────────────────────────────────────
    final accepted = excel['Accepted Values'];
    accepted.appendRow([TextCellValue('Field'), TextCellValue('Accepted Values / Formats')]);
    accepted.appendRow([
      TextCellValue('name_ar (all sheets)'),
      TextCellValue('Arabic name or translation (e.g. دجاج بالزبدة, طماطم, جون دو)'),
    ]);
    accepted.appendRow([
      TextCellValue('category_ar (menu items)'),
      TextCellValue('Arabic category name (e.g. الأطباق الرئيسية, مشروبات, حلويات, مقبلات)'),
    ]);
    accepted.appendRow([
      TextCellValue('description_ar (menu & recipes)'),
      TextCellValue('Arabic dish or recipe description for bilingual menu and displays'),
    ]);
    accepted.appendRow([
      TextCellValue('instructions_ar (recipes)'),
      TextCellValue('Arabic kitchen steps separated by pipe (|) or newline (Alt+Enter)'),
    ]);
    accepted.appendRow([
      TextCellValue('barcode (menu & ingredients)'),
      TextCellValue('EAN-13, UPC-A, Code-128, or custom numeric barcode for scanner lookup'),
    ]);
    accepted.appendRow([
      TextCellValue('is_global (all sheets)'),
      TextCellValue('yes/no, true/false, 1/0 — shares item across all branches (default yes)'),
    ]);
    accepted.appendRow([
      TextCellValue('discounted_price (menu items)'),
      TextCellValue('Promotional sale price (optional positive number lower than price)'),
    ]);
    accepted.appendRow([
      TextCellValue('category (ingredients)'),
      TextCellValue(IngredientModel.categories.join(', ')),
    ]);
    accepted.appendRow([
      TextCellValue('unit (ingredients & recipes)'),
      TextCellValue(IngredientModel.units.join(', ')),
    ]);
    accepted.appendRow([
      TextCellValue('storage_temp (ingredients)'),
      TextCellValue('ambient, chilled, frozen, dry'),
    ]);
    accepted.appendRow([
      TextCellValue('yield_percent (ingredients)'),
      TextCellValue('Percentage of usable product after prep/trim (1 to 100, e.g. 85, default 100)'),
    ]);
    accepted.appendRow([
      TextCellValue('lot_number / vendor_batch_number'),
      TextCellValue('Supplier lot code for FEFO rotation (e.g. LOT-2026-TOM-01)'),
    ]);
    accepted.appendRow([
      TextCellValue('purchase_unit (procurement)'),
      TextCellValue('box, case, crate, bag, sack, pack, can, kg'),
    ]);
    accepted.appendRow([
      TextCellValue('purchase_unit_size'),
      TextCellValue('Quantity of stock unit per purchase unit (e.g. 10 kg per crate)'),
    ]);
    accepted.appendRow([
      TextCellValue('reorder_lead_time_days'),
      TextCellValue('Supplier delivery lead time in days (e.g. 1, 2, 7)'),
    ]);
    accepted.appendRow([
      TextCellValue('certifications (ingredients)'),
      TextCellValue('Halal, HACCP, Organic, ISO 22000, Non-GMO (comma-separated)'),
    ]);
    accepted.appendRow([
      TextCellValue('allergens'),
      TextCellValue('gluten, dairy, nuts, shellfish, soy, eggs, sesame (comma-separated)'),
    ]);
    accepted.appendRow([
      TextCellValue('booleans'),
      TextCellValue('yes/no, true/false, active/inactive, 1/0, y/n'),
    ]);
    accepted.appendRow([
      TextCellValue('date'),
      TextCellValue('YYYY-MM-DD or DD/MM/YYYY or DD-MM-YYYY'),
    ]);
    accepted.appendRow([
      TextCellValue('difficulty (recipes)'),
      TextCellValue('easy, medium, hard'),
    ]);
    accepted.appendRow([
      TextCellValue('steps / instructions (recipes)'),
      TextCellValue('Separate columns: step_1, step_2, step_3... OR single cell with pipe (|), newline (Alt+Enter), or numbered (1. 2. 3.)'),
    ]);
    accepted.appendRow([
      TextCellValue('quantities (recipes)'),
      TextCellValue('Decimals (0.25, 1.5) or fractions (1/2, 3/4, 1 1/2)'),
    ]);
    accepted.appendRow([
      TextCellValue('variants (menu items)'),
      TextCellValue('Pipe-separated Name:Price pairs: Small:8.00|Regular:12.50|Large:16.00'),
    ]);

    // ─── Sheet 3: Staff Template ─────────────────────────────────────────────
    final staffSheet = excel['Staff'];
    staffSheet.appendRow([
      'name',
      'name_ar',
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
      'جون دو',
      'john.doe@example.com',
      '+974 5512 3456',
      'Manager',
      '5000',
      '28563412987',
      'A1234567',
      '2026-01-15',
      'yes',
      'john_profile.jpg',
    ].map(TextCellValue.new).toList());
    staffSheet.appendRow([
      'Jane Smith',
      'جين سميث',
      'jane.smith@example.com',
      '+974 6698 7654',
      'driver',
      '3000',
      '29074523812',
      'B7654321',
      '2026-02-01',
      'yes',
      '',
    ].map(TextCellValue.new).toList());
    staffSheet.appendRow([
      'Ahmed Al-Sayed',
      'أحمد السيد',
      'ahmed.sayed@example.com',
      '+974 7712 9988',
      'Chef',
      '4500',
      '29263455112',
      'C9988112',
      '2026-03-01',
      'yes',
      '',
    ].map(TextCellValue.new).toList());

    // ─── Sheet 4: Ingredients Template (Industry & FEFO Enhanced) ─────────────
    final ingSheet = excel['Ingredients'];
    ingSheet.appendRow([
      'name',
      'name_ar',
      'cost_per_unit',
      'category',
      'unit',
      'stock',
      'min_stock',
      'par_level',
      'is_perishable',
      'shelf_life_days',
      'shelf_life_hours',
      'expiry_date',
      'lot_number',
      'storage_temp',
      'storage_zone',
      'yield_percent',
      'purchase_unit',
      'purchase_unit_size',
      'reorder_lead_time_days',
      'brand',
      'certifications',
      'allergens',
      'supplier',
      'sku',
      'barcode',
      'is_global',
      'notes',
      'is_active',
      'image_url',
    ].map(TextCellValue.new).toList());
    ingSheet.appendRow([
      'Tomato',
      'طماطم طازجة',
      '4.50',
      'produce',
      'kg',
      '25',
      '5',
      '30',
      'yes',
      '5',
      '',
      '',
      'LOT-TOM-2026-01',
      'chilled',
      'Walk-in Chiller A',
      '92',
      'crate',
      '10',
      '1',
      'Local Farms',
      'Organic',
      '',
      'Fresh Foods Co.',
      'ING-001',
      '1234567890123',
      'yes',
      'Store at 4°C, keep dry',
      'active',
      'https://example.com/tomato.jpg',
    ].map(TextCellValue.new).toList());
    ingSheet.appendRow([
      'Chicken Breast',
      'صدر دجاج طازج',
      '18.00',
      'meat',
      'kg',
      '50',
      '10',
      '60',
      'yes',
      '3',
      '',
      '2026-10-15',
      'LOT-CHK-884',
      'chilled',
      'Meat Chiller 1',
      '88',
      'box',
      '15',
      '2',
      'Sadia',
      'Halal',
      '',
      'Prime Poultry',
      'ING-002',
      '6281001234567',
      'yes',
      'Strict HACCP chilled meat protocol',
      'active',
      '',
    ].map(TextCellValue.new).toList());
    ingSheet.appendRow([
      'Flour',
      'طحين فاخر',
      '3.20',
      'dry_goods',
      'kg',
      '100',
      '20',
      '120',
      'no',
      '180',
      '',
      '2027-04-30',
      'LOT-FLR-2026',
      'dry',
      'Dry Store Rack B3',
      '100',
      'sack',
      '25',
      '5',
      'QFM',
      'Halal, ISO 22000',
      'gluten',
      'Mills Co.',
      'ING-003',
      '6281007654321',
      'yes',
      'Store in dry pallet off the floor',
      'active',
      '',
    ].map(TextCellValue.new).toList());

    // ─── Sheet 5: Recipes Template (with Steps, Quantities & Yield) ───────────
    final recSheet = excel['Recipes'];
    recSheet.appendRow([
      'name',
      'name_ar',
      'description',
      'description_ar',
      'difficulty',
      'prep_time_minutes',
      'serving_size',
      'yield',
      'is_global',
      'step_1',
      'step_2',
      'step_3',
      'step_4',
      'step_5',
      'instructions',
      'instructions_ar',
      'ingredient_name_1',
      'ingredient_qty_1',
      'ingredient_unit_1',
      'ingredient_name_2',
      'ingredient_qty_2',
      'ingredient_unit_2',
      'ingredient_name_3',
      'ingredient_qty_3',
      'ingredient_unit_3',
      'ingredient_name_4',
      'ingredient_qty_4',
      'ingredient_unit_4',
      'linked_menu_item',
      'category_tags',
      'allergen_tags',
      'image_url',
      'is_active',
    ].map(TextCellValue.new).toList());
    recSheet.appendRow([
      'Butter Chicken',
      'دجاج بالزبدة',
      'Authentic slow-simmered butter chicken in rich aromatic gravy',
      'دجاج بالزبدة الهندي الأصيل مطهو ببطء في مرق عطري غني',
      'medium',
      '25',
      '1 bowl (350g)',
      '4 servings',
      'yes',
      'Marinate chicken breast cubes in yogurt and spices for 1 hour',
      'Sear marinated chicken pieces in butter until golden brown',
      'Simmer tomato puree, cream, and garam masala for 15 minutes',
      'Combine chicken with sauce and simmer on low heat for 10 minutes',
      'Garnish with fresh cream and coriander leaves before serving',
      '',
      'نقع قطع الدجاج بالزبادي والبهارات لمدة ساعة|تشويح الدجاج بالزبدة حتى يكتسب لوناً ذهبياً|طهي معجون الطماطم والكريمة والتوابل لمدة 15 دقيقة|خلط الدجاج مع المرق والطهي على نار هادئة|التزيين بالكريمة والكزبرة الطازجة',
      'Chicken Breast',
      '0.5',
      'kg',
      'Tomato',
      '0.3',
      'kg',
      'Flour',
      '0.05',
      'kg',
      '',
      '',
      '',
      'Butter Chicken',
      'Mains, Indian, Chef Special',
      'dairy',
      'https://example.com/butter_chicken.jpg',
      'yes',
    ].map(TextCellValue.new).toList());
    recSheet.appendRow([
      'Crispy Chicken Burger',
      'برجر دجاج مقرمش',
      'Golden crunchy chicken fillet burger with house secret sauce',
      'برجر فيليه دجاج مقرمش مع صلصة المطعم الخاصة وخبز البريوش',
      'easy',
      '15',
      '1 burger',
      '1 serving',
      'yes',
      '',
      '',
      '',
      '',
      '',
      'Preheat deep fryer to 175°C|Dredge chicken fillet in seasoned flour coating|Deep fry for 6-7 minutes until internal temp reaches 74°C|Toast brioche buns on buttered flat top|Layer garlic aioli, lettuce, crispy chicken fillet, and serve hot',
      'تسخين المقلاة إلى 175 مئوية|تغطية فيليه الدجاج بخليط الطحين المتبل|القلي لمدة 6-7 دقائق حتى النضج التام|تحميص خبز البريوش بالزبدة|وضع صلصة الثوم والخس وفيليه الدجاج والتقديم ساخناً',
      'Chicken Breast',
      '0.2',
      'kg',
      'Flour',
      '1/2',
      'kg',
      '',
      '',
      '',
      '',
      '',
      '',
      'Crispy Chicken Burger',
      'Burgers, Fast Food',
      'gluten',
      'https://example.com/chicken_burger.jpg',
      'yes',
    ].map(TextCellValue.new).toList());
    recSheet.appendRow([
      'Tomato Pomodoro Pasta',
      'باستا الطماطم بومودورو',
      'Classic Italian pasta tossed in slow-cooked tomato garlic pomodoro',
      'باستا إيطالية كلاسيكية بصلصة الطماطم والثوم المطهوة ببطء',
      'easy',
      '20',
      '1 plate',
      '2 servings',
      'yes',
      'Bring salted water to a rolling boil and cook pasta al dente (8 mins)',
      'Sauté minced garlic in extra virgin olive oil over medium heat',
      'Add crushed fresh tomatoes and simmer for 12 minutes until thickened',
      'Toss drained pasta directly into pomodoro sauce with torn basil',
      'Plate with fresh ground black pepper and extra virgin olive oil drizzle',
      '',
      'سلق الباستا في ماء مملح حتى تنضج (8 دقائق)|تشويح الثوم المفروم بزيت الزيتون البكر|إضافة الطماطم والطهي لمدة 12 دقيقة حتى تتكثف الصلصة|خلط الباستا مع الصلصة وأوراق الريحان|التقديم مع رشة فلفل أسود وزيت زيتون',
      'Tomato',
      '1/4',
      'kg',
      'Flour',
      '0.15',
      'kg',
      '',
      '',
      '',
      '',
      '',
      '',
      'Tomato Pasta',
      'Pasta, Italian, Vegetarian',
      'gluten',
      'https://example.com/tomato_pasta.jpg',
      'yes',
    ].map(TextCellValue.new).toList());

    // ─── Sheet 6: Menu Items Template ──────────────────────────────────────────
    final menuSheet = excel['Menu Items'];
    menuSheet.appendRow([
      'name',
      'name_ar',
      'price',
      'discounted_price',
      'category',
      'category_ar',
      'description',
      'description_ar',
      'is_available',
      'is_popular',
      'is_veg',
      'is_global',
      'sort_order',
      'calories',
      'barcode',
      'estimated_time',
      'tags',
      'linked_recipe',
      'variants',
      'allergens',
      'image_url',
    ].map(TextCellValue.new).toList());
    menuSheet.appendRow([
      'Butter Chicken',
      'دجاج بالزبدة',
      '38.00',
      '34.00',
      'Mains',
      'الأطباق الرئيسية',
      'Authentic slow-simmered butter chicken in rich aromatic gravy',
      'قطع دجاج طرية مطهوة بصلصة الطماطم الغنية بالزبدة والكريمة والتوابل العطرية',
      'yes',
      'true',
      'no',
      'yes',
      '1',
      '620',
      '6281001122331',
      '20-25',
      'Popular, Chef Special',
      'Butter Chicken',
      'Half:22.00|Full:38.00',
      'dairy',
      'https://example.com/butter_chicken.jpg',
    ].map(TextCellValue.new).toList());
    menuSheet.appendRow([
      'Crispy Chicken Burger',
      'برجر دجاج مقرمش',
      '24.00',
      '',
      'Burgers',
      'البرجر',
      'Golden crunchy chicken fillet burger with house secret sauce and brioche bun',
      'فيليه دجاج مقرمش ذهبي مع صلصة المطعم السرية وخبز البريوش الطازج',
      'yes',
      'true',
      'no',
      'yes',
      '2',
      '550',
      '6281001122332',
      '15',
      'Best Seller, Crispy',
      'Crispy Chicken Burger',
      'Single:24.00|Meal with Fries:32.00',
      'gluten',
      'https://example.com/chicken_burger.jpg',
    ].map(TextCellValue.new).toList());
    menuSheet.appendRow([
      'Tomato Pasta',
      'باستا الطماطم الإيطالية',
      '14.50',
      '',
      'Mains',
      'الأطباق الرئيسية',
      'Fresh homemade pasta tossed in slow-cooked tomato pomodoro',
      'باستا إيطالية طازجة مع صلصة الطماطم الكلاسيكية المطهوة ببطء مع الريحان والثوم',
      'yes',
      'true',
      'yes',
      'yes',
      '3',
      '450',
      '6281001122333',
      '20',
      'Healthy, Vegetarian',
      'Tomato Pomodoro Pasta',
      'Small:10.00|Regular:14.50|Large:18.00',
      'gluten',
      'https://example.com/tomato_pasta.jpg',
    ].map(TextCellValue.new).toList());
    menuSheet.appendRow([
      'Mineral Water (500ml)',
      'مياه معدنية طبيعية (500 مل)',
      '3.00',
      '',
      'Beverages',
      'المشروبات',
      'Pure refreshing natural mineral water',
      'مياه معدنية نقية ومنعشة معبأة من ينابيع طبيعية',
      'yes',
      'false',
      'yes',
      'yes',
      '4',
      '0',
      '6281001122334',
      '1',
      'Beverage, Zero Calorie',
      '',
      '',
      '',
      'https://example.com/mineral_water.jpg',
    ].map(TextCellValue.new).toList());

    // ─── Sheet 7: Format Examples ──────────────────────────────────────────────
    final exampleSheet = excel['Format Examples'];
    exampleSheet.appendRow([TextCellValue('ENTITY'), TextCellValue('FIELD'), TextCellValue('EXAMPLE VALUE'), TextCellValue('EXPLANATION')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('name_ar'), TextCellValue('دجاج بالزبدة'), TextCellValue('Arabic item name for bilingual receipts and POS display')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('description_ar'), TextCellValue('قطع دجاج طرية بصلصة الزبدة'), TextCellValue('Arabic description for online menu and customer displays')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('category_ar'), TextCellValue('الأطباق الرئيسية'), TextCellValue('Arabic category name auto-created into menu_categories')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('discounted_price'), TextCellValue('34.00'), TextCellValue('Promotional sale price (optional, must be positive number)')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('barcode'), TextCellValue('6281001122331'), TextCellValue('Barcode for handheld scanner POS checkout')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('is_global'), TextCellValue('yes'), TextCellValue('Whether item is available across all branches (default yes)')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('calories'), TextCellValue('0 (or positive int)'), TextCellValue('Calories count per serving. 0 is valid for water, zero-calorie drinks, etc.')]);
    exampleSheet.appendRow([TextCellValue('Ingredients'), TextCellValue('name_ar'), TextCellValue('طماطم طازجة'), TextCellValue('Arabic ingredient name for procurement and stock reports')]);
    exampleSheet.appendRow([TextCellValue('Ingredients'), TextCellValue('is_perishable'), TextCellValue('yes / true / 1'), TextCellValue('Auto-infers true if expiry/shelf life/lot number is present')]);
    exampleSheet.appendRow([TextCellValue('Ingredients'), TextCellValue('expiry_date'), TextCellValue('2026-12-31'), TextCellValue('Accepts YYYY-MM-DD, DD/MM/YYYY, or Excel date cells')]);
    exampleSheet.appendRow([TextCellValue('Ingredients'), TextCellValue('shelf_life_hours'), TextCellValue('48'), TextCellValue('Perishable shelf life in hours for freshly prepared batches')]);
    exampleSheet.appendRow([TextCellValue('Ingredients'), TextCellValue('storage_temp'), TextCellValue('chilled'), TextCellValue('ambient, chilled, frozen, dry (aliases auto-mapped)')]);
    exampleSheet.appendRow([TextCellValue('Ingredients'), TextCellValue('yield_percent'), TextCellValue('92'), TextCellValue('Percentage usable after prep (used in recipe costing formula)')]);
    exampleSheet.appendRow([TextCellValue('Ingredients'), TextCellValue('lot_number'), TextCellValue('LOT-CHK-884'), TextCellValue('Batch code initialized directly into FEFO deduction engine')]);
    exampleSheet.appendRow([TextCellValue('Ingredients'), TextCellValue('purchase_unit'), TextCellValue('box'), TextCellValue('Order pack unit (e.g. box of 15 kg)')]);
    exampleSheet.appendRow([TextCellValue('Recipes'), TextCellValue('name_ar'), TextCellValue('دجاج بالزبدة'), TextCellValue('Arabic recipe name for kitchen display and SOPs')]);
    exampleSheet.appendRow([TextCellValue('Recipes'), TextCellValue('instructions_ar'), TextCellValue('طهي بالزبدة|إضافة الصلصة'), TextCellValue('Arabic preparation steps (pipe-separated or newline)')]);
    exampleSheet.appendRow([TextCellValue('Recipes'), TextCellValue('step_1 .. step_5'), TextCellValue('Marinate chicken in yogurt'), TextCellValue('Individual step columns. Up to 50 steps supported.')]);
    exampleSheet.appendRow([TextCellValue('Recipes'), TextCellValue('instructions'), TextCellValue('Boil pasta|Make sauce|Mix'), TextCellValue('Or combine steps with pipe (|), newline (Alt+Enter), or numbered (1. 2.)')]);
    exampleSheet.appendRow([TextCellValue('Recipes'), TextCellValue('ingredient_qty_1'), TextCellValue('1/2 or 0.5'), TextCellValue('Supports fractions (1/2, 3/4, 1 1/2) and decimals (0.25). Up to 50 ingredients.')]);
    exampleSheet.appendRow([TextCellValue('Recipes'), TextCellValue('linked_menu_item'), TextCellValue('Butter Chicken'), TextCellValue('Links recipe to menu item for POS stock deduction')]);
    exampleSheet.appendRow([TextCellValue('Staff'), TextCellValue('name_ar'), TextCellValue('جون دو'), TextCellValue('Arabic staff name for employee directory and bilingual ID cards')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('variants'), TextCellValue('Small:8.00|Large:16.00'), TextCellValue('Pipe-separated Name:Price pairs')]);
    exampleSheet.appendRow([TextCellValue('Menu Items'), TextCellValue('linked_recipe'), TextCellValue('Butter Chicken'), TextCellValue('Name of recipe in Recipes sheet or Firestore')]);

    final bytes = excel.encode();
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException('Unable to generate sample workbook.');
    }
    return Uint8List.fromList(bytes);
  }

  /// Builds a dedicated standalone Recipe template Excel workbook with full
  /// step-by-step instructions, fractional/decimal quantity parsing, and format guide.
  static Future<Uint8List> buildRecipeSampleWorkbookBytes() async {
    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null) {
      excel.rename(defaultSheet, 'Instructions');
    }

    // ─── Sheet 1: Instructions ────────────────────────────────────────────────
    final instructions = excel['Instructions'];
    instructions.appendRow([TextCellValue('Zayka Recipe Bulk Upload Template (Standard Operating Procedures)')]);
    instructions.appendRow([TextCellValue('')]);
    instructions.appendRow([TextCellValue('1. Fill in the "Recipes" sheet with your dish specifications.')]);
    instructions.appendRow([TextCellValue('2. Required fields: name, ingredient_name_1, ingredient_qty_1, ingredient_unit_1.')]);
    instructions.appendRow([TextCellValue('3. Bilingual Support: Use name_ar, description_ar, and instructions_ar for bilingual kitchen displays and standard operating procedures (SOPs).')]);
    instructions.appendRow([TextCellValue('4. Preparation Steps:')]);
    instructions.appendRow([TextCellValue('   - Format A (Recommended): Use separate columns: step_1, step_2, step_3, step_4, step_5...')]);
    instructions.appendRow([TextCellValue('   - Format B: Use the "instructions" column with steps separated by pipe (|), newline (Alt+Enter), or numbers (1. 2. 3.)')]);
    instructions.appendRow([TextCellValue('   - Arabic Format: Use "instructions_ar" with steps separated by pipe (|) or newline.')]);
    instructions.appendRow([TextCellValue('5. Ingredient Quantities: Supports decimals (0.25, 1.5) and fractions (1/2, 1/4, 3/4, 1 1/2).')]);
    instructions.appendRow([TextCellValue('6. Cross-Linking: Ingredient names must match existing ingredients in Firestore to track inventory.')]);
    instructions.appendRow([TextCellValue('7. Linked Menu Item: Enter the dish name to connect this recipe directly to POS sales.')]);
    instructions.appendRow([TextCellValue('8. Multi-Branch: Leave is_global = yes to share across all branches, or specify branch_ids.')]);

    // ─── Sheet 2: Accepted Values ──────────────────────────────────────────────
    final accepted = excel['Accepted Values'];
    accepted.appendRow([TextCellValue('Field'), TextCellValue('Accepted Values / Formats')]);
    accepted.appendRow([
      TextCellValue('name_ar'),
      TextCellValue('Arabic recipe name (e.g. دجاج بالزبدة, برجر دجاج مقرمش)'),
    ]);
    accepted.appendRow([
      TextCellValue('description_ar'),
      TextCellValue('Arabic recipe description for chef notes and displays'),
    ]);
    accepted.appendRow([
      TextCellValue('instructions_ar'),
      TextCellValue('Arabic preparation steps separated by pipe (|) or newline (Alt+Enter)'),
    ]);
    accepted.appendRow([
      TextCellValue('difficulty'),
      TextCellValue('easy, medium, hard'),
    ]);
    accepted.appendRow([
      TextCellValue('units'),
      TextCellValue(IngredientModel.units.join(', ')),
    ]);
    accepted.appendRow([
      TextCellValue('quantities'),
      TextCellValue('Decimals: 0.1, 0.25, 0.5, 1.0, 2.5 | Fractions: 1/4, 1/3, 1/2, 2/3, 3/4, 1 1/2'),
    ]);
    accepted.appendRow([
      TextCellValue('step columns'),
      TextCellValue('step_1, step_2, step_3 ... step_50'),
    ]);
    accepted.appendRow([
      TextCellValue('instructions cell'),
      TextCellValue('Pipe-separated: Step 1|Step 2|Step 3 OR newline-separated (Alt+Enter in Excel)'),
    ]);
    accepted.appendRow([
      TextCellValue('booleans'),
      TextCellValue('yes/no, true/false, 1/0'),
    ]);

    // ─── Sheet 3: Recipes Template ─────────────────────────────────────────────
    final recSheet = excel['Recipes'];
    recSheet.appendRow([
      'name',
      'name_ar',
      'description',
      'description_ar',
      'difficulty',
      'prep_time_minutes',
      'serving_size',
      'yield',
      'is_global',
      'step_1',
      'step_2',
      'step_3',
      'step_4',
      'step_5',
      'instructions',
      'instructions_ar',
      'ingredient_name_1',
      'ingredient_qty_1',
      'ingredient_unit_1',
      'ingredient_name_2',
      'ingredient_qty_2',
      'ingredient_unit_2',
      'ingredient_name_3',
      'ingredient_qty_3',
      'ingredient_unit_3',
      'ingredient_name_4',
      'ingredient_qty_4',
      'ingredient_unit_4',
      'linked_menu_item',
      'category_tags',
      'allergen_tags',
      'image_url',
      'is_active',
    ].map(TextCellValue.new).toList());
    recSheet.appendRow([
      'Butter Chicken',
      'دجاج بالزبدة',
      'Authentic slow-simmered butter chicken in rich aromatic gravy',
      'دجاج بالزبدة الهندي الأصيل مطهو ببطء في مرق عطري غني',
      'medium',
      '25',
      '1 bowl (350g)',
      '4 servings',
      'yes',
      'Marinate chicken breast cubes in yogurt and spices for 1 hour',
      'Sear marinated chicken pieces in butter until golden brown',
      'Simmer tomato puree, cream, and garam masala for 15 minutes',
      'Combine chicken with sauce and simmer on low heat for 10 minutes',
      'Garnish with fresh cream and coriander leaves before serving',
      '',
      'نقع قطع الدجاج بالزبادي والبهارات لمدة ساعة|تشويح الدجاج بالزبدة حتى يكتسب لوناً ذهبياً|طهي معجون الطماطم والكريمة والتوابل لمدة 15 دقيقة|خلط الدجاج مع المرق والطهي على نار هادئة|التزيين بالكريمة والكزبرة الطازجة',
      'Chicken Breast',
      '0.5',
      'kg',
      'Tomato',
      '0.3',
      'kg',
      'Flour',
      '0.05',
      'kg',
      '',
      '',
      '',
      'Butter Chicken',
      'Mains, Indian, Chef Special',
      'dairy',
      'https://example.com/butter_chicken.jpg',
      'yes',
    ].map(TextCellValue.new).toList());
    recSheet.appendRow([
      'Crispy Chicken Burger',
      'برجر دجاج مقرمش',
      'Golden crunchy chicken fillet burger with house secret sauce',
      'برجر فيليه دجاج مقرمش مع صلصة المطعم الخاصة وخبز البريوش',
      'easy',
      '15',
      '1 burger',
      '1 serving',
      'yes',
      '',
      '',
      '',
      '',
      '',
      'Preheat deep fryer to 175°C|Dredge chicken fillet in seasoned flour coating|Deep fry for 6-7 minutes until internal temp reaches 74°C|Toast brioche buns on buttered flat top|Layer garlic aioli, lettuce, crispy chicken fillet, and serve hot',
      'تسخين المقلاة إلى 175 مئوية|تغطية فيليه الدجاج بخليط الطحين المتبل|القلي لمدة 6-7 دقائق حتى النضج التام|تحميص خبز البريوش بالزبدة|وضع صلصة الثوم والخس وفيليه الدجاج والتقديم ساخناً',
      'Chicken Breast',
      '0.2',
      'kg',
      'Flour',
      '1/2',
      'kg',
      '',
      '',
      '',
      '',
      '',
      '',
      'Crispy Chicken Burger',
      'Burgers, Fast Food',
      'gluten',
      'https://example.com/chicken_burger.jpg',
      'yes',
    ].map(TextCellValue.new).toList());
    recSheet.appendRow([
      'Tomato Pomodoro Pasta',
      'باستا الطماطم بومودورو',
      'Classic Italian pasta tossed in slow-cooked tomato garlic pomodoro',
      'باستا إيطالية كلاسيكية بصلصة الطماطم والثوم المطهوة ببطء',
      'easy',
      '20',
      '1 plate',
      '2 servings',
      'yes',
      'Bring salted water to a rolling boil and cook pasta al dente (8 mins)',
      'Sauté minced garlic in extra virgin olive oil over medium heat',
      'Add crushed fresh tomatoes and simmer for 12 minutes until thickened',
      'Toss drained pasta directly into pomodoro sauce with torn basil',
      'Plate with fresh ground black pepper and extra virgin olive oil drizzle',
      '',
      'سلق الباستا في ماء مملح حتى تنضج (8 دقائق)|تشويح الثوم المفروم بزيت الزيتون البكر|إضافة الطماطم والطهي لمدة 12 دقيقة حتى تتكثف الصلصة|خلط الباستا مع الصلصة وأوراق الريحان|التقديم مع رشة فلفل أسود وزيت زيتون',
      'Tomato',
      '1/4',
      'kg',
      'Flour',
      '0.15',
      'kg',
      '',
      '',
      '',
      '',
      '',
      '',
      'Tomato Pasta',
      'Pasta, Italian, Vegetarian',
      'gluten',
      'https://example.com/tomato_pasta.jpg',
      'yes',
    ].map(TextCellValue.new).toList());

    // ─── Sheet 4: Format Examples ──────────────────────────────────────────────
    final exampleSheet = excel['Format Examples'];
    exampleSheet.appendRow([TextCellValue('FIELD'), TextCellValue('EXAMPLE VALUE'), TextCellValue('EXPLANATION')]);
    exampleSheet.appendRow([TextCellValue('name_ar'), TextCellValue('دجاج بالزبدة'), TextCellValue('Arabic recipe name for kitchen display and SOPs')]);
    exampleSheet.appendRow([TextCellValue('description_ar'), TextCellValue('دجاج بالزبدة مطهو في مرق عطري'), TextCellValue('Arabic recipe description for chef and prep notes')]);
    exampleSheet.appendRow([TextCellValue('instructions_ar'), TextCellValue('نقع الدجاج|طهي بالزبدة|إضافة الصلصة'), TextCellValue('Arabic preparation steps (pipe-separated or newline)')]);
    exampleSheet.appendRow([TextCellValue('step_1 .. step_5'), TextCellValue('Marinate chicken in yogurt'), TextCellValue('Individual step columns. Automatically trimmed and ordered.')]);
    exampleSheet.appendRow([TextCellValue('instructions'), TextCellValue('Boil pasta|Make sauce|Mix'), TextCellValue('Pipe-separated or newline-separated step instructions in single cell.')]);
    exampleSheet.appendRow([TextCellValue('ingredient_qty_1'), TextCellValue('1/2 or 0.5'), TextCellValue('Supports fractions (1/4, 1/2, 3/4, 1 1/2) and decimals (0.25).')]);
    exampleSheet.appendRow([TextCellValue('yield'), TextCellValue('4 servings'), TextCellValue('Batch yield or portion output.')]);
    exampleSheet.appendRow([TextCellValue('linked_menu_item'), TextCellValue('Butter Chicken'), TextCellValue('Connects to menu item for POS deduction.')]);

    final bytes = excel.encode();
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException('Unable to generate recipe sample workbook.');
    }
    return Uint8List.fromList(bytes);
  }
}

