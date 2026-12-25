import 'package:flutter/services.dart';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:flutter/material.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../promotions/discount_engine.dart';

class AnalyticsPdfService {
  /// Generates and previews/downloads an industry-grade PDF report.
  static Future<void> generateReport({
    required BuildContext context,
    required String reportTitle,
    required DateTimeRange dateRange,
    required String orderType,
    required int totalOrders,
    required double totalRevenue,
    required double avgOrderValue,
    required List<Map<String, dynamic>> topItems,
    required Map<String, int> orderTypeDistribution,
    int cancelledCount = 0,
    int refundedCount = 0,
    int? totalAllOrders,
    List<Map<String, dynamic>>? topRiders,
    List<Map<String, dynamic>>? topCustomers,
    double totalInventoryValue = 0,
    int lowStockCount = 0,
    int deadStockCount = 0,
    double totalWasteCost = 0,
    int wasteCount = 0,
    double totalPurchases = 0,
    int poCount = 0,
    List<dynamic>? topWastedItems,
    // New: raw orders for day-by-day breakdown & full detail table
    List<Map<String, dynamic>>? rawOrders,
    double totalDiscount = 0,
    String branchLabel = 'All Branches',
  }) async {
    final pdf = pw.Document();

    pw.Font? regular;
    pw.Font? bold;
    pw.Font? arabic;
    try {
      regular = await PdfGoogleFonts.robotoRegular();
      bold = await PdfGoogleFonts.robotoBold();
      arabic = await PdfGoogleFonts.notoSansArabicRegular();
    } catch (_) {
      regular = pw.Font.helvetica();
      bold = pw.Font.helveticaBold();
    }

    Uint8List? logoBytes;
    try {
      final d = await rootBundle.load('assets/chowking.webp');
      logoBytes = d.buffer.asUint8List();
    } catch (_) {}

    final dateFmt = DateFormat('MMM dd, yyyy');
    final timeFmt = DateFormat('dd/MM HH:mm');
    final branchOrBrand = branchLabel.trim().isNotEmpty
        ? branchLabel.trim()
        : 'QORE Restaurant Analytics';
    final dateRangeStr =
        '${dateFmt.format(TimeUtils.getRestaurantTime(dateRange.start))} – ${dateFmt.format(TimeUtils.getRestaurantTime(dateRange.end))}';

    // ── Day-by-day + hourly breakdown ──────────────────────────────────────
    final Map<String, double> revenueByDay = {};
    final Map<String, int> countByDay = {};
    final Map<int, int> countByHour = {};

    if (rawOrders != null) {
      for (final order in rawOrders) {
        DateTime? dt;
        final ts = order['timestamp'];
        if (ts != null) {
          try {
            DateTime? rawDt;
            if (ts is DateTime) {
              rawDt = ts;
            } else if (ts is int) {
              rawDt = DateTime.fromMillisecondsSinceEpoch(ts);
            } else if (ts is String) {
              rawDt = DateTime.tryParse(ts);
            } else {
              rawDt = (ts as dynamic).toDate() as DateTime;
            }
            if (rawDt != null) {
              dt = TimeUtils.getRestaurantTime(rawDt);
            }
          } catch (_) {}
        }
        if (dt != null) {
          final dayKey = DateFormat('MMM dd').format(dt);
          final rawAmount = (order['totalAmount'] as num?)?.toDouble() ??
              (order['grandTotal'] as num?)?.toDouble() ??
              0.0;
          final safeAmount = rawAmount < 0 ? 0.0 : rawAmount;
          final refunded = ((order['refundAmount'] as num?)?.toDouble() ??
                  (order['refundedAmount'] as num?)?.toDouble() ??
                  0.0)
              .clamp(0.0, safeAmount);
          final amount = (safeAmount - refunded).clamp(0.0, double.infinity);
          if (AppConstants.isRevenueOrder(order)) {
            revenueByDay[dayKey] = (revenueByDay[dayKey] ?? 0) + amount;
            countByDay[dayKey] = (countByDay[dayKey] ?? 0) + 1;
            countByHour[dt.hour] = (countByHour[dt.hour] ?? 0) + 1;
          }
        }
      }
    }

    int peakHour = 0;
    int peakHourCount = 0;
    countByHour.forEach((h, c) {
      if (c > peakHourCount) {
        peakHour = h;
        peakHourCount = c;
      }
    });

    // Order totalAmount is already post-discount, so netRevenue equals totalRevenue.
    // Derive grossBeforeDiscounts from pre-discount ex-tax subtotals when available.
    final netRevenue = totalRevenue;
    double preDiscountSubtotalSum = 0.0;
    if (rawOrders != null) {
      for (final order in rawOrders) {
        if (!AppConstants.isRevenueOrder(order)) continue;
        final sub = (order['subtotal'] as num?)?.toDouble() ??
            (order['subTotal'] as num?)?.toDouble() ??
            0.0;
        final rawAmt = (order['totalAmount'] as num?)?.toDouble() ??
            (order['grandTotal'] as num?)?.toDouble() ??
            0.0;
        final disc = DiscountEngine.resolveOrderDiscount(order);
        final itemDiscs = order['items'] is Iterable
            ? DiscountEngine.resolveItemDiscountTotal(
                order['items'] as Iterable)
            : 0.0;
        if (sub > 0) {
          preDiscountSubtotalSum += sub + itemDiscs;
        } else {
          final hasSplit = (order.containsKey('exclusiveTaxAmount') &&
                  order['exclusiveTaxAmount'] != null) ||
              (order.containsKey('inclusiveTaxAmount') &&
                  order['inclusiveTaxAmount'] != null);
          final taxToStrip = hasSplit
              ? ((order['exclusiveTaxAmount'] as num?)?.toDouble() ?? 0.0)
              : 0.0;
          preDiscountSubtotalSum +=
              (rawAmt - taxToStrip + disc + itemDiscs).clamp(0.0, double.infinity);
        }
      }
    }
    final grossBeforeDiscounts = preDiscountSubtotalSum > 0
        ? preDiscountSubtotalSum
        : totalRevenue + totalDiscount;

    // ── Build PDF ──────────────────────────────────────────────────────────
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        theme: pw.ThemeData.withFont(base: regular, bold: bold).copyWith(
          defaultTextStyle: pw.TextStyle(
            fontFallback: arabic != null ? [arabic] : [],
          ),
        ),
        header: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                if (logoBytes != null)
                  pw.Image(pw.MemoryImage(logoBytes), width: 60, height: 60)
                else
                  pw.Container(width: 60),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(branchOrBrand,
                        style: pw.TextStyle(
                            fontSize: 16,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.deepPurple)),
                    pw.SizedBox(height: 2),
                    pw.Text(reportTitle,
                        style: const pw.TextStyle(
                            fontSize: 10, color: PdfColors.grey800)),
                    pw.Text(dateRangeStr,
                        style: const pw.TextStyle(
                            fontSize: 9, color: PdfColors.grey700)),
                    pw.Text('Branch: $branchLabel',
                        style: const pw.TextStyle(
                            fontSize: 8, color: PdfColors.grey600)),
                    pw.Text('Order Type: ${_fmtType(orderType)}',
                        style: const pw.TextStyle(
                            fontSize: 8, color: PdfColors.grey600)),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: 6),
            pw.Divider(color: PdfColors.deepPurple, thickness: 1.5),
            pw.SizedBox(height: 4),
          ],
        ),
        footer: (ctx) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 8),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'Powered by QORE ERP',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
              ),
              pw.Text(
                'Page ${ctx.pageNumber}/${ctx.pagesCount} · Generated: ${DateFormat('MMM dd, yyyy HH:mm').format(TimeUtils.nowQatar())}',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey),
              ),
            ],
          ),
        ),
        build: (ctx) {
          final w = <pw.Widget>[];

          // ── KPI Row 1: Core Sales ─────────────────────────────────────
          w.add(_kpiRow([
            _kpiCard('Total Orders', totalOrders.toString(), PdfColors.blue700),
            _kpiCard('Gross (Pre-Disc.)',
                'QAR ${grossBeforeDiscounts.toStringAsFixed(2)}',
                PdfColors.green700),
            _kpiCard('Avg Order Value',
                'QAR ${avgOrderValue.toStringAsFixed(2)}', PdfColors.orange700),
            _kpiCard('Net Revenue', 'QAR ${netRevenue.toStringAsFixed(2)}',
                PdfColors.teal700),
          ]));
          w.add(pw.SizedBox(height: 8));

          // ── KPI Row 2: Discount / Problems ────────────────────────────
          final problemDenom = totalAllOrders ??
              (rawOrders != null && rawOrders.isNotEmpty
                  ? rawOrders.length
                  : (totalOrders + cancelledCount + refundedCount));
          w.add(_kpiRow([
            _kpiCard('Total Discounts',
                'QAR ${totalDiscount.toStringAsFixed(2)}', PdfColors.purple),
            _kpiCard('Cancelled', cancelledCount.toString(), PdfColors.red),
            _kpiCard(
                'Problem Rate',
                problemDenom > 0
                    ? '${((cancelledCount + refundedCount) / problemDenom * 100).clamp(0.0, 100.0).toStringAsFixed(1)}%'
                    : '0%',
                PdfColors.amber),
          ]));
          w.add(pw.SizedBox(height: 8));

          // ── KPI Row 3: Operations ─────────────────────────────────────
          w.add(_kpiRow([
            _kpiCard(
                peakHourCount > 0
                    ? 'Peak Hour: ${peakHour.toString().padLeft(2, '0')}:00'
                    : 'Peak Hour',
                '$peakHourCount orders',
                PdfColors.deepPurple),
            _kpiCard('Low Stock', lowStockCount.toString(), PdfColors.orange),
            _kpiCard('Waste Cost', 'QAR ${totalWasteCost.toStringAsFixed(2)}',
                PdfColors.red900),
            _kpiCard('PO Purchases', 'QAR ${totalPurchases.toStringAsFixed(2)}',
                PdfColors.indigo800),
          ]));
          w.add(pw.SizedBox(height: 20));

          // ── Day-by-Day Revenue Breakdown ──────────────────────────────
          if (revenueByDay.isNotEmpty) {
            w.add(_sectionTitle('Day-by-Day Revenue Breakdown'));
            w.add(pw.SizedBox(height: 8));
            final dKeys = revenueByDay.keys.toList();
            final dayBreakdownTotal =
                revenueByDay.values.fold<double>(0.0, (a, b) => a + b);
            w.add(pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                  fontSize: 9),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.deepPurple),
              cellPadding: const pw.EdgeInsets.all(6),
              cellStyle: const pw.TextStyle(fontSize: 9),
              cellAlignment: pw.Alignment.center,
              oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey50),
              headers: ['Date', 'Orders', 'Revenue (QAR)', '% of Total'],
              data: dKeys.map((day) {
                final rev = revenueByDay[day]!;
                final cnt = countByDay[day] ?? 0;
                final pct = dayBreakdownTotal > 0
                    ? (rev / dayBreakdownTotal * 100).toStringAsFixed(1)
                    : '0.0';
                return [day, cnt.toString(), rev.toStringAsFixed(2), '$pct%'];
              }).toList(),
            ));
            // Totals footer
            w.add(pw.Container(
              padding:
                  const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
              color: PdfColors.deepPurple50,
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('TOTAL',
                      style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold, fontSize: 9)),
                  pw.Text(
                      '${countByDay.values.fold(0, (a, b) => a + b)} orders  ·  QAR ${dayBreakdownTotal.toStringAsFixed(2)}',
                      style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold,
                          fontSize: 9,
                          color: PdfColors.deepPurple)),
                ],
              ),
            ));
            w.add(pw.SizedBox(height: 20));
          }

          // ── Order Type Distribution ───────────────────────────────────
          if (orderTypeDistribution.isNotEmpty) {
            w.add(_sectionTitle('Order Type Distribution'));
            w.add(pw.SizedBox(height: 8));
            final tot =
                orderTypeDistribution.values.fold<int>(0, (a, b) => a + b);
            w.add(pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                  fontSize: 9),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.deepPurple),
              cellPadding: const pw.EdgeInsets.all(6),
              cellAlignment: pw.Alignment.center,
              oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey50),
              headers: ['Order Type', 'Count', '% of Total'],
              data: orderTypeDistribution.entries.map((e) {
                final pct =
                    tot > 0 ? (e.value / tot * 100).toStringAsFixed(1) : '0.0';
                return [_fmtType(e.key), e.value.toString(), '$pct%'];
              }).toList(),
            ));
            w.add(pw.SizedBox(height: 20));
          }

          // ── Top Selling Items ─────────────────────────────────────────
          if (topItems.isNotEmpty) {
            w.add(_sectionTitle('Top Selling Items'));
            w.add(pw.SizedBox(height: 4));
            w.add(pw.Text(
              'Original price vs actual revenue (after discounts)',
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
            ));
            w.add(pw.SizedBox(height: 8));
            w.add(pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                  fontSize: 8),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.deepPurple),
              cellPadding: const pw.EdgeInsets.all(5),
              cellStyle: const pw.TextStyle(fontSize: 8),
              cellAlignment: pw.Alignment.center,
              oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey50),
              headers: [
                '#',
                'Item Name',
                'Qty',
                'Original (QAR)',
                'Actual (QAR)',
                'Discount'
              ],
              data: topItems.asMap().entries.map((e) {
                final item = e.value;
                final orig = (item['originalRevenue'] as num?)?.toDouble() ?? 0;
                final actual = (item['revenue'] as num?)?.toDouble() ?? 0;
                final savings = (item['savings'] as num?)?.toDouble() ?? 0;
                final hasDis = item['hasDiscount'] == true;
                return [
                  '${e.key + 1}',
                  item['name'] ?? 'Unknown',
                  item['quantity']?.toString() ?? '0',
                  orig.toStringAsFixed(2),
                  actual.toStringAsFixed(2),
                  hasDis ? '-${savings.toStringAsFixed(2)}' : '-',
                ];
              }).toList(),
            ));
            final totalSavings = topItems.fold<double>(
                0, (s, i) => s + ((i['savings'] as num?)?.toDouble() ?? 0));
            w.add(pw.Container(
              margin: const pw.EdgeInsets.only(top: 4),
              padding: const pw.EdgeInsets.all(6),
              decoration: pw.BoxDecoration(
                color: PdfColors.green50,
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Top 10 Items Discount Subtotal:',
                      style: pw.TextStyle(
                          fontSize: 9, fontWeight: pw.FontWeight.bold)),
                  pw.Text('QAR ${totalSavings.toStringAsFixed(2)}',
                      style: pw.TextStyle(
                          fontSize: 9,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.green700)),
                ],
              ),
            ));
            w.add(pw.SizedBox(height: 20));
          }

          // ── Full Order Detail Table ────────────────────────────────────
          if (rawOrders != null && rawOrders.isNotEmpty) {
            final cap = rawOrders.length > 150 ? 150 : rawOrders.length;
            w.add(_sectionTitle(
                'Order Details ($cap${rawOrders.length > 150 ? ' of ${rawOrders.length}' : ''} orders)'));
            w.add(pw.SizedBox(height: 8));
            w.add(pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                  fontSize: 7),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.deepPurple),
              cellPadding: const pw.EdgeInsets.all(4),
              cellStyle: const pw.TextStyle(fontSize: 7),
              cellAlignment: pw.Alignment.center,
              oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey50),
              headers: [
                '#',
                'Date/Time',
                'Customer',
                'Type',
                'Source',
                'Items',
                'Disc.',
                'Total (QAR)',
                'Payment',
                'Status',
              ],
              data: rawOrders.take(150).toList().asMap().entries.map((e) {
                final o = e.value;
                DateTime? dt;
                try {
                  dt = TimeUtils.getRestaurantTime(
                    (o['timestamp'] as dynamic).toDate() as DateTime,
                  );
                } catch (_) {}
                final rawTotal = (o['totalAmount'] as num?)?.toDouble() ??
                    (o['grandTotal'] as num?)?.toDouble() ??
                    0.0;
                final safeTotal = rawTotal < 0 ? 0.0 : rawTotal;
                final refunded = ((o['refundAmount'] as num?)?.toDouble() ??
                        (o['refundedAmount'] as num?)?.toDouble() ??
                        0.0)
                    .clamp(0.0, safeTotal);
                final total = (safeTotal - refunded).clamp(0.0, double.infinity);
                final disc = DiscountEngine.resolveOrderDiscount(o);
                final items = (o['items'] as List?)?.length ?? 0;
                final pay = o['paymentMethod']?.toString() ??
                    o['payment_method']?.toString() ??
                    '-';
                final src = o['Order_source']?.toString() ??
                    o['order_source']?.toString() ??
                    '-';
                final type = o['Order_type']?.toString() ??
                    o['order_type']?.toString() ??
                    '-';
                return [
                  '${e.key + 1}',
                  dt != null ? timeFmt.format(dt) : '-',
                  o['customerName']?.toString() ?? 'Guest',
                  type,
                  src.toUpperCase(),
                  items.toString(),
                  disc.toStringAsFixed(2),
                  total.toStringAsFixed(2),
                  pay,
                  o['status']?.toString() ?? '-',
                ];
              }).toList(),
            ));
            if (rawOrders.length > 150) {
              w.add(pw.SizedBox(height: 4));
              w.add(
                pw.Text(
                  'Showing first 150 of ${rawOrders.length} orders. Use Excel export for the full order listing.',
                  style: pw.TextStyle(
                    fontSize: 8,
                    fontStyle: pw.FontStyle.italic,
                    color: PdfColors.grey700,
                  ),
                ),
              );
            }
            w.add(pw.SizedBox(height: 20));
          }

          // ── Top Riders ────────────────────────────────────────────────
          if (topRiders != null && topRiders.isNotEmpty) {
            w.add(_sectionTitle('Top Delivery Riders'));
            w.add(pw.SizedBox(height: 8));
            w.add(pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(
                  fontWeight: pw.FontWeight.bold, color: PdfColors.white),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.deepPurple),
              cellPadding: const pw.EdgeInsets.all(7),
              cellAlignment: pw.Alignment.center,
              oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey50),
              headers: ['Rank', 'Rider Name', 'Deliveries'],
              data: topRiders.asMap().entries.map((e) {
                final r = e.value;
                return [
                  '#${e.key + 1}',
                  r['name'] ?? 'Unknown',
                  r['count']?.toString() ?? '0'
                ];
              }).toList(),
            ));
            w.add(pw.SizedBox(height: 20));
          }

          // ── Top Customers ─────────────────────────────────────────────
          if (topCustomers != null && topCustomers.isNotEmpty) {
            w.add(_sectionTitle('Top Customers'));
            w.add(pw.SizedBox(height: 8));
            w.add(pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(
                  fontWeight: pw.FontWeight.bold, color: PdfColors.white),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.deepPurple),
              cellPadding: const pw.EdgeInsets.all(7),
              cellAlignment: pw.Alignment.center,
              oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey50),
              headers: ['Rank', 'Customer', 'Orders', 'Total Spend (QAR)'],
              data: topCustomers.asMap().entries.map((e) {
                final c = e.value;
                return [
                  '#${e.key + 1}',
                  c['name'] ?? 'Unknown',
                  c['orderCount']?.toString() ?? '0',
                  'QAR ${(c['totalSpend'] as num?)?.toStringAsFixed(2) ?? '0.00'}',
                ];
              }).toList(),
            ));
            w.add(pw.SizedBox(height: 20));
          }

          // ── Top Wasted Items ──────────────────────────────────────────
          if (topWastedItems != null && topWastedItems.isNotEmpty) {
            w.add(_sectionTitle('Top Wasted Items'));
            w.add(pw.SizedBox(height: 8));
            w.add(pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(
                  fontWeight: pw.FontWeight.bold, color: PdfColors.white),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.deepPurple),
              cellPadding: const pw.EdgeInsets.all(7),
              cellAlignment: pw.Alignment.center,
              oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey50),
              headers: ['#', 'Item Name', 'Qty', 'Est. Loss (QAR)'],
              data: topWastedItems.asMap().entries.map((e) {
                final item = e.value as Map<String, dynamic>;
                return [
                  '${e.key + 1}',
                  item['name'] ?? 'Unknown',
                  '${item['qty']} ${item['unit']}',
                  (item['loss'] as double).toStringAsFixed(2),
                ];
              }).toList(),
            ));
          }

          return w;
        },
      ),
    );

    await Printing.layoutPdf(
      onLayout: (PdfPageFormat fmt) async => pdf.save(),
      name:
          '${reportTitle.replaceAll(' ', '_')}_${DateFormat('yyyyMMdd').format(TimeUtils.nowQatar())}.pdf',
    );
  }

  // ── Helper widgets ────────────────────────────────────────────────────────

  static pw.Widget _kpiRow(List<pw.Widget> cards) => pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
          color: PdfColors.grey100,
          borderRadius: pw.BorderRadius.circular(6),
        ),
        child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
            children: cards),
      );

  static pw.Widget _kpiCard(String title, String value, PdfColor color) =>
      pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Text(value,
              style: pw.TextStyle(
                  fontSize: 13, fontWeight: pw.FontWeight.bold, color: color)),
          pw.SizedBox(height: 3),
          pw.Text(title,
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
        ],
      );

  static pw.Widget _sectionTitle(String title) => pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 7, horizontal: 10),
        decoration: const pw.BoxDecoration(
          color: PdfColors.deepPurple50,
          border: pw.Border(
              left: pw.BorderSide(color: PdfColors.deepPurple, width: 4)),
        ),
        child: pw.Text(
          title,
          style: pw.TextStyle(
              fontSize: 12,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.deepPurple),
        ),
      );

  static String _fmtType(String type) {
    switch (type.toLowerCase()) {
      case 'all':
        return 'All Orders';
      case 'delivery':
        return 'Delivery';
      case 'takeaway':
      case 'take_away':
        return 'Takeaway';
      case 'pickup':
        return 'Pickup';
      case 'dine_in':
        return 'Dine In';
      default:
        return type
            .replaceAll('_', ' ')
            .split(' ')
            .map((word) => word.isNotEmpty
                ? '${word[0].toUpperCase()}${word.substring(1)}'
                : '')
            .join(' ');
    }
  }
}
