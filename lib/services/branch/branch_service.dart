import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';

class BranchService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _branchCol =>
      _db.collection(AppConstants.collectionBranch);

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _db.collection(AppConstants.collectionIngredients);

  /// Creates a new branch and ensures all existing ingredients across the
  /// network are patched with 0.0 slots for this new branch.
  Future<String> createBranch(Map<String, dynamic> branchData) async {
    final docRef = _branchCol.doc();
    final newBranchId = docRef.id;

    final batch = _db.batch();

    // 1. Create the branch document
    batch.set(docRef, {
      ...branchData,
      'createdAt': FieldValue.serverTimestamp(),
    });

    // 2. Patch all existing ingredients to include the new branch
    final ingredientsSnap = await _ingredientsCol.get();
    int updateCount = 0;
    WriteBatch currentBatch = _db.batch();

    // We still write the branch doc in the first batch, but we might exceed 500
    // total ops. To be perfectly safe, we'll write the branch immediately,
    // then batch update the ingredients.
    await docRef.set({
      ...branchData,
      'createdAt': FieldValue.serverTimestamp(),
    });

    for (final ingDoc in ingredientsSnap.docs) {
      currentBatch.update(ingDoc.reference, {
        'branchIds': FieldValue.arrayUnion([newBranchId]),
        'branchStocks.$newBranchId': 0.0,
        'branchReservedStocks.$newBranchId': 0.0,
        'branchInTransitStocks.$newBranchId': 0.0,
      });

      updateCount++;
      if (updateCount >= 499) { // Firestore batch limit is 500
        await currentBatch.commit();
        currentBatch = _db.batch();
        updateCount = 0;
      }
    }

    if (updateCount > 0) {
      await currentBatch.commit();
    }

    return newBranchId;
  }
}
