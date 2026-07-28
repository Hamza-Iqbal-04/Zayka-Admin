import '../Models/industry_model.dart';

class IndustryStrings {
  final IndustryType industry;
  const IndustryStrings(this.industry);

  // Core Terminology
  String get menuItem => industry.menuItemLabel;
  String get menuItems => industry.menuItemLabelPlural;
  String get category => industry.categoryLabel;
  String get order => industry.orderLabel;
  String get orders => industry.orderLabelPlural;
  String get inventoryItem => industry.inventoryItemLabel;
  String get inventoryItems => industry.inventoryItemLabelPlural;
  String get kds => industry.kdsLabel;
  String get toCookTab => industry.kdsTabToCookLabel;
  String get readyTab => industry.kdsTabReadyLabel;
  String get table => industry.tableLabel;
  String get supplier => industry.supplierLabel;
  String get waste => industry.wasteLabel;
  String get business => industry.businessLabel;
  String get timings => industry.timingLabel;
  String get prepTime => industry.preparationTimeLabel;
  String get purchaseOrder => industry.purchaseOrderLabel;
  String get stock => industry.stockLabel;

  // Contextual Titles & Section Labels
  String get openStatusTitle => '$business Status';
  String get openStatusSubtitle => 'Toggle operational availability for this $business';
  String get inventoryModuleTitle => '$stock Management';
  String get kdsModuleTitle => kds;
  String get timingModuleTitle => timings;

  // POS Screen Labels
  String get posOrderTypeTitle => 'Order Type';
  String get posNewOrderTitle => 'New $order';
  String get posCartTitle => 'Current $order Cart';

  // Settings Section Labels
  String get settingsMenuSection => '$menuItems & Categories';
  String get settingsTimingSection => timings;
  String get settingsTableSection => '$table Management';
  String get settingsIngredientsSection => '$inventoryItems & Setup';

  // KDS Screen Copy
  String get kdsBranchRequired => '$kds operations must be tied to a specific location.';
  String get kdsLostSync => '$kds Lost Sync';
}
