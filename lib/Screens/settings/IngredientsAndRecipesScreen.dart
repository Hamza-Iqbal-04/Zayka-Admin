import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../theme/app_theme_tokens.dart';
import '../../services/core/industry_context_service.dart';
import '../../Models/industry_model.dart';
import 'IngredientsScreen.dart';
import 'RecipesScreen.dart';

/// Entry point accessed from Settings → Administration.
/// Houses a 2-tab pill bar: Ingredients | Recipes (or single view if recipes not supported).
class IngredientsAndRecipesScreen extends StatelessWidget {
  const IngredientsAndRecipesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final industryCtx = context.watch<IndustryContextService>();
    final industry = industryCtx.currentIndustry;
    final strings = industryCtx.strings;
    final showRecipes = industry.supportsRecipes;

    if (!showRecipes) {
      return QoreMobileScaffold(
        appBar: AppBar(
          elevation: 0,
          surfaceTintColor: Colors.transparent,
          backgroundColor: colors.surface,
          foregroundColor: colors.textPrimary,
          title: Text(
            strings.inventoryItems,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        ),
        child: const IngredientsScreen(),
      );
    }

    return DefaultTabController(
      length: 2,
      child: Builder(
        builder: (context) {
          final controller = DefaultTabController.of(context);
          return QoreMobileScaffold(
            appBar: AppBar(
              elevation: 0,
              surfaceTintColor: Colors.transparent,
              backgroundColor: colors.surface,
              foregroundColor: colors.textPrimary,
              title: Text(
                '${strings.inventoryItems} & Recipes',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            child: Column(
              children: [
                QoreMobileTabBar(
                  controller: controller,
                  isScrollable: false,
                  margin: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                  tabs: [
                    Tab(
                      icon: const Icon(Icons.blender_outlined, size: 18),
                      text: strings.inventoryItems,
                    ),
                    const Tab(
                      icon: Icon(Icons.menu_book_outlined, size: 18),
                      text: 'Recipes',
                    ),
                  ],
                ),
                const Expanded(
                  child: TabBarView(
                    children: [
                      IngredientsScreen(),
                      RecipesScreen(),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

