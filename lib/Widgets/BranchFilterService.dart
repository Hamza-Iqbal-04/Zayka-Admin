import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

/// Service to manage branch filter state across Dashboard and Orders screens.
/// Only relevant for SuperAdmin users with multiple branches.
class BranchFilterService with ChangeNotifier {
  FirebaseFirestore get _db => FirebaseFirestore.instance;

  /// Sentinel value for "All Branches" selection (used because PopupMenuButton
  /// doesn't fire onSelected for null values)
  static const String allBranchesValue = '__all_branches__';

  String? _selectedBranchId; // null = "All Branches"
  final Map<String, String> _branchNames = {}; // Cache: branchId -> branchName
  bool _isLoaded = false;

  /// Currently selected branch ID (null means "All Branches")
  String? get selectedBranchId => _selectedBranchId;

  /// Whether branch names have been loaded
  bool get isLoaded => _isLoaded;

  /// Get branch name by ID (returns ID if name not cached)
  String getBranchName(String branchId) {
    return _branchNames[branchId] ?? branchId;
  }

  /// Get all cached branch names
  Map<String, String> get branchNames => Map.unmodifiable(_branchNames);

  /// Select a specific branch (or allBranchesValue for "All Branches")
  /// Always notifies listeners to ensure UI refresh when user makes explicit selection
  void selectBranch(String? branchId) {
    // Convert sentinel value to null (internal representation)
    final normalized = branchId?.trim();
    if (normalized == null ||
        normalized.isEmpty ||
        normalized == allBranchesValue) {
      _selectedBranchId = null;
    } else {
      _selectedBranchId = normalized;
    }
    debugPrint('BranchFilterService: Selected branch = $_selectedBranchId');
    notifyListeners();
  }

  /// Convenience method to clear the branch filter selection
  void clearSelection() => selectBranch(null);

  /// Get branchIds to filter by based on selection
  /// - If a specific branch is selected, return [selectedBranchId]
  /// - If "All Branches" (null), return the full list
  List<String> getFilterBranchIds(List<String> userBranchIds) {
    final uniqueBranchIds = userBranchIds.toSet().toList();
    final effectiveBranchId = effectiveSelectedBranchId(uniqueBranchIds);
    if (effectiveBranchId != null) {
      return [effectiveBranchId];
    }
    return uniqueBranchIds;
  }

  /// Returns the concrete branch selected by the user, or the user's only
  /// branch. Returns null only when the current scope can truly view all
  /// accessible branches.
  String? effectiveSelectedBranchId(List<String> userBranchIds) {
    final uniqueBranchIds = userBranchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (_selectedBranchId != null &&
        uniqueBranchIds.contains(_selectedBranchId)) {
      return _selectedBranchId;
    }
    if (uniqueBranchIds.length == 1) return uniqueBranchIds.first;
    return null;
  }

  final Set<String> _loadingIds = {};

  /// Load branch names from Firestore for the given branch IDs
  Future<void> loadBranchNames(List<String> branchIds) async {
    final toLoad = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .where(
            (id) => !_branchNames.containsKey(id) && !_loadingIds.contains(id))
        .toList();
    if (toLoad.isEmpty) return;

    _loadingIds.addAll(toLoad);

    try {
      // Fetch branch documents in parallel
      final futures =
          toLoad.map((id) => _db.collection('Branch').doc(id).get()).toList();

      final snapshots = await Future.wait(futures);

      for (final snap in snapshots) {
        if (snap.exists) {
          final data = snap.data();
          _branchNames[snap.id] = data?['name']?.toString() ?? snap.id;
        } else {
          // Document does not exist: cache the ID to prevent infinite reloading loops
          _branchNames[snap.id] = snap.id;
        }
      }

      _isLoaded = true;
      notifyListeners();
    } catch (e) {
      debugPrint('Error loading branch names: $e');
      // Cache fallbacks on failure so we do not retry querying them in a loop
      for (final id in toLoad) {
        _branchNames[id] = id;
      }
      _isLoaded = true;
      notifyListeners();
    } finally {
      _loadingIds.removeAll(toLoad);
    }
  }

  /// Clear filter (reset to "All Branches")
  void clearFilter() {
    _selectedBranchId = null;
    notifyListeners();
  }

  /// Reset service state
  void reset() {
    _selectedBranchId = null;
    _branchNames.clear();
    _isLoaded = false;
    notifyListeners();
  }

  /// Validate current selection against a list of valid branch IDs
  /// Call this when UserScope updates (e.g., branch removed from profile)
  void validateSelection(List<String> validBranchIds) {
    final uniqueBranchIds = validBranchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    String? nextSelection = _selectedBranchId;

    if (uniqueBranchIds.length == 1) {
      nextSelection = uniqueBranchIds.first;
    } else if (_selectedBranchId != null &&
        !uniqueBranchIds.contains(_selectedBranchId)) {
      nextSelection = null; // Reset to "All" if selection is no longer valid
    }

    if (nextSelection != _selectedBranchId) {
      _selectedBranchId = nextSelection;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        notifyListeners();
      });
    }
  }
}
