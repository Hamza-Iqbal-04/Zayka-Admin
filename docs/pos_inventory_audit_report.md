# POS and Inventory Module Audit

**Prepared:** 14 December 2026  
**Assessment type:** Static code and Firestore rules review  
**Overall risk:** High until the P1 findings below are addressed

## Executive summary

The POS and inventory modules have useful protections already in place: POS mutations generally carry operation IDs, force clear uses a transaction for the records it finds, and purchase, production, and central-kitchen flows contain transactional logic. The main risks are at the boundaries between those workflows: authorization rules, offline retry processing, asynchronous inventory updates after payment, and large stocktake operations split across batches.

The most urgent issues are:

1. The inventory offline queue has no explicit Firestore rule and is denied by the project's default-deny rule.
2. Public reads of `Branch/{branchId}` expose the same document from which the client reads force-clear PIN fields. The client also accepts standard PINs for managers even when a custom PIN exists.
3. Several inventory authorization rules authorize against the new document scope without checking the existing scope; stocktake item subcollections do not check their parent scope.
4. Inventory deduction can mark an order complete after a recipe lookup failed, while prepared-dish paths can write in a transaction before later transaction reads.
5. Stocktake application and approval can partially commit and then leave a stale or retryable state that can overwrite or reapply stock changes.
6. The POS offline reconciler queries pending operations without the branch constraint required by its Firestore list rule, so scoped staff can have reconciliation rejected.

The reported generic table-action error is consistent with the POS error formatter: several low-level failures are collapsed into “Table action could not be completed. Refresh the floor plan and try again.” That message obscures the failure class; it does not by itself identify which underlying force-clear operation failed.

## Priority definitions

- **P1 — High:** Can cause unauthorized disclosure or changes, lost inventory operations, incorrect stock, or materially unreliable sales/inventory records. Address before relying on the affected workflow at scale.
- **P2 — Moderate:** Can cause operational disruption, delayed/incomplete reconciliation, or weaker local data protection. Plan a near-term fix.
- **P3 — Low:** Maintainability or lower-impact reliability concern.

## Scope and method

Reviewed the main POS mutation, lifecycle, query, register, payment, reservation, offline queue, and error-formatting paths; the primary inventory service, feature guard, stocktake, waste, purchase-order, production, prepared-dish, and offline queue paths; the Firestore rules and indexes; and relevant inventory Cloud Function triggers. The force-clear UI call sites were sampled to trace the user-visible error path.

This is a static review. No Flutter tests, Firestore emulator rules tests, deployed-environment checks, or live transaction exercises were run. The report does not claim a line-by-line review of every screen or unrelated module. Recommendations about actual production exposure should be checked against deployed rules and data configuration.

## Findings

### P1 — INV-01: Offline inventory queue is denied by Firestore rules

`OfflineInventoryQueue` writes to `offline_inventory_operations` ([offline_inventory_queue.dart:3-37](../lib/services/inventory/offline_inventory_queue.dart)). There is no matching rule for this collection, and the rules end in a wildcard that explicitly denies every otherwise unmatched read and write ([firestore.rules:3213-3219](../firestore.rules)).

**Impact:** Inventory actions queued while offline, and fallback deductions queued after transaction errors, cannot be uploaded or reconciled through this collection under these rules. The queue may report an attempted operation locally while the server rejects the write. This defeats the offline recovery path.

**Recommendation:** Add an explicit rule with authenticated actor and branch authorization, immutable operation identity, allowed status transitions, and payload validation. Verify every operation type is covered by that authorization. Add emulator rule cases for create, list, update, retry, and cross-branch access.

### P1 — POS-01: Public Branch document reads expose force-clear PIN material

`Branch/{branchId}` has `allow read: if true` for public QR/menu data ([firestore.rules:2385-2389](../firestore.rules)). Force-clear PIN verification reads `managerPin`, `posForceClearPinHash`, and `posForceClearPinSalt` from this document ([pos_firestore_mutation_service.dart:3734-3770](../lib/services/pos/pos_firestore_mutation_service.dart)). The code supports a plain-text branch or table manager PIN. The client-generated hash is two FNV-32 outputs rather than a password hashing function ([pos_firestore_mutation_service.dart:5740-5765](../lib/services/pos/pos_firestore_mutation_service.dart)). In addition, managers and super admins can use `1234` or `0000` even when a custom PIN is configured ([pos_firestore_mutation_service.dart:3812-3816](../lib/services/pos/pos_firestore_mutation_service.dart)).

**Impact:** A public reader can retrieve any PIN fields present in the public branch document. Even when only a hash is present, a short numeric PIN can be guessed offline. The manager override also makes a configured custom PIN ineffective against those standard values.

**Recommendation:** Keep public menu data separate from operational settings. Move PIN verification to a trusted server path or a restricted document that public clients cannot read. Remove plain-text PIN support and standard manager overrides; use a password-grade keyed hash on the server, rate-limit by actor and branch, and return narrowly scoped verification results.

### P1 — SEC-01: Inventory rules do not consistently bind access to the existing branch scope

Ingredient reads allow every staff user, while create/update authorization checks the submitted document scope only ([firestore.rules:2788-2791](../firestore.rules)). Recipes are readable by every staff member and create/update/delete have no branch-scope check ([firestore.rules:2794-2797](../firestore.rules)). Stocktake update similarly checks the new scope only, and nested stocktake items authorize staff with inventory permission without checking the parent stocktake's branch ([firestore.rules:2820-2828](../firestore.rules)). Production batch and purchase-order updates also check the submitted scope only ([firestore.rules:2837-2840](../firestore.rules), [firestore.rules:2875-2878](../firestore.rules)). `branch_orders` and `ck_alerts` allow any staff member to read and write any document ([firestore.rules:2843-2844](../firestore.rules), [firestore.rules:2852-2853](../firestore.rules)).

**Impact:** Staff can read ingredient stock/cost fields across branches. Where a role has the relevant inventory permission, checking only the new document permits re-scoping an existing document into the caller's branch. Nested stocktake records can be changed without proving access to their parent branch. Broad branch-order and alert rules also allow writes outside the caller's assigned scope.

**Recommendation:** Require access to both `resource.data` and `request.resource.data` on updates, validate that branch-scoped fields cannot be reassigned by client writes, and authorize nested documents through their parent. Restrict recipe access if recipe data is branch-specific. Replace broad staff writes with operation-specific permissions and branch checks. Test cross-branch read, create, update, delete, and parent-child cases.

### P1 — INV-02: Feature-config read failures can permanently skip queued work

`offlineSkipForType` converts any feature-config read failure into `feature_config_unavailable` ([inventory_feature_guard.dart:72-89](../lib/services/inventory/inventory_feature_guard.dart)). The sync worker treats every non-null skip as terminal `skipped_feature_disabled` and returns success rather than retrying ([offline_inventory_sync_service.dart:142-154](../lib/services/inventory/offline_inventory_sync_service.dart)). The skip message itself says to retry later, but the operation is no longer pending. The online recipe stock-control guard also returns `false` for every exception ([inventory_feature_guard.dart:60-70](../lib/services/inventory/inventory_feature_guard.dart)); deduction/restoration callers then return without applying the action.

**Impact:** A transient network, permission, or configuration error can silently suppress inventory deduction/restoration or permanently remove a queued operation from normal retries.

**Recommendation:** Treat only a confirmed disabled feature as terminal. Surface configuration-unavailable as retryable and keep the operation pending. For order stock control, fail visibly or enqueue a durable retry when the feature config cannot be read; do not treat an infrastructure error as “integration disabled.”

### P1 — INV-03: Inventory order deduction can be marked complete after recipe resolution failed

The fallback recipe query catches and logs errors, then returns an empty recipe map ([inventory_service.dart:1332-1395](../lib/services/inventory/inventory_service.dart)). The deduction transaction continues and marks `inventoryDeducted: true` and `inventoryDeductionStatus: completed` after item processing ([inventory_service.dart:1084-1129](../lib/services/inventory/inventory_service.dart)). An absent recipe and a failed lookup therefore converge on the same success state.

**Impact:** If the fallback query fails, including because of a permission, index, or transient Firestore error, the order can be permanently marked deducted without deducting its recipe ingredients. Existing recovery checks then see `inventoryDeducted == true` and will not retry it.

**Recommendation:** Return an explicit resolution result that distinguishes “no recipe configured” from “lookup failed.” Abort or mark `pending_review` on lookup failure. Only set `inventoryDeducted` after verifying every required item/ingredient path was handled, and persist unresolved item IDs for repair.

### P1 — INV-04: Prepared-dish deduction/restoration reads after transaction writes

For prepared portions, the inventory transaction calls `DishStockService.decrementOnSale`, which records a transaction update ([inventory_service.dart:1484-1518](../lib/services/inventory/inventory_service.dart), [dish_stock_service.dart:301-325](../lib/services/inventory/dish_stock_service.dart)). It later reads a recipe and ingredients using the same transaction ([inventory_service.dart:1667-1724](../lib/services/inventory/inventory_service.dart)). Restoration has the analogous write-before-later-reads order ([inventory_service.dart:1616-1644](../lib/services/inventory/inventory_service.dart)). Firestore transactions require reads to complete before writes.

**Impact:** Orders involving transferred/prepared portions can fail their inventory transaction. The caller may queue a retry, but the queue itself currently has no Firestore rule (INV-01), leaving affected deductions or restorations incomplete.

**Recommendation:** Build a complete read set first, including menu items, recipes, ingredients, operation records, and any restoration data. Then calculate and enqueue all transaction writes in a second phase. Add regression coverage for prepared stock, raw-recipe stock, and mixed prepared/raw orders.

### P1 — INV-05: Stocktake approval can double-apply after a partial batch failure

Approval claims the stocktake as `approving`, computes changes, then commits ingredient and movement writes in chunks. If a later commit fails, the catch resets the stocktake to `pending_approval` ([inventory_service.dart:649-671](../lib/services/inventory/inventory_service.dart), [inventory_service.dart:787-835](../lib/services/inventory/inventory_service.dart)). The already committed earlier chunks are not rolled back. A retry recalculates and applies the stored `physicalDelta` again ([inventory_service.dart:703-715](../lib/services/inventory/inventory_service.dart)).

**Impact:** A partial approval failure followed by retry can apply the same variance more than once and create duplicate movements. A stocktake with many items is more exposed because it spans multiple batch commits.

**Recommendation:** Give each stocktake/item application a deterministic operation record and make each chunk idempotent. Persist a per-chunk checkpoint and resume only incomplete chunks; never reset to a retryable status while prior chunks are committed without a recovery plan. Ensure movement IDs are deterministic too.

### P1 — INV-06: Immediate stocktake application has a stale-read window and partial completion state

`applyStocktake` reads ingredient snapshots outside a transaction and computes absolute `branchStocks.<branch> = actual` updates ([inventory_service.dart:406-458](../lib/services/inventory/inventory_service.dart)). It marks the stocktake `applying`, then commits ingredient and movement writes in one or more batches, marking `completed` only in the final batch ([inventory_service.dart:539-594](../lib/services/inventory/inventory_service.dart)).

**Impact:** A sale, receipt, or adjustment after the snapshot but before the batch commit can be overwritten by the absolute count. If a later batch fails, earlier stock changes and movements remain while the stocktake can remain `applying`, with no automatic resume/rollback path shown here.

**Recommendation:** Use a versioned compare-and-set against the stock values counted, or model the stocktake as a resumable operation with deterministic per-item application records. Detect intervening movements and require review instead of silently overwriting. Add an explicit recovery path for stale `applying` records.

### P1 — INV-07: Offline operations are not atomically claimed or uniquely deduplicated

Queue documents use random Firestore IDs and store `idempotencyKey` as ordinary data, so repeated keys still create separate documents ([offline_inventory_queue.dart:11-37](../lib/services/inventory/offline_inventory_queue.dart)). Reconciliation queries up to 50 pending records and changes a record to `processing` with a plain update rather than a transaction/lease claim ([offline_inventory_sync_service.dart:87-120](../lib/services/inventory/offline_inventory_sync_service.dart), [offline_inventory_sync_service.dart:132-173](../lib/services/inventory/offline_inventory_sync_service.dart)). Stale processing records are reclaimed after five minutes.

**Impact:** Two workers can process the same pending record. A crash after the business action but before the completed update can replay it after lease expiry. Whether that duplicates a stock change depends on each handler's own idempotency guard; the queue does not guarantee exactly-once execution.

**Recommendation:** Use deterministic operation document IDs or a unique operation ledger, transactionally claim with owner/lease/version, and make each handler idempotent on that operation ID. Track and reconcile operations that remain `processing` past lease expiry without blindly replaying them.

### P1 — POS-02: Payment completion and inventory deduction are separate acknowledgements

The POS payment transaction completes first, then schedules inventory deduction with `unawaited` ([pos_firestore_mutation_service.dart:1039-1047](../lib/services/pos/pos_firestore_mutation_service.dart)). The helper loads the order and starts deduction asynchronously; errors are logged but not returned to the payment caller ([pos_firestore_mutation_service.dart:1169-1198](../lib/services/pos/pos_firestore_mutation_service.dart)). There is a recovery scan, but it is best effort and limited to orders from the last two days and 50 results per run ([pos_service.dart:433-454](../lib/services/pos/pos_service.dart)).

**Impact:** A paid order can be shown as successful while its inventory deduction is pending or failed. Client exit, prolonged failure, queue-rule denial, or recovery limits can leave sales and stock out of sync.

**Recommendation:** Persist an inventory outbox/required-deduction record in the same transaction as payment finalization, or trigger deduction from a trusted backend event with durable retry. Surface `pending`/`failed` status to operations and reconcile without a fixed small result cap.

### P1 — POS-03: Force-clear failures lose actionable detail at the UI boundary

The force-clear screens catch all errors and pass them to `PosService.displayTableActionError` ([DineInFloorPlanPanel.dart:1834-1859](../lib/Screens/pos/DineInFloorPlanPanel.dart), [PosCartPanel.dart:3441-3465](../lib/Screens/pos/PosCartPanel.dart)). The formatter maps permission and internal/converted-future failures to generic table-action messages ([pos_service.dart:1953-1961](../lib/services/pos/pos_service.dart), [pos_service.dart:2043-2065](../lib/services/pos/pos_service.dart), [pos_service.dart:2156-2165](../lib/services/pos/pos_service.dart)).

**Impact:** The user sees a refresh prompt without knowing whether the PIN was rejected, access was denied, table state changed, a candidate query failed, the transaction timed out, or a rule/index is missing. This matches the class of symptom reported for Force Clear, though it does not prove which backend cause occurred.

**Recommendation:** Preserve typed error reasons for expected conditions (PIN, permission, stale state, offline, too many linked records) and show a safe actionable message for each. Log a correlation/operation ID and retain the original Firebase code in diagnostics instead of replacing all failures with one message.

### P1 — POS-04: POS offline reconciliation query does not satisfy branch-scoped list rules

The offline reconciler queries `pos_client_operations` using only `syncStatus == pending` and a global limit of 500, then filters records to the actor's branches in client code ([offline_pos_sync_service.dart:56-69](../lib/services/pos/offline_pos_sync_service.dart)). The Firestore list rule requires each returned document to match the staff member's branch scope ([firestore.rules:1998-2003](../firestore.rules)); its helper checks branch fields on the query ([firestore.rules:632-642](../firestore.rules)). The client query does not constrain `branchIds`, `branchId`, or `restaurantId`.

**Impact:** Firestore cannot prove the unscoped query returns only documents the caller may list, so ordinary branch-scoped staff can have the entire reconciliation query rejected. The outer handler logs and exits, leaving pending operations unsynced. For a super admin who can run the query, the global 500-record cap can still hide later records behind a backlog from other branches.

**Recommendation:** Query separately for each authorized branch using a branch constraint compatible with the list rule, then deduplicate and page with a stable cursor. Add rules tests proving that authorized branch queries work and cross-branch queries fail. Record oldest pending age per branch so backlog starvation is visible.

### P2 — POS-05: Local offline order vault encodes data but does not encrypt or securely authenticate it

The local vault serializes complete order payloads, then base64-encodes them and computes `SHA256(payload + hard-coded salt)` ([offline_pos_storage_queue.dart:102-109](../lib/services/pos/offline_pos_storage_queue.dart), [offline_pos_storage_queue.dart:270-316](../lib/services/pos/offline_pos_storage_queue.dart)).

**Impact:** Anyone with access to browser local storage or terminal preferences can decode customer/order data, including names and phone numbers. Because the salt is in the application and the digest is not a keyed MAC, it does not protect against a determined local tamperer.

**Recommendation:** Store the minimum necessary customer data offline, use platform-backed encryption where available, and use server validation/deduplication as the trust boundary. Treat a local checksum as corruption detection only, not tamper-proofing.

### P2 — INV-08: Inventory query helper converts read failures into empty inventory results

`InventoryBranchQueryHelper` catches query failures and returns an empty list for both one-branch and chunked reads; stream errors are also converted to empty emissions ([inventory_branch_query_helper.dart:84-109](../lib/services/inventory/inventory_branch_query_helper.dart), [inventory_branch_query_helper.dart:142-181](../lib/services/inventory/inventory_branch_query_helper.dart)).

**Impact:** Permission, index, quota, or network failures can look like “no ingredients/records exist.” Screens may present incomplete inventory as valid empty data, and chunked reads can silently return partial results.

**Recommendation:** Return a typed result that distinguishes success-empty, partial failure, and total failure. Keep branch-scoped access checks, but show retry/error UI rather than presenting an empty list as authoritative.

### P2 — SEC-02: Append-only stock ledger accepts writes from any staff member with branch scope

`stock_movements` prevents updates and deletes, but allows any staff member to create a movement if the submitted data has an accessible branch scope ([firestore.rules:2800-2803](../firestore.rules)).

**Impact:** A staff client can append fabricated movement history even without the role that can adjust stock. The ledger is immutable after insertion, so false entries require a compensating record and weaken auditability.

**Recommendation:** Restrict creation to inventory-authorized roles or trusted backend code, validate movement types and required source references, and tie movements to a verified operation record.

### P3 — INV-09: Inventory service has a legacy duplicate implementation

Both `lib/services/inventory/inventory_service.dart` and `lib/services/inventory/InventoryService.dart` define an inventory service implementation. No imports of the uppercase legacy path were found in `lib/` during this review.

**Impact:** A future change may be made to the inactive copy while runtime code continues to use the lowercase file, or callers may accidentally import different behavior.

**Recommendation:** Remove the unused duplicate or clearly mark and enforce a migration boundary. Keep one authoritative implementation.

## Remediation order

1. Remove the public PIN exposure and standard PIN override; separate public menu data from private branch/POS settings.
2. Add and test explicit offline inventory queue rules. Tighten inventory rules to check both existing and requested branch scope, including nested records.
3. Fix transaction read ordering and ensure failed recipe resolution cannot mark orders deducted.
4. Make offline operation identity and claims atomic and idempotent; keep transient feature-config failures retryable.
5. Make stocktake apply/approval resumable and idempotent across partial batch commits, with conflict detection for concurrent stock movements.
6. Persist an inventory outbox with payment finalization and reconcile every pending order durably.
7. Improve force-clear diagnostics and branch-aware POS queue paging; then address local vault encryption and empty-on-error query handling.
8. Add Firestore emulator rules tests and transaction/recovery tests for the identified edge cases before deployment.

## Verification status and limitations

No tests or emulator checks were run for this audit. The source and rules observations above are static findings; Firestore SDK behavior, deployed rules, current indexes, and production data shape still need environment-level verification. A large pre-existing set of unrelated workspace modifications was present before this report was added and was left untouched.
