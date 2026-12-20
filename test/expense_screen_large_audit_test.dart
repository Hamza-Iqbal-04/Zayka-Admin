import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/expense_model.dart';
import 'package:mdd/services/expenses/expense_service.dart';

void main() {
  group('ExpenseModel fixes', () {
    test('copyWith explicitly clears vendorName, vendorContact, description, and nextDueDate', () {
      final original = ExpenseModel(
        id: 'exp-1',
        title: 'Rent',
        description: 'April rent',
        category: ExpenseCategory.rent,
        frequency: ExpenseFrequency.monthly,
        amount: 5000,
        status: ExpenseStatus.active,
        startDate: DateTime(2026, 4, 1),
        nextDueDate: DateTime(2026, 5, 1),
        branchIds: const ['b1'],
        createdBy: 'u1',
        createdByName: 'Admin',
        createdAt: DateTime(2026, 4, 1),
        vendorName: 'Gulf Rentals',
        vendorContact: '+97455550000',
        isRecurring: true,
      );

      final cleared = original.copyWith(
        clearVendorName: true,
        clearVendorContact: true,
        clearDescription: true,
        clearNextDueDate: true,
      );

      expect(cleared.vendorName, isNull);
      expect(cleared.vendorContact, isNull);
      expect(cleared.description, isNull);
      expect(cleared.nextDueDate, isNull);
      // Unspecified fields remain preserved
      expect(cleared.title, 'Rent');
      expect(cleared.amount, 5000);
    });

    test('ExpensePayment round-trips paymentMethod safely', () {
      final payment = ExpensePayment(
        id: 'pay-1',
        amount: 1200.5,
        paidAt: DateTime(2026, 4, 5),
        paidBy: 'u1',
        paidByName: 'admin@qore.qa',
        paymentMethod: 'Bank Transfer',
      );

      final map = payment.toMap();
      expect(map['paymentMethod'], 'Bank Transfer');

      final decoded = ExpensePayment.fromMap(map);
      expect(decoded.paymentMethod, 'Bank Transfer');
      expect(decoded.amount, 1200.5);

      final withoutMethod = ExpensePayment.fromMap({
        'id': 'pay-2',
        'amount': 50,
        'paidAt': DateTime(2026, 4, 6),
        'paidBy': 'u1',
        'paidByName': 'admin@qore.qa',
      });
      expect(withoutMethod.paymentMethod, isNull);
    });
  });

  group('ExpenseService helpers & guardrails', () {
    test('prorationFactorForBranches is order-independent and accurate', () {
      expect(
        ExpenseService.prorationFactorForBranches(
          const ['b2', 'b1', 'b3'],
          const ['b1'],
        ),
        closeTo(1 / 3, 1e-6),
      );
      expect(
        ExpenseService.prorationFactorForBranches(
          const ['b1', 'b2'],
          const ['b2', 'b1'],
        ),
        closeTo(1.0, 1e-6),
      );
      expect(
        ExpenseService.prorationFactorForBranches(
          const ['b1'],
          const ['b2'],
        ),
        0.0,
      );
    });

    test('expense module static safety guardrails hold', () {
      final serviceSrc =
          File('lib/services/expenses/expense_service.dart').readAsStringSync();
      final screenSrc =
          File('lib/Screens/expenses/ExpensesScreen.dart').readAsStringSync();
      final paymentSrc =
          File('lib/Widgets/expenses/ExpensePaymentDialog.dart')
              .readAsStringSync();
      final pickerSrc =
          File('lib/Widgets/expenses/PurchasedIngredientPicker.dart')
              .readAsStringSync();
      final detailSrc =
          File('lib/Widgets/expenses/ExpenseDetailSheet.dart')
              .readAsStringSync();

      // Bounded audit trail and error propagation
      expect(serviceSrc, contains('_maxAuditTrailEntries'));
      expect(serviceSrc, contains('_writeBlockedAuditEvent'));
      expect(serviceSrc, contains('bool throwOnError = true'));
      expect(serviceSrc, contains('Firestore requires ALL transaction.get()'));

      // Screen uses QoreShimmer, end-of-day normalization, Other slice, no raw error leak
      expect(screenSrc, contains('QoreKpiGridSkeleton'));
      expect(screenSrc, contains('QoreTopLoadingBar'));
      expect(screenSrc, contains('23,\n          59,\n          59,\n          999'));
      expect(screenSrc, contains('other_grouped'));
      expect(screenSrc, isNot(contains("Text('\$error'")));
      expect(screenSrc, isNot(contains('Failed to save budgets: \$e')));

      // Payment dialog parses commas safely and uses SingleChildScrollView + AppConstants
      expect(
        paymentSrc,
        contains("_amountController.text.replaceAll(',', '').trim()"),
      );
      expect(paymentSrc, contains('SingleChildScrollView'));
      expect(paymentSrc, contains('AppConstants.collectionExpenses'));
      expect(paymentSrc, isNot(contains("collection('expenses')")));

      // Picker disposes controllers inside dedicated dialog states
      expect(pickerSrc, contains('_AddPurchasedIngredientDialog'));
      expect(pickerSrc, contains('_EditIngredientQuantityDialog'));
      expect(pickerSrc, contains('void dispose()'));

      // Detail sheet checks role and sanitizes launchUrl
      expect(detailSrc, contains('_canManageExpense'));
      expect(detailSrc, contains('_launchSafeUrl'));
      expect(detailSrc, contains('LaunchMode.externalApplication'));
    });
  });
}
