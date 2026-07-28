import '../services/pos/pos_models.dart';

enum IndustryType {
  food, // Restaurant, cafe, cloud kitchen
  grocery, // Supermarket, convenience store, mini-mart
  garage, // Auto repair, tyre shop, service centre
  retail, // Fashion, electronics, general merchandise
  salon, // Barber, beauty, spa, nail studio
  pharmacy, // Pharmacy, medical supplies
  electronics, // Legacy / retail subtype
  toyShop, // Legacy / retail subtype
}

extension IndustryTypeExtension on IndustryType {
  String get id {
    switch (this) {
      case IndustryType.food:
        return 'food';
      case IndustryType.grocery:
        return 'grocery';
      case IndustryType.garage:
        return 'garage';
      case IndustryType.retail:
        return 'retail';
      case IndustryType.salon:
        return 'salon';
      case IndustryType.pharmacy:
        return 'pharmacy';
      case IndustryType.electronics:
        return 'electronics';
      case IndustryType.toyShop:
        return 'toy_shop';
    }
  }

  String get label {
    switch (this) {
      case IndustryType.food:
        return 'Food & Beverage';
      case IndustryType.grocery:
        return 'Grocery / Supermarket';
      case IndustryType.garage:
        return 'Garage / Auto Repair';
      case IndustryType.retail:
        return 'General Retail';
      case IndustryType.salon:
        return 'Salon & Beauty';
      case IndustryType.pharmacy:
        return 'Pharmacy & Health';
      case IndustryType.electronics:
        return 'Electronics Store';
      case IndustryType.toyShop:
        return 'Toy & Games Shop';
    }
  }

  String get shortLabel {
    switch (this) {
      case IndustryType.food:
        return 'Restaurant';
      case IndustryType.grocery:
        return 'Grocery';
      case IndustryType.garage:
        return 'Garage';
      case IndustryType.retail:
        return 'Retail';
      case IndustryType.salon:
        return 'Salon';
      case IndustryType.pharmacy:
        return 'Pharmacy';
      case IndustryType.electronics:
        return 'Electronics';
      case IndustryType.toyShop:
        return 'Toy Shop';
    }
  }

  String get emoji {
    switch (this) {
      case IndustryType.food:
        return '🍽️';
      case IndustryType.grocery:
        return '🛒';
      case IndustryType.garage:
        return '🔧';
      case IndustryType.retail:
        return '🛍️';
      case IndustryType.salon:
        return '💇';
      case IndustryType.pharmacy:
        return '💊';
      case IndustryType.electronics:
        return '💻';
      case IndustryType.toyShop:
        return '🧸';
    }
  }

  String get description {
    switch (this) {
      case IndustryType.food:
        return 'Restaurants, cafes, cloud kitchens, and food trucks';
      case IndustryType.grocery:
        return 'Supermarkets, convenience stores, and mini-marts';
      case IndustryType.garage:
        return 'Auto repair workshops, tyre shops, and service bays';
      case IndustryType.retail:
        return 'Clothing, electronics, gift shops, and general retail';
      case IndustryType.salon:
        return 'Hair salons, barbershops, spas, and nail studios';
      case IndustryType.pharmacy:
        return 'Pharmacies, drugstores, and medical supply outlets';
      case IndustryType.electronics:
        return 'Consumer electronics and gadget repair stores';
      case IndustryType.toyShop:
        return 'Toy stores, hobby shops, and game centers';
    }
  }

  // --- Feature Capability Flags ---
  bool get supportsDelivery {
    switch (this) {
      case IndustryType.food:
      case IndustryType.grocery:
      case IndustryType.pharmacy:
      case IndustryType.retail:
        return true;
      case IndustryType.garage:
      case IndustryType.salon:
      case IndustryType.electronics:
      case IndustryType.toyShop:
      default:
        return false;
    }
  }

  bool get supportsDineIn {
    return this == IndustryType.food;
  }

  bool get supportsKDS {
    switch (this) {
      case IndustryType.food:
      case IndustryType.garage:
      case IndustryType.pharmacy:
        return true;
      default:
        return false;
    }
  }

  bool get supportsQrOrdering {
    return this == IndustryType.food;
  }

  bool get supportsFloorPlan {
    return this == IndustryType.food || this == IndustryType.salon;
  }

  bool get supportsAggregators {
    return this == IndustryType.food || this == IndustryType.grocery;
  }

  bool get supportsRecipes {
    return this == IndustryType.food;
  }

  bool get isFood => this == IndustryType.food;

  // --- Terminology Override Properties ---
  String get menuItemLabel {
    switch (this) {
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'Product';
      case IndustryType.garage:
        return 'Service / Part';
      case IndustryType.salon:
        return 'Service';
      case IndustryType.pharmacy:
        return 'Medicine';
      case IndustryType.food:
      default:
        return 'Menu Item';
    }
  }

  String get menuItemLabelPlural {
    switch (this) {
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'Products';
      case IndustryType.garage:
        return 'Services & Parts';
      case IndustryType.salon:
        return 'Services';
      case IndustryType.pharmacy:
        return 'Medicines';
      case IndustryType.food:
      default:
        return 'Menu Items';
    }
  }

  String get categoryLabel {
    switch (this) {
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.pharmacy:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'Department';
      case IndustryType.garage:
      case IndustryType.salon:
        return 'Service Category';
      case IndustryType.food:
      default:
        return 'Category';
    }
  }

  String get orderLabel {
    switch (this) {
      case IndustryType.garage:
        return 'Job Card';
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'Sale Order';
      case IndustryType.salon:
        return 'Appointment';
      case IndustryType.pharmacy:
        return 'Prescription Order';
      case IndustryType.food:
      default:
        return 'Order';
    }
  }

  String get orderLabelPlural {
    switch (this) {
      case IndustryType.garage:
        return 'Job Cards';
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'Sale Orders';
      case IndustryType.salon:
        return 'Appointments';
      case IndustryType.pharmacy:
        return 'Prescriptions';
      case IndustryType.food:
      default:
        return 'Orders';
    }
  }

  String get inventoryItemLabel {
    switch (this) {
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'SKU / Stock Item';
      case IndustryType.garage:
        return 'Spare Part';
      case IndustryType.salon:
        return 'Salon Product';
      case IndustryType.pharmacy:
        return 'Medicine / Item';
      case IndustryType.food:
      default:
        return 'Ingredient';
    }
  }

  String get inventoryItemLabelPlural {
    switch (this) {
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'Stock SKUs';
      case IndustryType.garage:
        return 'Spare Parts';
      case IndustryType.salon:
        return 'Products & Supplies';
      case IndustryType.pharmacy:
        return 'Medicines & Supplies';
      case IndustryType.food:
      default:
        return 'Ingredients';
    }
  }

  String get kdsLabel {
    switch (this) {
      case IndustryType.garage:
        return 'Workshop Display';
      case IndustryType.pharmacy:
        return 'Dispensing Screen';
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'Fulfillment Screen';
      case IndustryType.salon:
        return 'Service Queue';
      case IndustryType.food:
      default:
        return 'Kitchen Display';
    }
  }

  String get kdsTabToCookLabel {
    switch (this) {
      case IndustryType.garage:
        return 'To Service';
      case IndustryType.pharmacy:
        return 'To Dispense';
      case IndustryType.grocery:
      case IndustryType.retail:
        return 'To Pack';
      case IndustryType.salon:
        return 'In Queue';
      case IndustryType.food:
      default:
        return 'To Cook';
    }
  }

  String get kdsTabReadyLabel {
    switch (this) {
      case IndustryType.garage:
        return 'Completed / Inspection';
      case IndustryType.pharmacy:
        return 'Ready for Pickup';
      case IndustryType.salon:
        return 'Service Done';
      case IndustryType.food:
      default:
        return 'Ready';
    }
  }

  String get tableLabel {
    switch (this) {
      case IndustryType.garage:
        return 'Service Bay';
      case IndustryType.salon:
        return 'Styling Station';
      case IndustryType.pharmacy:
      case IndustryType.grocery:
      case IndustryType.retail:
        return 'Counter';
      case IndustryType.food:
      default:
        return 'Table';
    }
  }

  String get supplierLabel {
    switch (this) {
      case IndustryType.garage:
        return 'Parts Supplier';
      case IndustryType.pharmacy:
        return 'Pharma Vendor';
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'Vendor / Distributor';
      case IndustryType.food:
      default:
        return 'Supplier';
    }
  }

  String get wasteLabel {
    switch (this) {
      case IndustryType.grocery:
      case IndustryType.pharmacy:
        return 'Expired / Damaged';
      case IndustryType.garage:
        return 'Scrap / Write-off';
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'Shrinkage / Damage';
      case IndustryType.food:
      default:
        return 'Waste';
    }
  }

  String get businessLabel {
    switch (this) {
      case IndustryType.grocery:
        return 'Store';
      case IndustryType.garage:
        return 'Workshop';
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return 'Shop';
      case IndustryType.salon:
        return 'Salon';
      case IndustryType.pharmacy:
        return 'Pharmacy';
      case IndustryType.food:
      default:
        return 'Restaurant';
    }
  }

  String get timingLabel {
    return '$businessLabel Hours';
  }

  String get preparationTimeLabel {
    switch (this) {
      case IndustryType.garage:
        return 'Est. Service Time';
      case IndustryType.salon:
        return 'Est. Treatment Time';
      case IndustryType.pharmacy:
        return 'Est. Dispense Time';
      case IndustryType.grocery:
      case IndustryType.retail:
        return 'Est. Packing Time';
      case IndustryType.food:
      default:
        return 'Preparation Time';
    }
  }

  String get purchaseOrderLabel {
    switch (this) {
      case IndustryType.garage:
        return 'Parts Purchase Order';
      case IndustryType.pharmacy:
        return 'Medicine Order';
      case IndustryType.food:
      default:
        return 'Purchase Order';
    }
  }

  String get stockLabel {
    switch (this) {
      case IndustryType.garage:
        return 'Parts Inventory';
      case IndustryType.pharmacy:
        return 'Medicine Stock';
      case IndustryType.grocery:
      case IndustryType.retail:
        return 'Store Inventory';
      case IndustryType.food:
      default:
        return 'Stock';
    }
  }

  List<PosOrderType> get supportedPosOrderTypes {
    switch (this) {
      case IndustryType.grocery:
      case IndustryType.retail:
      case IndustryType.electronics:
      case IndustryType.toyShop:
        return [PosOrderType.walkIn, PosOrderType.delivery];
      case IndustryType.garage:
        return [PosOrderType.jobCard, PosOrderType.walkIn, PosOrderType.homeVisit];
      case IndustryType.salon:
        return [PosOrderType.appointment, PosOrderType.walkIn];
      case IndustryType.pharmacy:
        return [PosOrderType.walkIn, PosOrderType.prescription, PosOrderType.delivery];
      case IndustryType.food:
      default:
        return [PosOrderType.dineIn, PosOrderType.takeaway, PosOrderType.delivery];
    }
  }

  static IndustryType fromId(String id) {
    switch (id) {
      case 'grocery':
        return IndustryType.grocery;
      case 'garage':
        return IndustryType.garage;
      case 'retail':
        return IndustryType.retail;
      case 'salon':
        return IndustryType.salon;
      case 'pharmacy':
        return IndustryType.pharmacy;
      case 'electronics':
        return IndustryType.electronics;
      case 'toy_shop':
        return IndustryType.toyShop;
      case 'food':
      default:
        return IndustryType.food;
    }
  }
}
