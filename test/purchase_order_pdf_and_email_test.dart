import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/inventory/purchase_order.dart';
import 'package:mdd/Models/inventory/supplier.dart';
import 'package:mdd/services/inventory/purchase_order_email_service.dart';
import 'package:mdd/services/inventory/single_purchase_order_pdf_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('normalizeLogoForPdf converts assets/chowking.webp into PNG bytes',
      () async {
    final file = File('assets/chowking.webp');
    expect(file.existsSync(), isTrue);
    final raw = await file.readAsBytes();
    final png = SinglePurchaseOrderPdfService.normalizeLogoForPdf(
      Uint8List.fromList(raw),
    );
    expect(png, isNotNull);
    expect(png!.length, greaterThan(100));
    expect(png.sublist(0, 4), equals([0x89, 0x50, 0x4E, 0x47]));
  });

  test('generatePoPdfBytes builds valid single- and multi-page A4 PDFs',
      () async {
    final logoBytes = Uint8List.fromList(
      await File('assets/chowking.webp').readAsBytes(),
    );
    final branch = <String, dynamic>{
      'name': 'Chowking Dar Al Salam Mall',
      'phone': '+974 4411 2233',
      'email': 'darsalam@chowking.qa',
      'address': {
        'street': 'Dar Al Salam Mall, Abu Hamour',
        'city': 'Doha',
        'country': 'Qatar',
      },
    };
    final supplier = <String, dynamic>{
      'companyName': 'iNGRIDTECH Supplies WLL',
      'contactPerson': 'Hamza Iqbal',
      'phone': '+974 5555 1234',
      'email': 'info.ingridtech@gmail.com',
      'address': 'Industrial Area, Street 12, Doha',
      'paymentTerms': 'Net 15',
    };

    final singlePo = <String, dynamic>{
      'poNumber': 'PO-202612-001',
      'supplierName': 'iNGRIDTECH Supplies WLL',
      'orderDate': DateTime(2026, 12, 30),
      'expectedDeliveryDate': DateTime(2027, 1, 2),
      'paymentTerms': 'Net 15',
      'sourceRequestNumber': 'PR-202612-004',
      'requestedBy': 'John Mathew',
      'approvedBy': 'John Mathew',
      'notes': 'Deliver between 8:00 AM and 11:00 AM at the rear loading bay.',
      'totalAmount': 1250.0,
      'lineItems': [
        {
          'ingredientName': 'Hand Sanitizer 500ml',
          'orderedQty': 10,
          'unit': 'pieces',
          'unitCost': '15.00',
          'lineTotal': '150.00',
        },
        {
          'ingredientName': 'Chicken Thigh Fillet (Frozen)',
          'orderedQty': 25.5,
          'unit': 'kg',
          'unitCost': '24.00',
          'lineTotal': '612.00',
        },
        {
          'ingredientName': 'Jasmine Rice Premium',
          'orderedQty': 10,
          'unit': 'bags',
          'unitCost': 48.8,
          'lineTotal': 488.0,
        },
      ],
    };

    final pdfBytes = await SinglePurchaseOrderPdfService.generatePoPdfBytes(
      singlePo,
      supplier,
      branch,
      logoBytes,
    );
    expect(String.fromCharCodes(pdfBytes.sublist(0, 5)), equals('%PDF-'));
    expect(pdfBytes.length, greaterThan(5000));

    // Save sample PDF to scratch dir so we can visually inspect it.
    final samplePath =
        'C:/Users/DELL/.gemini/antigravity/brain/0a0feade-581d-4215-ba20-2cc61f785c3f/scratch/sample_po.pdf';
    final sampleFile = File(samplePath);
    sampleFile.parent.createSync(recursive: true);
    await sampleFile.writeAsBytes(pdfBytes, flush: true);

    final longItems = List.generate(
      35,
      (i) => {
        'ingredientName': 'Kitchen Supply Item #${i + 1}',
        'orderedQty': i + 1,
        'unit': 'pcs',
        'unitCost': 12.5,
        'lineTotal': (i + 1) * 12.5,
      },
    );
    final multiPo = <String, dynamic>{
      'poNumber': 'PO-202612-099',
      'supplierName': 'Minimal Supplier',
      'orderDate': DateTime(2026, 12, 30),
      'lineItems': longItems,
      'totalAmount': 0,
    };
    final multiBytes = await SinglePurchaseOrderPdfService.generatePoPdfBytes(
      multiPo,
      null,
      branch,
      logoBytes,
    );
    expect(String.fromCharCodes(multiBytes.sublist(0, 5)), equals('%PDF-'));
    expect(multiBytes.length, greaterThan(pdfBytes.length));
  });

  test('PO email HTML & text use clean corporate markup with padded table cells',
      () {
    final order = PurchaseOrder(
      id: 'po-1',
      poNumber: 'PO-202612-001',
      supplierId: 'sup-1',
      supplierName: 'iNGRIDTECH Supplies WLL',
      status: 'sent',
      orderDate: DateTime(2026, 12, 30),
      expectedDeliveryDate: DateTime(2027, 1, 2),
      paymentTerms: 'Net 15',
      totalAmount: 150.0,
      notes: 'Deliver before noon.',
      branchIds: const ['Dar_Al_Salam_Mall'],
      createdBy: 'John Mathew',
      createdAt: DateTime(2026, 12, 30),
      lineItems: [
        PurchaseOrderLineItem(
          ingredientId: 'ing-1',
          ingredientName: 'Hand Sanitizer',
          orderedQty: 10,
          unit: 'pieces',
          unitCost: 15.0,
        ),
      ],
    );
    final supplier = Supplier(
      id: 'sup-1',
      companyName: 'iNGRIDTECH Supplies WLL',
      contactPerson: 'Hamza Iqbal',
      email: 'info.ingridtech@gmail.com',
      paymentTerms: 'Net 15',
    );

    final html = PurchaseOrderEmailService.renderEmailHtml(
      order: order,
      supplier: supplier,
      branchName: 'Chowking Dar Al Salam Mall',
      branchAddress: 'Abu Hamour, Doha, Qatar',
      branchPhone: '+974 4411 2233',
      preparedByName: 'John Mathew',
      includePdf: true,
    );
    expect(html, contains('Chowking Dar Al Salam Mall'));
    expect(html, contains('PO-202612-001'));
    expect(html, contains('Net 15'));
    expect(html, contains('Dear <strong>Hamza Iqbal</strong>'));
    expect(html, contains('Please find attached Purchase Order'));
    expect(html, isNot(contains('Hand Sanitizer'))); // no duplicate table when PDF is attached
    expect(html, isNot(contains('#4527A0')));
    expect(html, isNot(contains('Qore Suite Procurement')));

    final htmlNoPdf = PurchaseOrderEmailService.renderEmailHtml(
      order: order,
      supplier: supplier,
      branchName: 'Chowking Dar Al Salam Mall',
      includePdf: false,
    );
    expect(htmlNoPdf, isNot(contains('Please find attached')));
    expect(htmlNoPdf, contains('Hand Sanitizer'));
    expect(htmlNoPdf, contains('padding:11px 10px;border-bottom:1px solid #E5E7EB;'));

    final textWithPdf = PurchaseOrderEmailService.renderEmailText(
      order: order,
      supplier: supplier,
      branchName: 'Chowking Dar Al Salam Mall',
      preparedByName: 'John Mathew',
      includePdf: true,
    );
    expect(textWithPdf, contains('Please find attached Purchase Order PO-202612-001'));
    expect(textWithPdf, contains('Payment Terms: Net 15'));
    expect(textWithPdf, isNot(contains('Hand Sanitizer')));

    final textNoPdf = PurchaseOrderEmailService.renderEmailText(
      order: order,
      supplier: supplier,
      branchName: 'Chowking Dar Al Salam Mall',
      preparedByName: 'John Mathew',
      includePdf: false,
    );
    expect(textNoPdf, contains('PURCHASE ORDER: PO-202612-001'));
    expect(textNoPdf, contains('Hand Sanitizer'));
    expect(textNoPdf, contains('Terms: Net 15'));
    expect(textNoPdf, contains('Prepared by John Mathew - Chowking Dar Al Salam Mall'));
  });
}
