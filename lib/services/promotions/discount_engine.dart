import 'package:cloud_firestore/cloud_firestore.dart';

import '../../Models/promo_models.dart';
import '../../Widgets/TimeUtils.dart';

class DiscountCartLine {
  final String productId;
  final String? categoryId;
  final double unitPrice;
  final int quantity;
  final double lineSubtotal;
  final bool isComboDeal;
  final double exclusiveTax;
  final double inclusiveTax;

  const DiscountCartLine({
    required this.productId,
    this.categoryId,
    required this.unitPrice,
    required this.quantity,
    required this.lineSubtotal,
    this.isComboDeal = false,
    this.exclusiveTax = 0.0,
    this.inclusiveTax = 0.0,
  });
}

class PromoEvaluationResult {
  final double discountAmount;
  final String? promoId;
  final String? promoName;
  final String? discountType;
  final double? discountValue;
  final bool stackableWithCoupons;
  final Map<String, double> breakdown;

  const PromoEvaluationResult({
    this.discountAmount = 0.0,
    this.promoId,
    this.promoName,
    this.discountType,
    this.discountValue,
    this.stackableWithCoupons = false,
    this.breakdown = const {},
  });

  bool get hasDiscount => discountAmount > 0.005;

  static const PromoEvaluationResult none = PromoEvaluationResult();
}

class EffectiveTaxResult {
  final double exclusiveTax;
  final double inclusiveTax;
  final double totalTax;
  final double discountScale;

  const EffectiveTaxResult({
    required this.exclusiveTax,
    required this.inclusiveTax,
    required this.totalTax,
    required this.discountScale,
  });
}

/// Pure-Dart canonical discount, promo-sale, combo-schedule, and tax helper
/// shared across POS, Kiosk, P&L, Z-Report, Printing, Orders, and Exports.
class DiscountEngine {
  const DiscountEngine._();

  static double _round2(double value) {
    if (!value.isFinite) return 0.0;
    return double.parse(value.toStringAsFixed(2));
  }

  static double _toNonNegativeDouble(dynamic value) {
    if (value == null) return 0.0;
    double? parsed;
    if (value is num) {
      parsed = value.toDouble();
    } else {
      final s = value.toString().replaceAll(',', '').trim();
      if (s.isNotEmpty) parsed = double.tryParse(s);
    }
    if (parsed == null || !parsed.isFinite || parsed <= 0) return 0.0;
    return parsed;
  }

  /// Resolves the total order-level discount WITHOUT double-counting.
  ///
  /// Precedence:
  /// 1. If `discountBreakdown` is a non-empty Map, sums its non-negative
  ///    numeric components (e.g. `manual`, `promo`, `coupon`).
  /// 2. Otherwise combines `discount` / `discountAmount` / `totalDiscount`
  ///    with `manualDiscount`, `promoDiscount`, and `couponDiscount` safely:
  ///    - When `manualDiscount` is present, sums `manual + promo + coupon`.
  ///    - Otherwise returns `max(combined, promo + coupon)` so mirrored
  ///      fields never double-count while stacked fields are never dropped.
  static double resolveOrderDiscount(Map<String, dynamic> order) {
    final rawBreakdown = order['discountBreakdown'];
    if (rawBreakdown is Map && rawBreakdown.isNotEmpty) {
      double sum = 0.0;
      for (final entry in rawBreakdown.entries) {
        final v = entry.value;
        if (v is num || v is String) {
          sum += _toNonNegativeDouble(v);
        }
      }
      if (sum > 0) return _round2(sum);
    }

    final manual = _toNonNegativeDouble(order['manualDiscount']);
    final promo = _toNonNegativeDouble(order['promoDiscount']);
    final coupon = _toNonNegativeDouble(order['couponDiscount']);

    if (manual > 0) {
      return _round2(manual + promo + coupon);
    }

    final combined = [
      _toNonNegativeDouble(order['discountAmount']),
      _toNonNegativeDouble(order['discount']),
      _toNonNegativeDouble(order['totalDiscount']),
    ].reduce((a, b) => a > b ? a : b);

    final componentSum = promo + coupon;
    final resolved = combined >= componentSum ? combined : componentSum;
    return _round2(resolved);
  }

  /// Resolves total item-level discounts across non-cancelled order items.
  static double resolveItemDiscountTotal(Iterable<dynamic>? items) {
    if (items == null) return 0.0;
    double total = 0.0;
    for (final rawItem in items) {
      if (rawItem is! Map) continue;
      final status = (rawItem['status'] ?? rawItem['itemStatus'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      if (status == 'cancelled' || status == 'canceled' || status == 'voided') {
        continue;
      }
      if (rawItem['isCancelled'] == true || rawItem['cancelled'] == true) {
        continue;
      }

      final explicit = [
        _toNonNegativeDouble(rawItem['discountAmount']),
        _toNonNegativeDouble(rawItem['discount']),
      ].reduce((a, b) => a > b ? a : b);
      if (explicit > 0) {
        total += explicit;
        continue;
      }

      final rawQty = _toNonNegativeDouble(rawItem['quantity']);
      final qty = rawQty > 0 ? rawQty : 1.0;

      final originalUnit = _toNonNegativeDouble(
        rawItem['originalPrice'] ?? rawItem['price'],
      );
      final discountedRaw = rawItem['discountedPrice'];
      final discountedUnit =
          discountedRaw == null ? 0.0 : _toNonNegativeDouble(discountedRaw);
      if (discountedRaw != null &&
          discountedUnit >= 0 &&
          originalUnit > discountedUnit + 0.001) {
        total += (originalUnit - discountedUnit) * qty;
        continue;
      }

      final pct = _toNonNegativeDouble(rawItem['discountPercent']);
      if (pct > 0) {
        final unitPrice = _toNonNegativeDouble(rawItem['price']);
        double addonUnitTotal = 0.0;
        final rawAddons = rawItem['addons'] ??
            rawItem['addOns'] ??
            rawItem['modifiers'] ??
            rawItem['extras'];
        if (rawAddons is Iterable) {
          for (final a in rawAddons) {
            if (a is Map) {
              final rawCount = _toNonNegativeDouble(
                a['count'] ?? a['quantity'] ?? a['qty'],
              );
              final count = rawCount > 0 ? rawCount : 1.0;
              addonUnitTotal += _toNonNegativeDouble(
                    a['price'] ?? a['amount'] ?? a['variantprice'],
                  ) *
                  count;
            }
          }
        }
        final gross = (unitPrice + addonUnitTotal) * qty;
        total += gross * (pct.clamp(0.0, 100.0) / 100.0);
      }
    }
    return _round2(total);
  }

  /// Parses `Timestamp`, `DateTime`, ISO `String`, or epoch `int`/`num` into
  /// configured restaurant time (`TimeUtils.getRestaurantTime`).
  static DateTime? parseFlexibleDate(dynamic value) {
    if (value == null) return null;
    DateTime? parsed;
    if (value is Timestamp) {
      parsed = value.toDate();
    } else if (value is DateTime) {
      parsed = value;
    } else if (value is int) {
      final ms = value.abs() < 100000000000 ? value * 1000 : value;
      parsed = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    } else if (value is num && value.isFinite) {
      final iv = value.toInt();
      final ms = iv.abs() < 100000000000 ? iv * 1000 : iv;
      parsed = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    } else if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return null;
      final asInt = int.tryParse(trimmed);
      if (asInt != null) {
        final ms = asInt.abs() < 100000000000 ? asInt * 1000 : asInt;
        parsed = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
      } else {
        parsed = DateTime.tryParse(trimmed);
      }
    }
    if (parsed == null) return null;
    return TimeUtils.getRestaurantTime(parsed);
  }

  static int? _parseHour(dynamic value) {
    if (value == null) return null;
    int? h;
    if (value is int) {
      h = value;
    } else if (value is num && value.isFinite) {
      h = value.toInt();
    } else {
      h = int.tryParse(value.toString().trim());
    }
    if (h == null || h < 0 || h > 23) return null;
    return h;
  }

  /// Checks whether a combo document is active and available at [nowQatar],
  /// including overnight hour wraparound (`start > end`, e.g. 22 → 2).
  static bool isComboAvailableNow(
    Map<String, dynamic> data,
    DateTime nowQatar, {
    String? channel,
  }) {
    if (data['isActive'] != true) return false;

    if (channel != null && channel.trim().isNotEmpty) {
      final ch = channel.trim().toLowerCase();
      final channelAvail = data['channelAvailability'];
      if (channelAvail is Map && channelAvail[ch] == false) {
        return false;
      }
    }

    final isLimitedTime = data['isLimitedTime'] == true;
    if (isLimitedTime) {
      final start = parseFlexibleDate(data['startDate']);
      final end = parseFlexibleDate(data['endDate']);
      if (start != null && nowQatar.isBefore(start)) return false;
      if (end != null && nowQatar.isAfter(end)) return false;
    }

    final rawDays = data['availableDays'];
    if (rawDays is Iterable) {
      final days = rawDays
          .map((d) => d is int ? d : (d is num ? d.toInt() : int.tryParse('$d')))
          .whereType<int>()
          .toList();
      if (days.isNotEmpty && !days.contains(nowQatar.weekday)) {
        return false;
      }
    }

    final startHour = _parseHour(data['availableStartHour']);
    final endHour = _parseHour(data['availableEndHour']);
    if (startHour != null && endHour != null) {
      if (startHour < endHour) {
        if (nowQatar.hour < startHour || nowQatar.hour >= endHour) {
          return false;
        }
      } else if (startHour > endHour) {
        // Overnight wraparound (e.g. 22 → 02 means 22, 23, 00, 01).
        if (nowQatar.hour < startHour && nowQatar.hour >= endHour) {
          return false;
        }
      }
      // startHour == endHour treated as 24-hour availability.
    } else if (startHour != null) {
      if (nowQatar.hour < startHour) return false;
    } else if (endHour != null) {
      if (nowQatar.hour >= endHour) return false;
    }

    return true;
  }

  /// Evaluates active `PromoSaleModel` entries against the cart and selects the
  /// best applicable sale ordered by `priority` DESC (ties broken by discount).
  static PromoEvaluationResult evaluatePromoSales({
    required List<PromoSaleModel> sales,
    required List<DiscountCartLine> lines,
    required double subtotal,
    required String channel,
    required DateTime nowQatar,
  }) {
    if (sales.isEmpty || lines.isEmpty || subtotal <= 0) {
      return PromoEvaluationResult.none;
    }

    final normalizedChannel = channel.trim().toLowerCase();

    final candidates = <PromoEvaluationResult>[];
    for (final sale in sales) {
      if (!sale.isActive) continue;
      if (nowQatar.isBefore(sale.startDate)) continue;
      if (nowQatar.isAfter(sale.endDate)) continue;

      if (sale.channelScope.isNotEmpty &&
          !sale.channelScope
              .map((c) => c.trim().toLowerCase())
              .contains(normalizedChannel)) {
        continue;
      }

      if (sale.minOrderValue != null &&
          sale.minOrderValue! > 0 &&
          subtotal < sale.minOrderValue!) {
        continue;
      }

      if (!sale.discountValue.isFinite || sale.discountValue <= 0) continue;

      double eligibleSubtotal = 0.0;
      final targetType = sale.targetType.trim().toLowerCase();
      if (targetType == 'all') {
        eligibleSubtotal = subtotal;
      } else if (targetType == 'category') {
        final targetCats = (sale.targetCategoryIds ?? const <String>[])
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toSet();
        if (targetCats.isEmpty) continue;
        for (final line in lines) {
          final cat = line.categoryId?.trim() ?? '';
          if (cat.isNotEmpty && targetCats.contains(cat)) {
            eligibleSubtotal += line.lineSubtotal;
          }
        }
      } else if (targetType == 'specific_items') {
        final targetItems = (sale.targetItemIds ?? const <String>[])
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toSet();
        if (targetItems.isEmpty) continue;
        for (final line in lines) {
          if (targetItems.contains(line.productId.trim())) {
            eligibleSubtotal += line.lineSubtotal;
          }
        }
      } else {
        continue;
      }

      if (eligibleSubtotal <= 0) continue;

      final type = sale.discountType.trim().toLowerCase();
      double discount = 0.0;
      if (type == 'percentage') {
        discount =
            eligibleSubtotal * (sale.discountValue.clamp(0.0, 100.0) / 100.0);
      } else if (type == 'fixed' || type == 'flat') {
        discount = sale.discountValue.clamp(0.0, eligibleSubtotal);
      } else {
        continue;
      }

      if (sale.maxDiscountCap != null &&
          sale.maxDiscountCap! > 0 &&
          discount > sale.maxDiscountCap!) {
        discount = sale.maxDiscountCap!;
      }

      discount = _round2(discount.clamp(0.0, subtotal));
      if (discount <= 0) continue;

      candidates.add(PromoEvaluationResult(
        discountAmount: discount,
        promoId: sale.saleId,
        promoName: sale.name,
        discountType: type == 'flat' ? 'fixed' : type,
        discountValue: sale.discountValue,
        stackableWithCoupons: sale.stackableWithCoupons,
        breakdown: {'promo': discount},
      ));
    }

    if (candidates.isEmpty) return PromoEvaluationResult.none;

    final priorityById = {
      for (final s in sales) s.saleId: s.priority,
    };
    candidates.sort((a, b) {
      final pA = priorityById[a.promoId] ?? 0;
      final pB = priorityById[b.promoId] ?? 0;
      if (pA != pB) return pB.compareTo(pA);
      return b.discountAmount.compareTo(a.discountAmount);
    });
    return candidates.first;
  }

  /// Computes post-discount scaled exclusive and inclusive tax amounts.
  static EffectiveTaxResult computeEffectiveTax({
    required double subtotal,
    required double orderDiscount,
    required double exclusiveTax,
    required double inclusiveTax,
  }) {
    final safeSub = subtotal.isFinite && subtotal > 0 ? subtotal : 0.0;
    final safeDisc = orderDiscount.isFinite && orderDiscount > 0
        ? orderDiscount.clamp(0.0, safeSub)
        : 0.0;
    final safeExcl = exclusiveTax.isFinite && exclusiveTax > 0 ? exclusiveTax : 0.0;
    final safeIncl = inclusiveTax.isFinite && inclusiveTax > 0 ? inclusiveTax : 0.0;

    final scale = (safeSub > 0 && safeDisc > 0)
        ? ((safeSub - safeDisc) / safeSub).clamp(0.0, 1.0)
        : 1.0;

    final effExcl = _round2(safeExcl * scale);
    final effIncl = _round2(safeIncl * scale);
    return EffectiveTaxResult(
      exclusiveTax: effExcl,
      inclusiveTax: effIncl,
      totalTax: _round2(effExcl + effIncl),
      discountScale: scale,
    );
  }
}
