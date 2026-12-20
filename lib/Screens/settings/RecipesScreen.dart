import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:image_picker/image_picker.dart';
import 'package:firebase_storage/firebase_storage.dart';
import '../../main.dart';
import '../../Models/RecipeModel.dart';
import '../../Models/IngredientModel.dart';
import '../../services/ingredients/recipe_service.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../services/ingredients/recipe_validation_service.dart';
import '../../services/inventory/inventory_branch_query_helper.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/AppCachedImage.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../utils/currency_formatter.dart';
import '../../theme/app_theme_tokens.dart';
import '../../Widgets/Permissions.dart';
import '../inventory/bulk_upload_studio.dart';
import '../../services/inventory/bulk_import_service.dart';

class RecipesScreen extends StatefulWidget {
  const RecipesScreen({super.key});

  @override
  State<RecipesScreen> createState() => _RecipesScreenState();
}

class _RecipesScreenState extends State<RecipesScreen> {
  late final RecipeService _recipeService;
  bool _serviceInitialized = false;
  String _searchQuery = '';
  bool _isRecalculating = false;
  Stream<List<RecipeModel>>? _recipesStream;
  String? _streamKey;

  Stream<List<RecipeModel>> _getRecipesStream(
    List<String> branchIds,
    bool isSuperAdmin,
  ) {
    final sorted = List<String>.from(branchIds)..sort();
    final key = '${sorted.join('|')}::$isSuperAdmin';
    if (_recipesStream == null || _streamKey != key) {
      _streamKey = key;
      _recipesStream = _recipeService.streamRecipes(
        branchIds,
        isSuperAdmin: isSuperAdmin,
      );
    }
    return _recipesStream!;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _recipeService = Provider.of<RecipeService>(context, listen: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final colors = context.appColors;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          _buildHeader(context, userScope, branchIds),
          Expanded(
            child: StreamBuilder<List<RecipeModel>>(
              stream: _getRecipesStream(
                branchIds,
                userScope.isSuperAdmin,
              ),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const SingleChildScrollView(
                    padding: EdgeInsets.all(20),
                    child: QoreListCardSkeleton(count: 6, padding: EdgeInsets.zero),
                  );
                }
                if (snapshot.hasError) {
                  LargeScreenErrorState.logTechnical(
                    'RecipesScreen.recipesStream',
                    snapshot.error,
                  );
                  return _buildError(
                    'Refresh Recipes. If the list still does not load, contact an admin.',
                  );
                }
                final all = snapshot.data ?? [];
                final filtered = _searchQuery.isEmpty
                    ? all
                    : all.where((r) {
                        final q = _searchQuery;
                        if (r.name.toLowerCase().contains(q) ||
                            (r.nameAr != null &&
                                r.nameAr!.toLowerCase().contains(q))) {
                          return true;
                        }
                        if (r.categoryTags
                            .any((t) => t.toLowerCase().contains(q))) {
                          return true;
                        }
                        if (r.linkedMenuItemName
                                ?.toLowerCase()
                                .contains(q) ==
                            true) {
                          return true;
                        }
                        if (r.ingredients.any(
                            (l) => l.ingredientName.toLowerCase().contains(q))) {
                          return true;
                        }
                        return false;
                      }).toList();
                if (filtered.isEmpty) {
                  return _buildEmpty();
                }
                return _buildList(filtered, userScope, branchIds);
              },
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openForm(context, userScope, branchIds),
        backgroundColor: colors.primary,
        foregroundColor: colors.onPrimary,
        icon: const Icon(Icons.add),
        label: const Text('Add Recipe'),
        elevation: 4,
      ),
    );
  }

  // ─── HEADER (search + Recalculate All Costs) ───────────────────────────────

  Widget _buildHeader(
    BuildContext context,
    UserScopeService userScope,
    List<String> branchIds,
  ) {
    final colors = context.appColors;
    final canManage = userScope.can(Permissions.canManageInventory);

    return Container(
      color: colors.surface,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        children: [
          // Search
          TextField(
            decoration: InputDecoration(
              hintText: 'Search recipes, tags, ingredients…',
              hintStyle:
                  TextStyle(color: colors.textMuted.withValues(alpha: 0.7)),
              prefixIcon: Icon(Icons.search_rounded, color: colors.primary),
              filled: true,
              fillColor: colors.surfaceSubtle,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none),
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onChanged: (v) => setState(() => _searchQuery = v.toLowerCase()),
          ),
          if (canManage) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final userScope = context.read<UserScopeService>();
                      final branchFilter = context.read<BranchFilterService>();
                      final branchNames = <String, String>{};
                      for (final id in userScope.branchIds) {
                        branchNames[id] = branchFilter.getBranchName(id);
                      }
                      final result = await showBulkUploadStudio(
                        context,
                        service: BulkImportService(),
                        availableBranchIds: userScope.branchIds,
                        branchNames: branchNames,
                      );
                      if (result != null && mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Import complete: ${result.recipesCreated + result.recipesUpdated} recipes updated!',
                            ),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    },
                    icon: Icon(Icons.cloud_upload_rounded, size: 18, color: colors.primary),
                    label: Text(
                      'Bulk Upload Recipes',
                      style: TextStyle(fontWeight: FontWeight.w600, color: colors.primary),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: colors.primary),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isRecalculating
                        ? null
                        : () => _recalculateAll(context, branchIds),
                    icon: _isRecalculating
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: colors.primary),
                          )
                        : const Icon(Icons.calculate_outlined, size: 18),
                    label: Text(
                      _isRecalculating ? 'Recalculating…' : 'Recalculate All Costs',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.primary,
                      side: BorderSide(color: colors.primary),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // ─── RECALCULATE ───────────────────────────────────────────────────────────

  Future<void> _recalculateAll(
      BuildContext context, List<String> branchIds) async {
    setState(() => _isRecalculating = true);
    try {
      final count = await _recipeService.recalculateAllCosts(branchIds);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('✓ Updated costs for $count recipe(s).'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (context.mounted) {
        showAppErrorDialog(context, e);
      }
    } finally {
      if (context.mounted) setState(() => _isRecalculating = false);
    }
  }

  // ─── LIST ──────────────────────────────────────────────────────────────────

  Widget _buildList(
    List<RecipeModel> recipes,
    UserScopeService userScope,
    List<String> branchIds,
  ) {
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: recipes.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (ctx, i) => _RecipeCard(
        recipe: recipes[i],
        onEdit: () =>
            _openForm(ctx, userScope, branchIds, existing: recipes[i]),
        onDelete: () => _confirmDelete(ctx, recipes[i]),
      ),
    );
  }

  // ─── FORM OPENER ───────────────────────────────────────────────────────────

  void _openForm(
    BuildContext context,
    UserScopeService userScope,
    List<String> branchIds, {
    RecipeModel? existing,
  }) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _RecipeFormSheet(
        existing: existing,
        branchIds: branchIds,
        service: _recipeService,
      ),
    );
  }

  // ─── DELETE ────────────────────────────────────────────────────────────────

  Future<void> _confirmDelete(BuildContext ctx, RecipeModel recipe) async {
    final colors = ctx.appColors;
    final confirm = await showDialog<bool>(
      context: ctx,
      builder: (_) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.border),
        ),
        title:
            Text('Delete Recipe?', style: TextStyle(color: colors.textPrimary)),
        content: Text(
          '"${recipe.name}" will be deactivated and hidden from all screens.',
          style: TextStyle(color: colors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: colors.textMuted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true && ctx.mounted) {
      try {
        await _recipeService.deleteRecipe(recipe.id);
        if (ctx.mounted) {
          ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
            content: Text('"${recipe.name}" deleted.'),
            backgroundColor: Colors.green,
          ));
        }
      } catch (e) {
        if (ctx.mounted) {
          showAppErrorDialog(ctx, e);
        }
      }
    }
  }

  // ─── EMPTY / ERROR ─────────────────────────────────────────────────────────

  Widget _buildEmpty() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.menu_book_outlined, size: 72, color: Colors.grey[300]),
          const SizedBox(height: 16),
          Text(
            _searchQuery.isNotEmpty ? 'No recipes found' : 'No recipes yet',
            style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: Theme.of(context)
                    .textTheme
                    .bodyLarge
                    ?.color
                    ?.withValues(alpha: 0.8)),
          ),
          const SizedBox(height: 8),
          Text(
            _searchQuery.isNotEmpty
                ? 'Try a different search.'
                : 'Tap + to add your first recipe.',
            style: TextStyle(
                color: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.color
                    ?.withValues(alpha: 0.5),
                fontSize: 14),
          ),
        ],
      ),
    );
  }

  Widget _buildError(String msg) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 48, color: Colors.red),
            const SizedBox(height: 12),
            const Text('Failed to load recipes',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(msg,
                style: const TextStyle(color: Colors.red, fontSize: 13),
                textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// RECIPE CARD
// ─────────────────────────────────────────────────────────────────────────────

class _RecipeCard extends StatelessWidget {
  final RecipeModel recipe;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _RecipeCard({
    required this.recipe,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final r = recipe;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final glassBorder = isDark
        ? const Color(0xFF3C4043).withValues(alpha: 0.15)
        : Colors.black.withValues(alpha: 0.06);
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: 0.25)
                : Colors.black.withValues(alpha: 0.06),
            blurRadius: 32,
            spreadRadius: -4,
            offset: const Offset(0, 12),
          ),
        ],
        border: Border.all(color: glassBorder, width: 1),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onEdit,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                // Thumbnail
                _buildThumbnail(context, r),
                const SizedBox(width: 14),
                // Info
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  r.name,
                                  style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.bold,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyLarge
                                          ?.color),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (r.nameAr != null && r.nameAr!.isNotEmpty) ...[
                                  const SizedBox(height: 1),
                                  Text(
                                    r.nameAr!,
                                    textDirection: TextDirection.rtl,
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: Theme.of(context)
                                            .textTheme
                                            .bodyMedium
                                            ?.color
                                            ?.withValues(alpha: 0.55)),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (r.isGlobal)
                            Container(
                              margin: const EdgeInsets.only(left: 6),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.blue.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                    color: Colors.blue.withValues(alpha: 0.3)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.public,
                                      size: 10, color: Colors.blue.shade600),
                                  const SizedBox(width: 3),
                                  Text(
                                    'Global',
                                    style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.blue.shade700),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          _difficultyChip(r.difficultyLevel),
                          const SizedBox(width: 8),
                          if (r.prepTimeMinutes > 0)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.timer_outlined,
                                    size: 13,
                                    color: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.color
                                        ?.withValues(alpha: 0.6)),
                                const SizedBox(width: 3),
                                Text('${r.prepTimeMinutes} min',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: Theme.of(context)
                                            .textTheme
                                            .bodyMedium
                                            ?.color
                                            ?.withValues(alpha: 0.6))),
                              ],
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(Icons.blender_outlined,
                              size: 13, color: Colors.grey[500]),
                          const SizedBox(width: 3),
                          Text('${r.ingredients.length} ingredient(s)',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.color
                                      ?.withValues(alpha: 0.6))),
                          const Spacer(),
                          // Total cost badge
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.green.shade50,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(color: Colors.green.shade200),
                            ),
                            child: Text(
                              CurrencyFormatter.format(r.totalCost),
                              style: TextStyle(
                                  color: Colors.green.shade700,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                      // Category tags
                      if (r.categoryTags.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 4,
                          children: r.categoryTags
                              .map((t) => _tagChip(context, t))
                              .toList(),
                        ),
                      ],
                      // Linked menu item
                      if (r.linkedMenuItemName != null) ...[
                        const SizedBox(height: 6),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.restaurant_menu_outlined,
                                size: 12,
                                color: Theme.of(context).colorScheme.primary),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                r.linkedMenuItemName!,
                                style: TextStyle(
                                    fontSize: 11,
                                    color:
                                        Theme.of(context).colorScheme.primary,
                                    fontWeight: FontWeight.w600),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                // Actions
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(Icons.edit_outlined,
                          size: 20,
                          color: Theme.of(context).colorScheme.primary),
                      onPressed: onEdit,
                      visualDensity: VisualDensity.compact,
                    ),
                    IconButton(
                      icon: Icon(Icons.delete_outline,
                          size: 20, color: Colors.red.shade400),
                      onPressed: onDelete,
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnail(BuildContext context, RecipeModel r) {
    final url = r.photoUrls.firstOrNull;
    final primary = Theme.of(context).colorScheme.primary;
    return AppCachedImage(
      imageUrl: url,
      width: 60,
      height: 60,
      borderRadius: BorderRadius.circular(12),
      fallbackIcon: Icons.menu_book_outlined,
      fallbackColor: primary,
      backgroundColor: primary.withValues(alpha: 0.08),
      fallbackIconSize: 28,
    );
  }

  Widget _difficultyChip(String level) {
    final colors = {
      'easy': [Colors.green.shade50, Colors.green.shade700],
      'medium': [Colors.orange.shade50, Colors.orange.shade700],
      'hard': [Colors.red.shade50, Colors.red.shade700],
    };
    final c = colors[level] ?? [Colors.grey.shade100, Colors.grey.shade700];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration:
          BoxDecoration(color: c[0], borderRadius: BorderRadius.circular(20)),
      child: Text(RecipeModel.difficultyLabel(level),
          style: TextStyle(
              color: c[1], fontSize: 11, fontWeight: FontWeight.bold)),
    );
  }

  Widget _tagChip(BuildContext context, String tag) {
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
          color: primary.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(20)),
      child: Text(tag,
          style: TextStyle(
              color: primary, fontSize: 10, fontWeight: FontWeight.w600)),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ADD / EDIT FORM SHEET
// ─────────────────────────────────────────────────────────────────────────────

class _RecipeFormSheet extends StatefulWidget {
  final RecipeModel? existing;
  final List<String> branchIds;
  final RecipeService service;

  const _RecipeFormSheet({
    required this.existing,
    required this.branchIds,
    required this.service,
  });

  @override
  State<_RecipeFormSheet> createState() => _RecipeFormSheetState();
}

class _RecipeFormSheetState extends State<_RecipeFormSheet> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtr = TextEditingController();
  final _nameArCtr = TextEditingController();
  final _descCtr = TextEditingController();
  final _prepTimeCtr = TextEditingController();
  final _yieldCtr = TextEditingController();
  final _servingSizeCtr = TextEditingController();

  late String _difficultyLevel;
  late List<String> _categoryTags;
  late List<String> _allergenTags;
  late List<RecipeIngredientLine> _ingredientLines;
  late List<String> _instructions;
  late bool _isActive;
  late bool _isGlobal; // ✅ Apply to All Branches

  final List<Uint8List> _newPhotoBytes = [];
  List<String> _existingPhotoUrls = [];
  bool _isLoading = false;
  double _liveCost = 0.0;

  String? _linkedMenuItemId;
  String? _linkedMenuItemName;

  // For menu item search
  List<Map<String, dynamic>> _allMenuItems = [];
  bool _loadingMenuItems = true;
  bool _menuItemLoadError = false;

  List<IngredientModel> _allIngredients = [];
  bool _loadingIngredients = true;
  late final IngredientService _ingredientService;
  bool _serviceInitialized = false;

  final _imagePicker = ImagePicker();
  final Map<int, TextEditingController> _ingredientQtyControllers = {};
  final Map<int, TextEditingController> _instructionControllers = {};

  static const List<String> _standardUnits = [
    'kg',
    'g',
    'L',
    'ml',
    'pieces',
    'dozen',
    'bunch',
    'tbsp',
    'tsp',
    'cup',
    'pinch',
    'box',
    'pkt',
    'oz',
    'lb',
    'gal',
    'quart',
    'pint',
  ];

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameCtr.text = e?.name ?? '';
    _nameArCtr.text = e?.nameAr ?? '';
    _descCtr.text = e?.description ?? '';
    _prepTimeCtr.text = e?.prepTimeMinutes.toString() ?? '';
    _yieldCtr.text = e?.yield_ ?? '';
    _servingSizeCtr.text = e?.servingSize ?? '';
    _difficultyLevel = e?.difficultyLevel ?? 'easy';
    _categoryTags = List.from(e?.categoryTags ?? []);
    _allergenTags = List.from(e?.allergenTags ?? []);
    _ingredientLines = List.from(e?.ingredients ?? []);
    _instructions =
        List.from(e?.instructions.isNotEmpty == true ? e!.instructions : ['']);
    _isActive = e?.isActive ?? true;
    _isGlobal = e?.isGlobal ?? false;
    _existingPhotoUrls = List.from(e?.photoUrls ?? []);
    _liveCost = e?.totalCost ?? 0.0;
    _linkedMenuItemId = e?.linkedMenuItemId;
    _linkedMenuItemName = e?.linkedMenuItemName;

    _loadMenuItems();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _ingredientService =
          Provider.of<IngredientService>(context, listen: false);
      _loadIngredients();
    }
  }

  Future<void> _loadIngredients() async {
    try {
      final stream = _ingredientService.streamAllIngredients(widget.branchIds);
      final snap = await stream.first;
      if (mounted) {
        setState(() {
          _allIngredients = snap;
          _loadingIngredients = false;
        });
        _recalcLiveCost();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingIngredients = false;
        });
      }
    }
  }

  Future<void> _loadMenuItems() async {
    try {
      // Filter menu items to current branch only
      if (widget.branchIds.isEmpty) {
        if (mounted) {
          setState(() {
            _allMenuItems = [];
            _loadingMenuItems = false;
            _menuItemLoadError = false;
          });
        }
        return;
      }
      final docs = await InventoryBranchQueryHelper.getBranchDocs(
        baseQuery: FirebaseFirestore.instance.collection('menu_items'),
        branchIds: widget.branchIds,
      );
      docs.sort((a, b) => (a.data()['name'] ?? '')
          .toString()
          .toLowerCase()
          .compareTo((b.data()['name'] ?? '').toString().toLowerCase()));
      if (mounted) {
        setState(() {
          _allMenuItems = docs.map((d) => {'id': d.id, ...d.data()}).toList();
          _loadingMenuItems = false;
          _menuItemLoadError = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingMenuItems = false;
          _menuItemLoadError = true;
        });
      }
    }
  }

  void _recalcLiveCost() {
    double cost = 0.0;
    for (final line in _ingredientLines) {
      final ingredient =
          _allIngredients.where((i) => i.id == line.ingredientId).firstOrNull;
      if (ingredient != null) {
        double qty = line.quantity;
        final lineUnit = line.unit.trim();
        final ingUnit = ingredient.unit.trim();
        if (lineUnit.isNotEmpty && ingUnit.isNotEmpty && lineUnit != ingUnit) {
          final converted =
              IngredientService.convertUnit(qty, lineUnit, ingUnit);
          if (converted != null) {
            qty = converted;
          } else {
            continue;
          }
        }
        final rawYield = ingredient.yieldPercent;
        final effectiveYield =
            (rawYield > 0 && rawYield <= 100) ? rawYield / 100.0 : 1.0;
        cost += (ingredient.costPerUnit * qty) / effectiveYield;
      }
    }
    setState(() => _liveCost = cost);
  }

  IngredientModel? _ingredientForLine(RecipeIngredientLine line) {
    return _allIngredients.where((i) => i.id == line.ingredientId).firstOrNull;
  }

  bool _canConvertRecipeUnit(String fromUnit, String toUnit) {
    return IngredientService.canConvertUnit(fromUnit, toUnit);
  }

  String _preferredRecipeUnitForIngredient(
    IngredientModel ingredient,
    String currentUnit,
  ) {
    final cleanCurrent = currentUnit.trim();
    if (cleanCurrent.isNotEmpty &&
        _canConvertRecipeUnit(cleanCurrent, ingredient.unit)) {
      return cleanCurrent;
    }
    return ingredient.unit;
  }

  double _quantityForUnitChange(
    RecipeIngredientLine line,
    String nextUnit,
    IngredientModel? ingredient,
  ) {
    if (line.quantity <= 0) return line.quantity;
    final previousUnit = line.unit.trim().isNotEmpty
        ? line.unit.trim()
        : (ingredient?.unit.trim() ?? '');
    if (previousUnit.isEmpty || nextUnit.trim().isEmpty) return line.quantity;
    final converted =
        IngredientService.convertUnit(line.quantity, previousUnit, nextUnit);
    return converted ?? line.quantity;
  }

  String _formatRecipeQuantity(double value) {
    if (!value.isFinite || value <= 0) return '';
    final fixed = value.abs() >= 100
        ? value.toStringAsFixed(2)
        : value.toStringAsFixed(4);
    return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  String? _validateRecipeLinesForSave() {
    return RecipeValidationService.validateForStockControl(
      lines: _ingredientLines,
      availableIngredients: _allIngredients,
    );
  }

  List<RecipeIngredientLine> _normalizedRecipeLinesForSave() {
    return _ingredientLines
        .where((line) => line.ingredientId.trim().isNotEmpty)
        .map((line) {
      final ingredient = _ingredientForLine(line);
      return line.copyWith(
        ingredientName: ingredient?.name ?? line.ingredientName,
        unit: line.unit.trim().isNotEmpty
            ? line.unit.trim()
            : (ingredient?.unit ?? ''),
      );
    }).toList();
  }

  @override
  void dispose() {
    _nameCtr.dispose();
    _nameArCtr.dispose();
    _descCtr.dispose();
    _prepTimeCtr.dispose();
    _yieldCtr.dispose();
    _servingSizeCtr.dispose();
    for (var controller in _ingredientQtyControllers.values) {
      controller.dispose();
    }
    for (var controller in _instructionControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.existing != null;
    return DraggableScrollableSheet(
      initialChildSize: 0.95,
      maxChildSize: 0.97,
      minChildSize: 0.5,
      builder: (ctx, scrollCtrl) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: Container(
            decoration: BoxDecoration(
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF121212)
                  : Colors.white,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(24)),
            ),
        child: Column(
          children: [
            // Handle
            Container(
              margin: const EdgeInsets.only(top: 12),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2)),
            ),
            // Header + live cost
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .primary
                          .withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.menu_book_outlined,
                        color: Theme.of(context).colorScheme.primary, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isEdit ? 'Edit Recipe' : 'Add Recipe',
                          style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color:
                                  Theme.of(context).textTheme.bodyLarge?.color),
                        ),
                        Text(
                          'Total cost: QAR ${_liveCost.toStringAsFixed(2)}',
                          style: TextStyle(
                              fontSize: 13,
                              color: Colors.green.shade700,
                              fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx)),
                ],
              ),
            ),
            const Divider(height: 1),
            // Form
            Expanded(
              child: Form(
                key: _formKey,
                child: ListView(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.all(20),
                  children: [
                    _sectionLabel('Basic Info'),
                    const SizedBox(height: 12),
                    // Photos
                    _buildPhotoRow(),
                    const SizedBox(height: 16),
                    _buildTextInput(_nameCtr, 'Recipe Name',
                        required: true, icon: Icons.label_outline),
                    const SizedBox(height: 12),
                    _buildTextInput(_nameArCtr, 'Recipe Name (Arabic)',
                        hint: 'اسم الوصفة بالعربية',
                        icon: Icons.translate_outlined),
                    const SizedBox(height: 12),
                    _buildTextInput(_descCtr, 'Description',
                        maxLines: 3, icon: Icons.description_outlined),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: _buildTextInput(
                            _prepTimeCtr,
                            'Prep Time (min)',
                            icon: Icons.timer_outlined,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildSelector(
                            label: 'Difficulty',
                            value: _difficultyLevel,
                            items: RecipeModel.difficultyLevels,
                            labelFn: RecipeModel.difficultyLabel,
                            onChanged: (v) =>
                                setState(() => _difficultyLevel = v),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: _buildTextInput(_yieldCtr, 'Yield',
                              hint: 'e.g. 4 portions',
                              icon: Icons.bar_chart_outlined),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildTextInput(
                              _servingSizeCtr, 'Serving Size',
                              hint: 'e.g. 250g', icon: Icons.scale_outlined),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    // ── LINKED MENU ITEM ────────────────────────────────────
                    _sectionLabel('Linked Menu Item'),
                    const SizedBox(height: 8),
                    _buildMenuItemPicker(),
                    const SizedBox(height: 20),
                    // Category tags
                    _sectionLabel('Category Tags'),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: RecipeModel.categoryTagOptions.map((tag) {
                        final selected = _categoryTags.contains(tag);
                        return FilterChip(
                          label: Text(tag,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: selected
                                      ? Theme.of(context).colorScheme.onPrimary
                                      : Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color,
                                  fontWeight: FontWeight.w600)),
                          selected: selected,
                          showCheckmark: false,
                          onSelected: (v) => setState(() => v
                              ? _categoryTags.add(tag)
                              : _categoryTags.remove(tag)),
                          color: WidgetStateProperty.resolveWith((states) {
                            if (states.contains(WidgetState.selected)) {
                              return Theme.of(context).colorScheme.primary;
                            }
                            return Theme.of(context).colorScheme.surface;
                          }),
                          side: BorderSide(
                            color: selected
                                ? Theme.of(context).colorScheme.primary
                                : Colors.grey.shade300,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 20),

                    // Allergen tags
                    _sectionLabel('Allergen Tags'),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: RecipeModel.allergenTagOptions.map((tag) {
                        final selected = _allergenTags.contains(tag);
                        return FilterChip(
                          label: Text(tag,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: selected
                                      ? Theme.of(context).colorScheme.onPrimary
                                      : Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color,
                                  fontWeight: FontWeight.w600)),
                          selected: selected,
                          showCheckmark: false,
                          onSelected: (v) => setState(() => v
                              ? _allergenTags.add(tag)
                              : _allergenTags.remove(tag)),
                          color: WidgetStateProperty.resolveWith((states) {
                            if (states.contains(WidgetState.selected)) {
                              return Theme.of(context).colorScheme.primary;
                            }
                            return Theme.of(context).colorScheme.surface;
                          }),
                          side: BorderSide(
                            color: selected
                                ? Theme.of(context).colorScheme.primary
                                : Colors.grey.shade300,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 20),

                    // ── INGREDIENTS TABLE ───────────────────────────────────
                    Row(
                      children: [
                        _sectionLabel('Ingredients'),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: () {
                            setState(() {
                              _ingredientLines.add(
                                const RecipeIngredientLine(
                                  ingredientId: '',
                                  ingredientName: '',
                                  quantity: 1,
                                  unit: '',
                                ),
                              );
                            });
                          },
                          icon: const Icon(Icons.add, size: 16),
                          label: const Text('Add Row'),
                          style: TextButton.styleFrom(
                              foregroundColor:
                                  Theme.of(context).colorScheme.primary),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _loadingIngredients
                        ? Center(
                            child: CircularProgressIndicator(
                                color: Theme.of(context).colorScheme.primary))
                        : _buildIngredientTable(),
                    // Live cost summary
                    Container(
                      margin: const EdgeInsets.only(top: 12),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(
                        color: Colors.green.shade50,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.green.shade200),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.attach_money,
                              color: Colors.green.shade700, size: 20),
                          const SizedBox(width: 8),
                          const Text('Total Recipe Cost:',
                              style: TextStyle(fontWeight: FontWeight.w600)),
                          const Spacer(),
                          Text(
                            CurrencyFormatter.format(_liveCost),
                            style: TextStyle(
                                color: Colors.green.shade700,
                                fontWeight: FontWeight.bold,
                                fontSize: 16),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // ── INSTRUCTIONS ──────────────────────────────────────
                    Row(
                      children: [
                        _sectionLabel('Instructions'),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: () =>
                              setState(() => _instructions.add('')),
                          icon: const Icon(Icons.add, size: 16),
                          label: const Text('Add Step'),
                          style: TextButton.styleFrom(
                              foregroundColor:
                                  Theme.of(context).colorScheme.primary),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _buildInstructionsList(),

                    if (widget.existing != null) ...[
                      const SizedBox(height: 20),
                      _sectionLabel('Status'),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.grey[50],
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.grey.shade200),
                        ),
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Active',
                              style: TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w600)),
                          value: _isActive,
                          activeColor: Theme.of(context).colorScheme.primary,
                          onChanged: (v) => setState(() => _isActive = v),
                        ),
                      ),
                    ],

                    // ✅ Apply to All Branches toggle (always shown)
                    const SizedBox(height: 16),
                    _sectionLabel('Branch Scope'),
                    const SizedBox(height: 8),
                    Container(
                      decoration: BoxDecoration(
                        color: _isGlobal
                            ? Colors.blue.withValues(alpha: 0.06)
                            : Colors.grey.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _isGlobal
                              ? Colors.blue.withValues(alpha: 0.25)
                              : Colors.grey.withValues(alpha: 0.15),
                        ),
                      ),
                      child: SwitchListTile(
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 4),
                        secondary: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: (_isGlobal ? Colors.blue : Colors.grey)
                                .withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            _isGlobal ? Icons.public : Icons.store_outlined,
                            color: _isGlobal ? Colors.blue : Colors.grey,
                            size: 20,
                          ),
                        ),
                        title: Text(
                          _isGlobal ? 'All Branches' : 'Branch-Specific',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                            color: _isGlobal ? Colors.blue.shade800 : null,
                          ),
                        ),
                        subtitle: Text(
                          _isGlobal
                              ? 'This recipe is shared across all branches. New branches will inherit it automatically.'
                              : 'Only available to the current branch.',
                          style: TextStyle(
                              fontSize: 12,
                              color: _isGlobal
                                  ? Colors.blue.shade600
                                  : Colors.grey.shade600),
                        ),
                        value: _isGlobal,
                        activeColor: Colors.blue,
                        onChanged: (v) => setState(() => _isGlobal = v),
                      ),
                    ),
                    const SizedBox(height: 32),
                    // Save
                    SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: ElevatedButton(
                        onPressed: _isLoading ? null : _save,
                        style: ElevatedButton.styleFrom(
                          backgroundColor:
                              Theme.of(context).colorScheme.primary,
                          foregroundColor:
                              Theme.of(context).colorScheme.onPrimary,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                          elevation: 4,
                          shadowColor: Theme.of(context)
                              .colorScheme
                              .primary
                              .withValues(alpha: 0.4),
                        ),
                        child: _isLoading
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                    color: Colors.white, strokeWidth: 2))
                            : Text(isEdit ? 'Save Changes' : 'Add Recipe',
                                style: const TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.bold)),
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  ),
);
  }

  // ─── MENU ITEM PICKER ─────────────────────────────────────────────────────

  Widget _buildMenuItemPicker() {
    return InkWell(
      onTap: _loadingMenuItems
          ? null
          : () {
              if (_menuItemLoadError) {
                setState(() => _loadingMenuItems = true);
                _loadMenuItems();
              } else {
                _showMenuItemPickerDialog();
              }
            },
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _linkedMenuItemId != null
                ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.5)
                : Colors.grey.shade300,
            width: _linkedMenuItemId != null ? 1.5 : 1,
          ),
          boxShadow: _linkedMenuItemId != null
              ? [
                  BoxShadow(
                      color: Theme.of(context)
                          .colorScheme
                          .primary
                          .withValues(alpha: 0.05),
                      blurRadius: 8,
                      offset: const Offset(0, 2))
                ]
              : null,
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _linkedMenuItemId != null
                      ? Theme.of(context)
                          .colorScheme
                          .primary
                          .withValues(alpha: 0.3)
                      : Colors.grey.shade200,
                ),
              ),
              child: Icon(
                Icons.restaurant_menu_outlined,
                color: _linkedMenuItemId != null
                    ? Theme.of(context).colorScheme.primary
                    : Colors.grey[500],
                size: 18,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _loadingMenuItems
                  ? const Text('Loading menu items…',
                      style: TextStyle(color: Colors.grey, fontSize: 14))
                  : _menuItemLoadError
                      ? Text(
                          'Failed to load menu items. Tap to retry.',
                          style: TextStyle(
                              color: Colors.orange.shade700, fontSize: 13),
                        )
                      : Text(
                          _linkedMenuItemName ??
                              'Tap to link a menu item (optional)',
                          style: TextStyle(
                            color: _linkedMenuItemId != null
                                ? Theme.of(context).textTheme.bodyLarge?.color
                                : Colors.grey[500],
                            fontSize: 14,
                            fontWeight: _linkedMenuItemId != null
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
            ),
            if (_linkedMenuItemId != null)
              GestureDetector(
                onTap: () => setState(() {
                  _linkedMenuItemId = null;
                  _linkedMenuItemName = null;
                }),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                      color: Colors.grey[200], shape: BoxShape.circle),
                  child: const Icon(Icons.close, size: 14, color: Colors.grey),
                ),
              )
            else
              Icon(Icons.chevron_right_rounded,
                  size: 20, color: Colors.grey[400]),
          ],
        ),
      ),
    );
  }

  Future<void> _showMenuItemPickerDialog() async {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => _MenuItemPickerSheet(
        items: _allMenuItems,
        currentId: _linkedMenuItemId,
        onSelect: (id, name) {
          setState(() {
            _linkedMenuItemId = id;
            _linkedMenuItemName = name;
          });
        },
      ),
    );
  }

  // ─── INGREDIENT TABLE ──────────────────────────────────────────────────────

  Widget _buildIngredientTable() {
    if (_ingredientLines.isEmpty) {
      return GestureDetector(
        onTap: () => setState(() => _ingredientLines.add(
              const RecipeIngredientLine(
                  ingredientId: '', ingredientName: '', quantity: 1, unit: ''),
            )),
        child: Container(
          padding: const EdgeInsets.all(16),
          alignment: Alignment.center,
          decoration: BoxDecoration(
              border: Border.all(color: Colors.grey.shade300),
              borderRadius: BorderRadius.circular(12),
              color: Colors.white),
          child: Text('Tap to add ingredients',
              style: TextStyle(color: Colors.grey[400])),
        ),
      );
    }
    return Column(
      children: List.generate(_ingredientLines.length, (idx) {
        final line = _ingredientLines[idx];
        return _buildIngredientRow(idx, line);
      }),
    );
  }

  Widget _buildIngredientRow(int idx, RecipeIngredientLine line) {
    // Get or create stable controller for this row
    final qtyCtrl = _ingredientQtyControllers.putIfAbsent(idx, () {
      final ctrl = TextEditingController(
          text: line.quantity > 0 ? line.quantity.toString() : '');
      return ctrl;
    });

    // Update text if it's different but not if user is actively typing a dot
    final currentText = qtyCtrl.text;
    final modelValue = line.quantity;
    final parsedValue = double.tryParse(currentText) ?? 0.0;

    if (modelValue != parsedValue && !currentText.endsWith('.')) {
      qtyCtrl.text = _formatRecipeQuantity(modelValue);
    }

    // Find selected ingredient
    final selectedIngredient =
        _allIngredients.where((i) => i.id == line.ingredientId).firstOrNull;
    final colors = context.appColors;
    final ingredientItems = SafeDropdown.uniqueItems(
      _allIngredients.map(
        (i) => DropdownMenuItem<String>(
          value: i.id,
          child: Text(
            i.name,
            style: TextStyle(fontSize: 13, color: colors.textPrimary),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
    final safeIngredientId = SafeDropdown.value(
      line.ingredientId.isNotEmpty ? line.ingredientId : null,
      ingredientItems,
    );
    final unitItems = SafeDropdown.uniqueItems(
      _standardUnits.map(
        (unit) => DropdownMenuItem<String>(
          value: unit,
          child: Text(unit,
              style: TextStyle(fontSize: 12, color: colors.textPrimary)),
        ),
      ),
    );
    final lineUnit = line.unit.trim();
    final ingredientUnit = selectedIngredient?.unit.trim() ?? '';
    final unitToDisplay = lineUnit.isNotEmpty ? lineUnit : ingredientUnit;
    final requestedUnit = unitToDisplay.isEmpty
        ? null
        : _standardUnits.where((unit) {
            return IngredientService.unitsAreEquivalent(unit, unitToDisplay);
          }).firstOrNull;
    final safeUnit = SafeDropdown.value(
      requestedUnit,
      unitItems,
      fallback: SafeDropdown.fallbackValue(unitItems),
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          // Step number
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color:
                  Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Text('${idx + 1}',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.bold,
                    fontSize: 12)),
          ),
          const SizedBox(width: 10),
          // Ingredient dropdown
          Expanded(
            flex: 3,
            child: DropdownButtonFormField<String>(
              value: safeIngredientId,
              hint: Text('Ingredient',
                  style: TextStyle(fontSize: 13, color: colors.textMuted)),
              isExpanded: true,
              focusColor: Colors.transparent,
              dropdownColor: colors.surface,
              style: TextStyle(fontSize: 13, color: colors.textPrimary),
              icon: Icon(Icons.keyboard_arrow_down_rounded,
                  color: colors.textMuted, size: 18),
              decoration: InputDecoration(
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: colors.border)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(
                        color: Theme.of(context).colorScheme.primary,
                        width: 1.5)),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: colors.border)),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                isDense: true,
                filled: true,
                fillColor: colors.surface,
              ),
              items: ingredientItems,
              onChanged: (newId) {
                if (newId == null) return;
                final ing =
                    _allIngredients.where((i) => i.id == newId).firstOrNull;
                if (ing == null) return;
                final nextUnit = _preferredRecipeUnitForIngredient(
                  ing,
                  line.unit,
                );
                final nextQty =
                    _quantityForUnitChange(line, nextUnit, selectedIngredient);
                setState(() {
                  _ingredientLines[idx] = line.copyWith(
                    ingredientId: newId,
                    ingredientName: ing.name,
                    quantity: nextQty,
                    unit: nextUnit,
                  );
                  qtyCtrl.text = _formatRecipeQuantity(nextQty);
                  _recalcLiveCost();
                });
              },
            ),
          ),
          const SizedBox(width: 8),
          // Quantity
          SizedBox(
            width: 64,
            child: TextFormField(
              controller: qtyCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
              ],
              decoration: InputDecoration(
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: colors.border)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(
                        color: Theme.of(context).colorScheme.primary,
                        width: 1.5)),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: colors.border)),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                isDense: true,
                filled: true,
                fillColor: colors.surface,
              ),
              onChanged: (v) {
                final qty = double.tryParse(v) ?? 0;
                setState(() {
                  _ingredientLines[idx] = line.copyWith(quantity: qty);
                  _recalcLiveCost();
                });
              },
              style: TextStyle(fontSize: 13, color: colors.textPrimary),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 82,
            child: DropdownButtonFormField<String>(
              value: safeUnit,
              isExpanded: true,
              dropdownColor: colors.surface,
              style: TextStyle(fontSize: 12, color: colors.textPrimary),
              decoration: InputDecoration(
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: colors.border)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(
                        color: Theme.of(context).colorScheme.primary,
                        width: 1.5)),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: colors.border)),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                isDense: true,
                filled: true,
                fillColor: colors.surface,
              ),
              items: unitItems,
              onChanged: (nextUnit) {
                if (nextUnit == null) return;
                if (selectedIngredient != null &&
                    !_canConvertRecipeUnit(nextUnit, selectedIngredient.unit)) {
                  showAppErrorDialog(
                    context,
                    Exception(
                      '${selectedIngredient.name} is stocked in ${selectedIngredient.unit}. $nextUnit cannot be used for this recipe line.',
                    ),
                  );
                  return;
                }
                final nextQty =
                    _quantityForUnitChange(line, nextUnit, selectedIngredient);
                setState(() {
                  _ingredientLines[idx] = line.copyWith(
                    quantity: nextQty,
                    unit: nextUnit,
                  );
                  qtyCtrl.text = _formatRecipeQuantity(nextQty);
                  _recalcLiveCost();
                });
              },
            ),
          ),
          // Remove
          IconButton(
            icon: Icon(Icons.remove_circle_outline,
                color: Colors.red.shade400, size: 20),
            visualDensity: VisualDensity.compact,
            onPressed: () {
              setState(() {
                _ingredientLines.removeAt(idx);
                _recalcLiveCost();
              });
            },
          ),
        ],
      ),
    );
  }

  // ─── INSTRUCTIONS LIST ─────────────────────────────────────────────────────

  Widget _buildInstructionsList() {
    return ReorderableListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _instructions.length,
      onReorder: (oldIdx, newIdx) {
        setState(() {
          if (newIdx > oldIdx) newIdx--;
          final item = _instructions.removeAt(oldIdx);
          _instructions.insert(newIdx, item);
          for (var c in _instructionControllers.values) {
            c.dispose();
          }
          _instructionControllers.clear();
        });
      },
      itemBuilder: (ctx, idx) {
        return _buildInstructionRow(idx, _instructions[idx],
            key: ValueKey(idx));
      },
    );
  }

  Widget _buildInstructionRow(int idx, String text, {required Key key}) {
    final ctr = _instructionControllers.putIfAbsent(
      idx,
      () => TextEditingController(text: text),
    );
    if (ctr.text != text) {
      ctr.text = text;
    }
    return Container(
      key: key,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color:
                  Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Text('${idx + 1}',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.bold,
                    fontSize: 11)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextFormField(
              controller: ctr,
              maxLines: null,
              style: const TextStyle(fontSize: 14),
              decoration: const InputDecoration(
                hintText: 'Describe this step…',
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
              onChanged: (v) => _instructions[idx] = v,
            ),
          ),
          InkWell(
            onTap: () {
              setState(() {
                _instructions.removeAt(idx);
                _instructionControllers.remove(idx)?.dispose();
                for (int i = idx; i < _instructions.length; i++) {
                  final next = _instructionControllers.remove(i + 1);
                  if (next != null) {
                    _instructionControllers[i] = next;
                  }
                }
              });
            },
            child: Icon(Icons.remove_circle_outline,
                color: Colors.red.shade400, size: 20),
          ),
          const SizedBox(width: 4),
          const Icon(Icons.drag_handle, color: Colors.grey, size: 20),
        ],
      ),
    );
  }

  // ─── PHOTOS ────────────────────────────────────────────────────────────────

  Widget _buildPhotoRow() {
    final colors = context.appColors;
    return SizedBox(
      height: 90,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          // Add button
          GestureDetector(
            onTap: _pickPhoto,
            child: Container(
              width: 80,
              height: 80,
              margin: const EdgeInsets.only(right: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color: Theme.of(context)
                        .colorScheme
                        .primary
                        .withValues(alpha: 0.3)),
                color: Theme.of(context)
                    .colorScheme
                    .primary
                    .withValues(alpha: 0.05),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.add_photo_alternate_outlined,
                      color: Theme.of(context).colorScheme.primary, size: 28),
                  const SizedBox(height: 4),
                  Text('Add',
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                          fontSize: 11)),
                ],
              ),
            ),
          ),
          // Existing photos
          ..._existingPhotoUrls.asMap().entries.map((entry) {
            return Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: AppCachedImage(
                    imageUrl: entry.value,
                    width: 80,
                    height: 80,
                    borderRadius: BorderRadius.circular(12),
                    fallbackIcon: Icons.broken_image_outlined,
                    fallbackColor: colors.textMuted,
                    backgroundColor: colors.surfaceSubtle,
                  ),
                ),
                Positioned(
                  top: 2,
                  right: 12,
                  child: GestureDetector(
                    onTap: () =>
                        setState(() => _existingPhotoUrls.removeAt(entry.key)),
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: const BoxDecoration(
                          color: Colors.red, shape: BoxShape.circle),
                      child: const Icon(Icons.close,
                          color: Colors.white, size: 12),
                    ),
                  ),
                ),
              ],
            );
          }),
          // New photos
          ..._newPhotoBytes.asMap().entries.map((entry) {
            return Stack(
              children: [
                Container(
                  width: 80,
                  height: 80,
                  margin: const EdgeInsets.only(right: 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    image: DecorationImage(
                        image: MemoryImage(entry.value), fit: BoxFit.cover),
                  ),
                ),
                Positioned(
                  top: 2,
                  right: 12,
                  child: GestureDetector(
                    onTap: () => setState(() => _newPhotoBytes.removeAt(entry.key)),
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: const BoxDecoration(
                          color: Colors.red, shape: BoxShape.circle),
                      child: const Icon(Icons.close,
                          color: Colors.white, size: 12),
                    ),
                  ),
                ),
              ],
            );
          }),
        ],
      ),
    );
  }

  Future<void> _pickPhoto() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 12),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2)),
            ),
            ListTile(
              leading: Icon(Icons.camera_alt_outlined,
                  color: Theme.of(context).colorScheme.primary),
              title: const Text('Camera'),
              onTap: () => Navigator.pop(context, ImageSource.camera),
            ),
            ListTile(
              leading: Icon(Icons.photo_library_outlined,
                  color: Theme.of(context).colorScheme.primary),
              title: const Text('Gallery'),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;
    final picked =
        await _imagePicker.pickImage(source: source, imageQuality: 70);
    if (picked != null && mounted) {
      final bytes = await picked.readAsBytes();
      if (bytes.isNotEmpty) {
        setState(() => _newPhotoBytes.add(bytes));
      }
    }
  }

  // ─── SAVE ─────────────────────────────────────────────────────────────────

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final validationMessage = _validateRecipeLinesForSave();
    if (validationMessage != null) {
      await showAppErrorDialog(context, Exception(validationMessage));
      return;
    }
    setState(() => _isLoading = true);
    try {
      final isEdit = widget.existing != null;
      final id = widget.existing?.id ??
          FirebaseFirestore.instance.collection('recipes').doc().id;

      // Upload new photos
      final uploadedUrls = <String>[];
      for (int i = 0; i < _newPhotoBytes.length; i++) {
        final timestamp = DateTime.now().millisecondsSinceEpoch;
        final ref =
            FirebaseStorage.instance.ref().child('recipes/$id/photo_${timestamp}_$i.jpg');
        await ref.putData(
          _newPhotoBytes[i],
          SettableMetadata(contentType: 'image/jpeg'),
        );
        uploadedUrls.add(await ref.getDownloadURL());
      }

      final allPhotoUrls = [..._existingPhotoUrls, ...uploadedUrls];
      final cleanInstructions =
          _instructions.where((s) => s.trim().isNotEmpty).toList();
      final now = DateTime.now();

      final nameAr = _nameArCtr.text.trim();
      final recipe = RecipeModel(
        id: id,
        branchIds: widget.branchIds,
        name: _nameCtr.text.trim(),
        nameAr: nameAr.isNotEmpty ? nameAr : null,
        description: _descCtr.text.trim(),
        ingredients: _normalizedRecipeLinesForSave(),
        totalCost: _liveCost,
        instructions: cleanInstructions,
        prepTimeMinutes: int.tryParse(_prepTimeCtr.text) ?? 0,
        yield_: _yieldCtr.text.trim(),
        servingSize: _servingSizeCtr.text.trim(),
        difficultyLevel: _difficultyLevel,
        categoryTags: _categoryTags,
        allergenTags: _allergenTags,
        photoUrls: allPhotoUrls,
        linkedMenuItemId: _linkedMenuItemId,
        linkedMenuItemName: _linkedMenuItemName,
        isActive: _isActive,
        isGlobal: _isGlobal, // ✅ persist isGlobal
        createdAt: widget.existing?.createdAt ?? now,
        updatedAt: now,
      );

      if (isEdit) {
        await widget.service.updateRecipe(
          recipe,
          previousLinkedMenuItemId: widget.existing?.linkedMenuItemId,
        );
      } else {
        await widget.service.addRecipe(recipe);
      }

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(isEdit ? 'Recipe updated!' : 'Recipe added!'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ─── HELPERS ──────────────────────────────────────────────────────────────

  Widget _sectionLabel(String label) {
    return Row(
      children: [
        Container(
          width: 4,
          height: 18,
          decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 10),
        Text(label,
            style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).textTheme.bodyLarge?.color)),
      ],
    );
  }

  Widget _buildTextInput(
    TextEditingController ctr,
    String label, {
    String? hint,
    bool required = false,
    int maxLines = 1,
    IconData? icon,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
  }) {
    return TextFormField(
      controller: ctr,
      maxLines: maxLines,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: icon != null
            ? Icon(icon, color: Theme.of(context).colorScheme.primary, size: 20)
            : null,
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: Colors.grey.shade300),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: Colors.grey.shade300),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
              color: Theme.of(context).colorScheme.primary, width: 1.5),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        labelStyle: TextStyle(color: Colors.grey[700], fontSize: 14),
      ),
      validator: required
          ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null
          : null,
    );
  }

  Widget _buildSelector({
    required String label,
    required String value,
    required List<String> items,
    required String Function(String) labelFn,
    required void Function(String) onChanged,
    IconData? icon,
  }) {
    IconData valueIcon = Icons.label_outline;
    if (label == 'Difficulty') {
      valueIcon = _getDifficultyIcon(value);
    }

    return InkWell(
      onTap: () => _showPicker(label, value, items, labelFn, onChanged),
      borderRadius: BorderRadius.circular(14),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          filled: true,
          fillColor: Colors.grey[50],
          prefixIcon: Icon(icon ?? valueIcon,
              size: 20, color: Theme.of(context).colorScheme.primary),
          suffixIcon:
              Icon(Icons.keyboard_arrow_down_rounded, color: Colors.grey[400]),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(
                color: Theme.of(context).colorScheme.primary, width: 1.5),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        child: Text(
          labelFn(value),
          style: const TextStyle(fontSize: 14, color: Colors.black87),
        ),
      ),
    );
  }

  IconData _getDifficultyIcon(String level) {
    switch (level) {
      case 'easy':
        return Icons.sentiment_satisfied_alt_outlined;
      case 'medium':
        return Icons.sentiment_neutral_outlined;
      case 'hard':
        return Icons.sentiment_very_dissatisfied_outlined;
      default:
        return Icons.bar_chart_outlined;
    }
  }

  void _showPicker(
    String title,
    String current,
    List<String> items,
    String Function(String) labelFn,
    void Function(String) onSelect,
  ) {
    final colors = context.appColors;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 20),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(24)),
              border: Border.all(color: colors.border),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 20),
                  decoration: BoxDecoration(
                    color: colors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Text(title,
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary)),
                const SizedBox(height: 16),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: items.length,
                    itemBuilder: (ctx, i) {
                      final item = items[i];
                      final selected = item == current;
                      IconData itemIcon = Icons.label_outline;
                      if (title == 'Difficulty') {
                        itemIcon = _getDifficultyIcon(item);
                      }

                      return ListTile(
                        onTap: () {
                          onSelect(item);
                          Navigator.pop(ctx);
                        },
                        leading: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: selected
                                ? colors.primary.withValues(alpha: 0.1)
                                : colors.surfaceSubtle,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: selected
                                  ? colors.primary
                                  : colors.border,
                            ),
                          ),
                          child: Icon(itemIcon,
                              size: 18,
                              color: selected
                                  ? colors.primary
                                  : colors.textMuted),
                        ),
                        title: Text(labelFn(item),
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: selected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              color: selected
                                  ? colors.primary
                                  : colors.textPrimary,
                            )),
                        trailing: selected
                            ? Icon(Icons.check_circle,
                                color: colors.primary, size: 20)
                            : null,
                      );
                    },
                  ),
                ),
                const SizedBox(height: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuItemPickerSheet extends StatefulWidget {
  final List<Map<String, dynamic>> items;
  final String? currentId;
  final Function(String, String) onSelect;

  const _MenuItemPickerSheet({
    required this.items,
    required this.currentId,
    required this.onSelect,
  });

  @override
  State<_MenuItemPickerSheet> createState() => _MenuItemPickerSheetState();
}

class _MenuItemPickerSheetState extends State<_MenuItemPickerSheet> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.items.where((m) {
      final name = m['name']?.toString().toLowerCase() ?? '';
      return _search.isEmpty || name.contains(_search);
    }).toList();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor = isDark ? const Color(0xFF1E1E1E) : Colors.white;
    final textColor = isDark ? Colors.white : Colors.black87;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 20),
          height: MediaQuery.of(context).size.height * 0.7,
          decoration: BoxDecoration(
            color: surfaceColor,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(24)),
          ),
      child: Column(
        children: [
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.only(bottom: 20),
            decoration: BoxDecoration(
              color: isDark ? Colors.grey[700] : Colors.grey[300],
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Text('Link Menu Item',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: textColor)),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              style: TextStyle(color: textColor),
              decoration: InputDecoration(
                hintText: 'Search menu items…',
                hintStyle: TextStyle(
                    color: isDark ? Colors.grey[400] : Colors.grey[600]),
                prefixIcon: Icon(Icons.search,
                    color: Theme.of(context).colorScheme.primary),
                filled: true,
                fillColor:
                    isDark ? const Color(0xFF2C2C2C) : Colors.grey.shade50,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                      color: isDark ? Colors.grey[700]! : Colors.grey[300]!),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                      color: isDark ? Colors.grey[700]! : Colors.grey[300]!),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              ),
              onChanged: (v) => setState(() => _search = v.toLowerCase()),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Text('No items found',
                        style: TextStyle(
                            color:
                                isDark ? Colors.grey[400] : Colors.grey[600])))
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    itemCount: filtered.length,
                    itemBuilder: (ctx, i) {
                      final item = filtered[i];
                      final id = item['id'] as String;
                      final name = item['name'] as String;
                      final selected = id == widget.currentId;

                      return ListTile(
                        onTap: () {
                          widget.onSelect(id, name);
                          Navigator.pop(context);
                        },
                        leading: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFF2C2C2C)
                                : Colors.white,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: selected
                                  ? Theme.of(context)
                                      .colorScheme
                                      .primary
                                      .withValues(alpha: 0.3)
                                  : (isDark
                                      ? Colors.grey[700]!
                                      : Colors.grey.shade200),
                            ),
                          ),
                          child: Icon(
                            Icons.restaurant_menu_outlined,
                            size: 18,
                            color: selected
                                ? Theme.of(context).colorScheme.primary
                                : Colors.grey[500],
                          ),
                        ),
                        title: Text(name,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: selected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              color: selected
                                  ? Theme.of(context).colorScheme.primary
                                  : textColor,
                            )),
                        subtitle: item['category'] != null
                            ? Text(item['category'],
                                style: TextStyle(
                                    fontSize: 12,
                                    color: isDark
                                        ? Colors.grey[400]
                                        : Colors.grey[600]))
                            : null,
                        trailing: selected
                            ? Icon(Icons.check_circle,
                                color: Theme.of(context).colorScheme.primary,
                                size: 20)
                            : null,
                      );
                    },
                  ),
          ),
        ],
      ),
    ),
  ),
);
  }
}
