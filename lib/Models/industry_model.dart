enum IndustryType {
  food,
  grocery,
  electronics,
  toyShop,
  retail,
}

extension IndustryTypeExtension on IndustryType {
  String get id {
    switch (this) {
      case IndustryType.food:
        return 'food';
      case IndustryType.grocery:
        return 'grocery';
      case IndustryType.electronics:
        return 'electronics';
      case IndustryType.toyShop:
        return 'toy_shop';
      case IndustryType.retail:
        return 'retail';
    }
  }

  String get label {
    switch (this) {
      case IndustryType.food:
        return 'Food & Beverage';
      case IndustryType.grocery:
        return 'Grocery / Supermarket';
      case IndustryType.electronics:
        return 'Electronics Store';
      case IndustryType.toyShop:
        return 'Toy & Games Shop';
      case IndustryType.retail:
        return 'General Retail';
    }
  }

  bool get isFood => this == IndustryType.food;

  static IndustryType fromId(String id) {
    switch (id) {
      case 'grocery':
        return IndustryType.grocery;
      case 'electronics':
        return IndustryType.electronics;
      case 'toy_shop':
        return IndustryType.toyShop;
      case 'retail':
        return IndustryType.retail;
      case 'food':
      default:
        return IndustryType.food;
    }
  }
}
