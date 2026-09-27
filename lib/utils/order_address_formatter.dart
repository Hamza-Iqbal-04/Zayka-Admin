class OrderAddressFormatter {
  static const String fallback = 'No address provided';

  static String fromOrder(
    Map<String, dynamic>? orderData, {
    String emptyFallback = fallback,
  }) {
    if (orderData == null) return emptyFallback;

    for (final key in const [
      'deliveryAddress',
      'customerAddress',
      'address',
      'shippingAddress',
    ]) {
      final formatted = format(orderData[key], emptyFallback: '');
      if (formatted.isNotEmpty) {
        final suite =
            orderData['deliveryBuildingSuite']?.toString().trim() ?? '';
        if (suite.isNotEmpty &&
            !formatted.toLowerCase().contains(suite.toLowerCase())) {
          return '$formatted, $suite';
        }
        return formatted;
      }
    }

    // Direct keys on orderData
    final direct = _formatFromMap(orderData);
    if (direct.isNotEmpty) return direct;

    final suite = orderData['deliveryBuildingSuite']?.toString().trim() ?? '';
    if (suite.isNotEmpty) return suite;

    return emptyFallback;
  }

  static String format(dynamic addressData, {String emptyFallback = fallback}) {
    if (addressData == null) return emptyFallback;

    if (addressData is String) {
      final value = addressData.trim();
      return value.isEmpty ? emptyFallback : value;
    }

    if (addressData is Map) {
      final formatted = _formatFromMap(addressData.cast<dynamic, dynamic>());
      return formatted.isEmpty ? emptyFallback : formatted;
    }

    final value = addressData.toString().trim();
    return value.isEmpty ? emptyFallback : value;
  }

  static String _formatFromMap(Map<dynamic, dynamic> map) {
    final street = _firstNonEmpty(
        map, ['street', 'streetName', 'street_name', 'road', 'streetAddress']);
    final zone =
        _firstNonEmpty(map, ['zone', 'zoneNo', 'zoneNumber', 'zone_no']);
    final building = _firstNonEmpty(map, [
      'building',
      'buildingName',
      'building_name',
      'buildingNo',
      'buildingNumber',
      'building_no',
    ]);
    final villa = _firstNonEmpty(map, ['villa', 'villaNo', 'villa_no']);
    final house = _firstNonEmpty(map, ['house', 'houseNo', 'house_no']);
    final floor = _firstNonEmpty(
        map, ['floor', 'floorNo', 'floorNumber', 'floor_no', 'level']);
    final flat = _firstNonEmpty(map, [
      'flat',
      'flatNo',
      'flat_no',
      'apartment',
      'apartmentNo',
      'apartment_no',
      'apt',
      'unit',
      'suite',
    ]);
    final buildingSuite =
        _firstNonEmpty(map, ['buildingSuite', 'building_suite']);
    final area = _firstNonEmpty(map, ['area', 'district', 'neighborhood']);
    final city = _firstNonEmpty(map, ['city', 'state']);
    final landmark = _firstNonEmpty(map, ['landmark', 'near']);
    final notes =
        _firstNonEmpty(map, ['notes', 'instructions', 'deliveryNotes']);

    final hasComponents = street.isNotEmpty ||
        building.isNotEmpty ||
        flat.isNotEmpty ||
        floor.isNotEmpty ||
        zone.isNotEmpty ||
        villa.isNotEmpty ||
        house.isNotEmpty ||
        buildingSuite.isNotEmpty;

    if (hasComponents) {
      final parts = <String>[];

      // 1. Street (e.g., "Al Nahda School Street")
      if (street.isNotEmpty) {
        parts.add(street);
      }

      // 2. Zone (e.g., "Zone 45")
      if (zone.isNotEmpty) {
        parts.add(_prefixIfNotPresent(zone, 'Zone'));
      }

      // 3. Building / Villa / House (e.g., "Building 21")
      if (building.isNotEmpty) {
        parts.add(_prefixIfNotPresent(building, 'Building'));
      } else if (villa.isNotEmpty) {
        parts.add(_prefixIfNotPresent(villa, 'Villa'));
      } else if (house.isNotEmpty) {
        parts.add(_prefixIfNotPresent(house, 'House'));
      }

      // 4. Floor (e.g., "Floor 2")
      if (floor.isNotEmpty) {
        parts.add(_prefixIfNotPresent(floor, 'Floor'));
      }

      // 5. Flat / Unit (e.g., "Flat 5")
      if (flat.isNotEmpty) {
        parts.add(_prefixIfNotPresent(flat, 'Flat'));
      }

      // Optional buildingSuite if flat/floor/building weren't already covering it
      if (buildingSuite.isNotEmpty &&
          !parts.any(
              (p) => p.toLowerCase().contains(buildingSuite.toLowerCase()))) {
        parts.add(buildingSuite);
      }

      // 6. Area / District
      if (area.isNotEmpty &&
          !parts.any((p) => p.toLowerCase() == area.toLowerCase())) {
        parts.add(area);
      }

      // 7. City
      if (city.isNotEmpty &&
          !parts.any((p) => p.toLowerCase() == city.toLowerCase())) {
        parts.add(city);
      }

      // 8. Landmark
      if (landmark.isNotEmpty) {
        parts.add(_prefixIfNotPresent(landmark, 'Near'));
      }

      // 9. Notes
      if (notes.isNotEmpty) {
        parts.add('Note: $notes');
      }

      if (parts.isNotEmpty) {
        return parts.join(', ');
      }
    }

    // Fallback: If no structured components, check fullAddress or address
    final full = _firstNonEmpty(map, [
      'fullAddress',
      'full_address',
      'formattedAddress',
      'formatted_address',
      'displayAddress',
      'addressLine',
      'address_line',
      'address',
      'customerAddress',
    ]);
    if (full.isNotEmpty) {
      return full;
    }

    return '';
  }

  static String _prefixIfNotPresent(String value, String prefix) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    final prefixLower = prefix.toLowerCase();
    if (lower.startsWith(prefixLower) ||
        lower.startsWith('$prefixLower:') ||
        lower.startsWith('$prefixLower#') ||
        lower.startsWith('$prefixLower ')) {
      return trimmed;
    }
    if (prefixLower == 'building' &&
        (lower.startsWith('bldg') || lower.startsWith('bld'))) {
      return trimmed;
    }
    if (prefixLower == 'floor' && lower.contains('floor')) {
      return trimmed;
    }
    if (prefixLower == 'flat' &&
        (lower.startsWith('apt') ||
            lower.startsWith('unit') ||
            lower.startsWith('suite') ||
            lower.startsWith('office') ||
            lower.startsWith('flat') ||
            lower.contains('floor') ||
            lower.contains('bldg') ||
            lower.contains('building'))) {
      return trimmed;
    }
    return '$prefix $trimmed';
  }

  static String _firstNonEmpty(Map<dynamic, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final val = map[key];
      if (val != null) {
        final s = val.toString().trim();
        if (s.isNotEmpty && s.toLowerCase() != 'null') {
          return s;
        }
      }
    }
    return '';
  }
}
