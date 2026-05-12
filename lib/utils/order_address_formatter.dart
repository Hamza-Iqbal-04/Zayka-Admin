class OrderAddressFormatter {
  static const String fallback = 'No address provided';

  static String fromOrder(Map<String, dynamic>? orderData,
      {String emptyFallback = fallback}) {
    if (orderData == null) return emptyFallback;

    for (final key in const [
      'deliveryAddress',
      'customerAddress',
      'address',
      'shippingAddress',
    ]) {
      final formatted = format(orderData[key], emptyFallback: '');
      if (formatted.isNotEmpty) return formatted;
    }

    final directParts = _dedupe([
      orderData['buildingName'],
      orderData['building'],
      orderData['villa'],
      orderData['house'],
      orderData['flat'],
      orderData['apartment'],
      orderData['street'],
      orderData['area'],
      orderData['zone'],
      orderData['landmark'],
      orderData['city'],
      orderData['notes'],
    ]);
    return directParts.isEmpty ? emptyFallback : directParts.join(', ');
  }

  static String format(dynamic addressData, {String emptyFallback = fallback}) {
    if (addressData == null) return emptyFallback;

    if (addressData is String) {
      final value = addressData.trim();
      return value.isEmpty ? emptyFallback : value;
    }

    if (addressData is Map) {
      final address = addressData.cast<dynamic, dynamic>();
      final parts = _dedupe([
        address['buildingName'],
        address['building_name'],
        address['building'],
        address['buildingNo'],
        address['buildingNumber'],
        address['house'],
        address['houseNo'],
        address['villa'],
        address['villaNo'],
        address['flat'],
        address['flatNo'],
        address['apartment'],
        address['apartmentNo'],
        address['floor'],
        address['street'],
        address['streetName'],
        address['area'],
        address['zone'],
        address['landmark'],
        address['city'],
        address['state'],
        address['country'],
        address['postalCode'],
        address['zipCode'],
        address['notes'],
        address['instructions'],
      ]);
      return parts.isEmpty ? emptyFallback : parts.join(', ');
    }

    final value = addressData.toString().trim();
    return value.isEmpty ? emptyFallback : value;
  }

  static List<String> _dedupe(List<dynamic> values) {
    final seen = <String>{};
    final parts = <String>[];
    for (final raw in values) {
      final value = raw?.toString().trim() ?? '';
      if (value.isEmpty || value.toLowerCase() == 'null') continue;
      final key = value.toLowerCase();
      if (seen.add(key)) parts.add(value);
    }
    return parts;
  }
}
