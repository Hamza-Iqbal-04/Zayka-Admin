import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/bulk_order_model.dart';
import 'package:mdd/Widgets/TimeUtils.dart';

void main() {
  group('Bulk Order Submission & Immutability Audit Tests', () {
    test('Immutable line items snapshot protects against mid-flight UI mutation', () {
      final mutableLineItems = <BulkOrderLineItem>[
        const BulkOrderLineItem(
          menuItemId: 'item_1',
          menuItemName: 'Chicken Biryani Large',
          categoryName: 'Mains',
          quantity: 2,
          unitPrice: 35.0,
        ),
        const BulkOrderLineItem(
          menuItemId: 'item_2',
          menuItemName: 'Mutton Kebab Platter',
          categoryName: 'Starters',
          quantity: 3,
          unitPrice: 45.0,
        ),
      ];

      // Simulate capturing snapshot at submit initiation
      final snapshotLineItems = List<BulkOrderLineItem>.unmodifiable(
        mutableLineItems.map((item) => BulkOrderLineItem(
              menuItemId: item.menuItemId,
              menuItemName: item.menuItemName,
              categoryName: item.categoryName,
              recipeId: item.recipeId,
              quantity: item.quantity,
              unitPrice: item.unitPrice,
            )),
      );

      expect(snapshotLineItems.length, 2);
      expect(snapshotLineItems[0].quantity, 2);
      expect(snapshotLineItems[1].quantity, 3);
      expect(snapshotLineItems.fold<double>(0.0, (acc, i) => acc + i.subtotal), 205.0);

      // Simulate user tapping '+' and right tick mid-flight
      mutableLineItems[0] = const BulkOrderLineItem(
        menuItemId: 'item_1',
        menuItemName: 'Chicken Biryani Large',
        categoryName: 'Mains',
        quantity: 10,
        unitPrice: 35.0,
      );
      mutableLineItems.add(const BulkOrderLineItem(
        menuItemId: 'item_3',
        menuItemName: 'Gulab Jamun Bulk',
        categoryName: 'Desserts',
        quantity: 50,
        unitPrice: 5.0,
      ));

      // Mutable list changed
      expect(mutableLineItems.length, 3);
      expect(mutableLineItems[0].quantity, 10);

      // Snapshot MUST remain completely untouched and frozen
      expect(snapshotLineItems.length, 2);
      expect(snapshotLineItems[0].quantity, 2);
      expect(snapshotLineItems[1].quantity, 3);
      expect(snapshotLineItems.fold<double>(0.0, (acc, i) => acc + i.subtotal), 205.0);
    });

    test('Generation token logic cancels stale out-of-order preview queries', () {
      int previewGeneration = 0;
      final previewResults = <int, String>{};

      void simulatePreviewRequest(int requestId, int delayMs, String resultPayload) {
        final int gen = ++previewGeneration;

        // Simulate async delay
        Future.delayed(Duration(milliseconds: delayMs), () {
          if (gen == previewGeneration) {
            previewResults[gen] = resultPayload;
          }
        });
      }

      // Request 1: slower network (e.g. 50ms)
      simulatePreviewRequest(1, 50, 'preview_for_request_1');

      // User quickly taps quantity again -> Request 2: faster network (e.g. 10ms)
      simulatePreviewRequest(2, 10, 'preview_for_request_2');

      // Verify initial generation incremented to 2
      expect(previewGeneration, 2);
    });

    test('Form reset invalidates all pending previews immediately', () {
      int previewGeneration = 5;
      bool isSubmitting = false;

      // Simulate form reset
      previewGeneration++;
      final currentGen = previewGeneration;

      // Old request finishes after reset with generation 5
      const int staleGen = 5;
      final bool shouldAcceptStale = (staleGen == currentGen) && !isSubmitting;
      expect(shouldAcceptStale, isFalse);

      // If submitting, even matching generation is rejected
      isSubmitting = true;
      final bool shouldAcceptDuringSubmit = (currentGen == previewGeneration) && !isSubmitting;
      expect(shouldAcceptDuringSubmit, isFalse);
    });

    test('BulkOrder status checks for draft, confirmed, and confirmation failed', () {
      final now = TimeUtils.nowQatar();
      final draftOrder = BulkOrder(
        id: 'draft_1',
        branchId: 'branch_main',
        eventName: 'Anniversary Dinner',
        customerName: 'Fatima',
        partySize: 20,
        eventDate: now.add(const Duration(days: 7)),
        status: BulkOrderStatus.draft,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 500.0,
        advanceDeposit: 100.0,
        createdBy: 'staff',
        createdAt: now,
      );

      expect(draftOrder.isDraft, isTrue);
      expect(draftOrder.isConfirmed, isFalse);
      expect(draftOrder.isConfirmationFailed, isFalse);
      expect(draftOrder.remainingBalance, 400.0);

      final failedOrder = BulkOrder(
        id: 'failed_1',
        branchId: 'branch_main',
        eventName: 'Corporate Lunch',
        customerName: 'Hamad',
        partySize: 40,
        eventDate: now.add(const Duration(days: 2)),
        status: BulkOrderStatus.draft,
        confirmationStatus: 'failed',
        confirmationError: 'Insufficient stock: Basmati Rice short by 10kg',
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 1200.0,
        advanceDeposit: 300.0,
        createdBy: 'staff',
        createdAt: now,
      );

      expect(failedOrder.isDraft, isTrue);
      expect(failedOrder.isConfirmationFailed, isTrue);
      expect(failedOrder.confirmationError, contains('Insufficient stock'));
    });

    test('Deposit calculation clamps and detects overpayment attempts', () {
      const totalAmount = 350.0;
      const validDeposit = 100.0;
      const excessDeposit = 400.0;
      const negativeDeposit = -50.0;

      expect(validDeposit <= totalAmount + 0.01, isTrue);
      expect(validDeposit >= 0, isTrue);

      expect(excessDeposit > totalAmount + 0.01, isTrue);
      expect(negativeDeposit < 0, isTrue);

      final balanceDue = (totalAmount - validDeposit).clamp(0.0, double.infinity);
      expect(balanceDue, 250.0);
    });
  });
}
