import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/BranchSelectorDialog.dart';
import '../../Widgets/RestaurantStatusService.dart';
import '../../Widgets/timings/working_hours_utils.dart';
import '../../constants.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/industry_context_extension.dart';
import '../core/ConnectionUtils.dart';
import '../large/RestaurantTimingScreenLarge.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../theme/app_theme_tokens.dart';
import '../../Widgets/timings/ShiftEditDialog.dart';

class RestaurantTimingScreen extends StatefulWidget {
  const RestaurantTimingScreen({super.key});

  @override
  State<RestaurantTimingScreen> createState() => _RestaurantTimingScreenState();
}

class _RestaurantTimingScreenState extends State<RestaurantTimingScreen> {
  bool _isLoading = true;
  bool _isSaving = false;
  bool _hasError = false;
  String? _errorMessage;
  Map<String, dynamic> _workingHours = {};
  Map<String, dynamic> _originalWorkingHours =
      {}; // Track original for unsaved changes

  // SuperAdmin branch selection
  String? _selectedBranchId;

  // Kitchen Operations - Preparation Time
  static const int _minEstimatedTime = 10;
  static const int _maxEstimatedTime = 90;
  static const int _defaultEstimatedTime = 20;
  static const int _warningThreshold = 60; // Warn if setting above this
  static const int _maxRetries = 3; // Retry attempts for failed updates

  int _preparationTime = _defaultEstimatedTime;
  int _lastSavedPrepTime = _defaultEstimatedTime; // For rollback on error
  bool _isUpdatingPrepTime = false;
  DateTime? _lastPrepTimeUpdate; // Debounce tracking
  DateTime?
      _estimatedTimeLastUpdatedAt; // When it was last updated in Firestore
  StreamSubscription<DocumentSnapshot>? _branchSubscription; // Real-time sync
  int _retryCount = 0; // Current retry attempt

  // Ordered list of days
  final List<String> _days = [
    'monday',
    'tuesday',
    'wednesday',
    'thursday',
    'friday',
    'saturday',
    'sunday'
  ];

  // Track if user made changes
  bool get _hasUnsavedChanges {
    return _workingHours.toString() != _originalWorkingHours.toString();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initializeScreen());
  }

  @override
  void dispose() {
    _branchSubscription?.cancel();
    super.dispose();
  }

  // --- Initialization ---

  Future<void> _initializeScreen() async {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();

    // Wait for userScope to load if needed
    if (!userScope.isLoaded) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
      _initializeScreen();
      return;
    }

    // Use specific branch from filter if one is selected,
    // otherwise default to first assigned branch
    String? targetBranchId;
    if (branchFilter.selectedBranchId != null &&
        userScope.branchIds.contains(branchFilter.selectedBranchId)) {
      targetBranchId = branchFilter.selectedBranchId;
    } else if (userScope.branchIds.isNotEmpty) {
      targetBranchId = userScope.branchIds.first;
    }

    if (targetBranchId != null) {
      setState(() {
        _selectedBranchId = targetBranchId;
      });
      await _loadTimings();
    } else {
      setState(() {
        _isLoading = false;
        _hasError = true;
        _errorMessage = 'No branch assigned to your account.';
      });
    }
  }

  // --- Data Loading ---

  Future<void> _loadTimings() async {
    if (_selectedBranchId == null || _selectedBranchId!.isEmpty) {
      setState(() {
        _isLoading = false;
        _hasError = true;
        _errorMessage = 'No branch selected.';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _hasError = false;
      _errorMessage = null;
    });

    try {
      final doc = await FirebaseFirestore.instance
          .collection(AppConstants.collectionBranch)
          .doc(_selectedBranchId)
          .get()
          .timeout(const Duration(seconds: 15));

      if (!mounted) return;

      if (doc.exists) {
        _parseEstimatedTimeFromDoc(doc.data()!);
        _parseWorkingHoursFromDoc(doc.data()!);
      } else {
        _initializeDefaultTimings();
      }

      // Start real-time listener for external updates to estimatedTime
      _startEstimatedTimeListener();
    } catch (e) {
      debugPrint("Error loading timings: $e");
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasError = true;
          _errorMessage =
              'Failed to load timings for $_selectedBranchId. Please check your connection.';
        });
      }
    }
  }

  /// Parse estimated time and timestamp from Firestore document
  void _parseEstimatedTimeFromDoc(Map<String, dynamic> data) {
    // Load estimated time with robust type handling
    final rawPrepTime = data['estimatedTime'];
    int parsedTime = _defaultEstimatedTime;

    if (rawPrepTime is int) {
      parsedTime = rawPrepTime;
    } else if (rawPrepTime is double) {
      parsedTime = rawPrepTime.round();
    } else if (rawPrepTime is String) {
      parsedTime = int.tryParse(rawPrepTime) ?? _defaultEstimatedTime;
    }

    // Clamp to valid bounds
    _preparationTime = parsedTime.clamp(_minEstimatedTime, _maxEstimatedTime);
    _lastSavedPrepTime = _preparationTime;

    // Parse last updated timestamp
    final rawTimestamp = data['estimatedTimeUpdatedAt'];
    if (rawTimestamp is Timestamp) {
      _estimatedTimeLastUpdatedAt = rawTimestamp.toDate();
    } else {
      _estimatedTimeLastUpdatedAt = null;
    }
  }

  /// Parse working hours from Firestore document
  void _parseWorkingHoursFromDoc(Map<String, dynamic> data) {
    if (data.containsKey('workingHours')) {
      final loadedHours = WorkingHoursUtils.cloneWorkingHours(
        Map<String, dynamic>.from(data['workingHours']),
      );
      setState(() {
        _workingHours = loadedHours;
        _originalWorkingHours =
            WorkingHoursUtils.cloneWorkingHours(loadedHours);
        _isLoading = false;
      });
    } else {
      _initializeDefaultTimings();
    }
  }

  /// Start real-time listener for estimatedTime changes from other admins
  void _startEstimatedTimeListener() {
    _branchSubscription?.cancel(); // Cancel any existing subscription

    if (_selectedBranchId == null || _selectedBranchId!.isEmpty) return;

    _branchSubscription = FirebaseFirestore.instance
        .collection(AppConstants.collectionBranch)
        .doc(_selectedBranchId)
        .snapshots()
        .listen((snapshot) {
      if (!mounted || !snapshot.exists) return;

      final data = snapshot.data()!;
      final rawPrepTime = data['estimatedTime'];
      int newPrepTime = _defaultEstimatedTime;

      if (rawPrepTime is int) {
        newPrepTime = rawPrepTime;
      } else if (rawPrepTime is double) {
        newPrepTime = rawPrepTime.round();
      } else if (rawPrepTime is String) {
        newPrepTime = int.tryParse(rawPrepTime) ?? _defaultEstimatedTime;
      }

      newPrepTime = newPrepTime.clamp(_minEstimatedTime, _maxEstimatedTime);

      // Only update if value changed externally (not from our own update)
      // and we're not currently in the middle of updating
      if (newPrepTime != _lastSavedPrepTime && !_isUpdatingPrepTime) {
        setState(() {
          _preparationTime = newPrepTime;
          _lastSavedPrepTime = newPrepTime;

          // Update timestamp
          final rawTimestamp = data['estimatedTimeUpdatedAt'];
          if (rawTimestamp is Timestamp) {
            _estimatedTimeLastUpdatedAt = rawTimestamp.toDate();
          }
        });

        // Show notification that value was updated externally
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                  'ℹ️ Estimated time updated to $newPrepTime mins by another admin'),
              backgroundColor: Colors.blue,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 3),
            ),
          );
        }
      }
    }, onError: (e) {
      debugPrint('Real-time listener error: $e');
    });
  }

  void _initializeDefaultTimings() {
    final defaultHours = WorkingHoursUtils.createDefaultWorkingHours();
    setState(() {
      _workingHours = defaultHours;
      _originalWorkingHours = WorkingHoursUtils.cloneWorkingHours(defaultHours);
      _isLoading = false;
    });
  }

  // --- Validation ---

  String? _validateSlots(String day) {
    final validation = WorkingHoursUtils.validateWorkingHours(_workingHours);
    return validation.errorForDay(day);
  }

  bool _validateAllSlots() {
    final validation = WorkingHoursUtils.validateWorkingHours(_workingHours);
    if (!validation.isValid) {
      final message = validation.firstErrorMessage ??
          'Please fix the highlighted schedule issues.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('⚠️ $message'),
          backgroundColor: Colors.orange,
        ),
      );
      return false;
    }
    return true;
  }

  // --- Actions & Logic ---

  Future<bool> _onWillPop() async {
    if (!_hasUnsavedChanges) return true;

    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange[700]),
            const SizedBox(width: 12),
            const Text('Unsaved Changes'),
          ],
        ),
        content: const Text(
            'You have unsaved changes. Are you sure you want to leave without saving?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _saveTimings() async {
    if (_selectedBranchId == null || _selectedBranchId!.isEmpty) {
      showAppErrorDialog(context, Exception('No Branch selected'));
      return;
    }

    if (!await ConnectionUtils.hasInternetConnection()) {
      if (mounted) {
        showAppErrorDialog(context, Exception('No internet connection. Please check your network and try again.'));
      }
      return;
    }

    // Validate all slots before saving
    if (!_validateAllSlots()) return;

    setState(() => _isSaving = true);

    try {
      final validation = WorkingHoursUtils.validateWorkingHours(_workingHours);
      if (!validation.isValid) {
        if (!mounted) return;
        showAppErrorDialog(
          context,
          Exception(validation.firstErrorMessage ?? 'Invalid schedule'),
        );
        setState(() => _isSaving = false);
        return;
      }

      if (!mounted) return;
      final userScope = context.read<UserScopeService>();
      final actorName = userScope.displayName.trim().isNotEmpty
          ? userScope.displayName.trim()
          : (userScope.userEmail.trim().isNotEmpty ? userScope.userEmail.trim() : 'Admin');

      await RestaurantStatusService.updateTimingConfig(
        branchId: _selectedBranchId!,
        updates: {'workingHours': validation.normalizedWorkingHours},
        description: 'Updated working hours',
        actorName: actorName,
      ).timeout(const Duration(seconds: 15));

      if (mounted) {
        final branchName = context.read<BranchFilterService>().getBranchName(_selectedBranchId!);

        // Update original to match saved state
        _workingHours = validation.normalizedWorkingHours;
        _originalWorkingHours = WorkingHoursUtils.cloneWorkingHours(
            validation.normalizedWorkingHours);

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✅ Timings updated for $branchName!'),
            backgroundColor: Colors.green,
            behavior: SnackBarBehavior.floating,
          ),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(RestaurantStatusService.displayError(e)),
        );
        setState(() => _isSaving = false);
      }
    }
  }

  void _copyMondayToAll() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Apply to All Days?'),
        content: const Text(
            'This will overwrite all other days with Monday\'s schedule. Are you sure?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () {
              setState(() {
                final mondayData = _workingHours['monday'];
                if (mondayData != null) {
                  for (var day in _days) {
                    if (day != 'monday') {
                      _workingHours[day] = {
                        'isOpen': mondayData['isOpen'] ?? true,
                        'slots': List.from((mondayData['slots'] as List? ?? [])
                            .map((s) => Map.from(s))),
                      };
                    }
                  }
                }
              });
              Navigator.pop(context);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                    content: Text('Applied Monday\'s schedule to all days')),
              );
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );
  }

  // --- Kitchen Operations ---

  Future<void> _updatePreparationTime(int newValue,
      {bool skipConfirmation = false}) async {
    if (_selectedBranchId == null || _selectedBranchId!.isEmpty) return;

    // Clamp to valid bounds
    final clampedValue = newValue.clamp(_minEstimatedTime, _maxEstimatedTime);

    // Debounce: prevent rapid updates (minimum 500ms between saves)
    final now = DateTime.now();
    if (_lastPrepTimeUpdate != null &&
        now.difference(_lastPrepTimeUpdate!).inMilliseconds < 500) {
      return;
    }

    // Skip if value hasn't actually changed
    if (clampedValue == _lastSavedPrepTime) return;

    // Show warning for high values (60+ mins)
    if (!skipConfirmation && clampedValue >= _warningThreshold) {
      final shouldProceed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.orange[700]),
              const SizedBox(width: 12),
              const Text('High Estimated Time'),
            ],
          ),
          content: Text(
            'Setting estimated time to $clampedValue minutes may significantly impact customer experience. '
            'Are you sure you want to proceed?',
          ),
          actions: [
            TextButton(
              onPressed: () {
                // Revert slider to last saved value
                setState(() => _preparationTime = _lastSavedPrepTime);
                Navigator.pop(context, false);
              },
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
              child: const Text('Confirm'),
            ),
          ],
        ),
      );

      if (shouldProceed != true) return;
    }

    // Check connectivity before attempting update
    final hasConnection = await ConnectionUtils.hasInternetConnection();
    if (!hasConnection) {
      if (mounted) {
        setState(() => _preparationTime = _lastSavedPrepTime);
        showAppErrorDialog(
          context,
          Exception('No internet connection. Please try again.'),
        );
      }
      return;
    }

    setState(() => _isUpdatingPrepTime = true);
    _lastPrepTimeUpdate = now;
    _retryCount = 0;

    await _performUpdateWithRetry(clampedValue);
  }

  /// Performs the Firestore update with exponential backoff retry logic
  Future<void> _performUpdateWithRetry(int clampedValue) async {
    try {
      final userScope = context.read<UserScopeService>();
      final actorName = userScope.displayName.trim().isNotEmpty
          ? userScope.displayName.trim()
          : (userScope.userEmail.trim().isNotEmpty ? userScope.userEmail.trim() : 'Admin');

      await RestaurantStatusService.updateTimingConfig(
        branchId: _selectedBranchId!,
        updates: {'estimatedTime': clampedValue},
        description: 'Updated estimated prep time to $clampedValue mins',
        actorName: actorName,
      ).timeout(const Duration(seconds: 10));

      // Update last saved value and timestamp on success
      _lastSavedPrepTime = clampedValue;
      _estimatedTimeLastUpdatedAt = DateTime.now();
      _retryCount = 0;

      // Haptic feedback on success
      HapticFeedback.lightImpact();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✅ Estimated time updated to $clampedValue mins'),
            backgroundColor: Colors.green,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      debugPrint(
          'Error updating estimated time (attempt ${_retryCount + 1}): $e');

      // Retry with exponential backoff
      if (_retryCount < _maxRetries) {
        _retryCount++;
        final delaySeconds = 1 << (_retryCount - 1); // 1s, 2s, 4s
        debugPrint('Retrying in $delaySeconds seconds...');

        await Future.delayed(Duration(seconds: delaySeconds));

        if (mounted) {
          await _performUpdateWithRetry(clampedValue);
        }
        return;
      }

      // All retries exhausted - rollback and show error
      if (mounted) {
        setState(() => _preparationTime = _lastSavedPrepTime);

        // Haptic feedback for error
        HapticFeedback.heavyImpact();

        showAppErrorDialog(
          context,
          Exception(
            '${RestaurantStatusService.displayError(e)} Reverted to $_lastSavedPrepTime mins.',
          ),
        );
      }
    } finally {
      if (mounted && _retryCount == 0) {
        // Only set loading false if we're done (not retrying)
        setState(() => _isUpdatingPrepTime = false);
      } else if (mounted && _retryCount >= _maxRetries) {
        setState(() => _isUpdatingPrepTime = false);
      }
    }
  }

  Widget _buildKitchenOperationsCard() {
    // Don't show card while initial data is loading
    if (_isLoading) {
      return const SizedBox.shrink();
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = context.appColors;

    return Semantics(
      label: 'Kitchen Operations. Estimated time is $_preparationTime minutes. '
          'Use slider to adjust between $_minEstimatedTime and $_maxEstimatedTime minutes.',
      child: Card(
        color: colors.surface,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        elevation: isDark ? 0 : 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: isDark
                ? Colors.orange.withValues(alpha: 0.45)
                : Colors.orange.shade200,
            width: 1,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.orange.withValues(alpha: 0.16)
                          : Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.restaurant,
                        color: isDark
                            ? Colors.orange.shade300
                            : Colors.orange.shade700,
                        size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${context.industryStrings.business} Operations',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Adjust estimated time during busy hours',
                          style: TextStyle(
                              fontSize: 12, color: colors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  if (_isUpdatingPrepTime)
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.orange,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Icon(Icons.timer_outlined,
                      size: 18, color: colors.textSecondary),
                  const SizedBox(width: 8),
                  Text(
                    'Estimated Time:',
                    style: TextStyle(
                      fontWeight: FontWeight.w500,
                      fontSize: 14,
                      color: colors.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  // Show unsaved indicator
                  if (_preparationTime != _lastSavedPrepTime &&
                      !_isUpdatingPrepTime)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Icon(Icons.edit,
                          size: 14,
                          color: isDark
                              ? Colors.orange.shade300
                              : Colors.orange.shade600),
                    ),
                  // Tappable badge for direct input
                  Semantics(
                    button: true,
                    label: 'Tap to enter estimated time manually',
                    child: InkWell(
                      onTap:
                          _isUpdatingPrepTime ? null : _showDirectInputDialog,
                      borderRadius: BorderRadius.circular(20),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          // Red tint for high values (warning zone)
                          color: _preparationTime >= _warningThreshold
                              ? (isDark
                                  ? Colors.red.withValues(alpha: 0.2)
                                  : Colors.red.shade100)
                              : (isDark
                                  ? Colors.orange.withValues(alpha: 0.2)
                                  : Colors.orange.shade100),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: _preparationTime >= _warningThreshold
                                ? (isDark
                                    ? Colors.red.shade400
                                        .withValues(alpha: 0.5)
                                    : Colors.red.shade300)
                                : (isDark
                                    ? Colors.orange.shade400
                                        .withValues(alpha: 0.5)
                                    : Colors.orange.shade300),
                            width: 1,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '$_preparationTime mins',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: _preparationTime >= _warningThreshold
                                    ? (isDark
                                        ? Colors.red.shade200
                                        : Colors.red.shade800)
                                    : (isDark
                                        ? Colors.orange.shade200
                                        : Colors.orange.shade800),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.edit_outlined,
                              size: 12,
                              color: _preparationTime >= _warningThreshold
                                  ? (isDark
                                      ? Colors.red.shade300
                                      : Colors.red.shade600)
                                  : (isDark
                                      ? Colors.orange.shade300
                                      : Colors.orange.shade600),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  // Red tint for high values
                  activeTrackColor: _preparationTime >= _warningThreshold
                      ? Colors.red.shade400
                      : Colors.orange,
                  inactiveTrackColor: _preparationTime >= _warningThreshold
                      ? (isDark
                          ? Colors.red.withValues(alpha: 0.25)
                          : Colors.red.shade100)
                      : (isDark
                          ? Colors.orange.withValues(alpha: 0.25)
                          : Colors.orange.shade100),
                  thumbColor: _preparationTime >= _warningThreshold
                      ? Colors.red.shade700
                      : Colors.orange.shade700,
                  overlayColor: (_preparationTime >= _warningThreshold
                          ? Colors.red
                          : Colors.orange)
                      .withValues(alpha: 0.2),
                  valueIndicatorColor: _preparationTime >= _warningThreshold
                      ? Colors.red.shade700
                      : Colors.orange.shade700,
                  valueIndicatorTextStyle: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                child: Slider(
                  value: _preparationTime.toDouble().clamp(
                      _minEstimatedTime.toDouble(),
                      _maxEstimatedTime.toDouble()),
                  min: _minEstimatedTime.toDouble(),
                  max: _maxEstimatedTime.toDouble(),
                  divisions: ((_maxEstimatedTime - _minEstimatedTime) ~/
                      5), // Step size of 5
                  label: '$_preparationTime mins',
                  onChanged: _isUpdatingPrepTime
                      ? null // Disable while updating
                      : (value) {
                          // Haptic feedback on slider change
                          HapticFeedback.selectionClick();
                          setState(() {
                            _preparationTime = value.round();
                          });
                        },
                  onChangeEnd: _isUpdatingPrepTime
                      ? null
                      : (value) {
                          _updatePreparationTime(value.round());
                        },
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('$_minEstimatedTime min',
                        style: TextStyle(
                            fontSize: 11, color: colors.textMuted)),
                    Text('$_maxEstimatedTime min',
                        style: TextStyle(
                            fontSize: 11, color: colors.textMuted)),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              // Last updated timestamp
              if (_estimatedTimeLastUpdatedAt != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Icon(Icons.history, size: 14, color: colors.textMuted),
                      const SizedBox(width: 6),
                      Text(
                        'Last updated: ${_formatLastUpdated(_estimatedTimeLastUpdatedAt!)}',
                        style: TextStyle(
                            fontSize: 11, color: colors.textMuted),
                      ),
                    ],
                  ),
                ),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: isDark
                      ? colors.info.withValues(alpha: 0.14)
                      : Colors.blue.shade50,
                  border: Border.all(
                    color: isDark
                        ? colors.info.withValues(alpha: 0.35)
                        : Colors.blue.shade100,
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline,
                        size: 16,
                        color: isDark ? colors.info : Colors.blue.shade700),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'This affects delivery time estimates shown to customers',
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark ? colors.info : Colors.blue.shade700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Format the last updated timestamp in a user-friendly way
  String _formatLastUpdated(DateTime timestamp) {
    final now = DateTime.now();
    final diff = now.difference(timestamp);

    if (diff.inMinutes < 1) {
      return 'Just now';
    } else if (diff.inMinutes < 60) {
      return '${diff.inMinutes} min${diff.inMinutes > 1 ? 's' : ''} ago';
    } else if (diff.inHours < 24) {
      return '${diff.inHours} hour${diff.inHours > 1 ? 's' : ''} ago';
    } else if (diff.inDays < 7) {
      return '${diff.inDays} day${diff.inDays > 1 ? 's' : ''} ago';
    } else {
      return '${timestamp.day}/${timestamp.month}/${timestamp.year}';
    }
  }

  /// Show dialog for direct input of estimated time
  Future<void> _showDirectInputDialog() async {
    final controller = TextEditingController(text: _preparationTime.toString());
    final formKey = GlobalKey<FormState>();

    final result = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.edit, color: Colors.orange),
            SizedBox(width: 12),
            Text('Set Estimated Time'),
          ],
        ),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                controller: controller,
                keyboardType: TextInputType.number,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: 'Minutes',
                  hintText:
                      'Enter value ($_minEstimatedTime-$_maxEstimatedTime)',
                  suffixText: 'mins',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide:
                        const BorderSide(color: Colors.orange, width: 2),
                  ),
                ),
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Please enter a value';
                  }
                  final parsed = int.tryParse(value);
                  if (parsed == null) {
                    return 'Please enter a valid number';
                  }
                  if (parsed < _minEstimatedTime ||
                      parsed > _maxEstimatedTime) {
                    return 'Must be between $_minEstimatedTime-$_maxEstimatedTime';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              Text(
                'Enter a value between $_minEstimatedTime and $_maxEstimatedTime minutes.',
                style: TextStyle(
                  fontSize: 12,
                  color: context.appColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              if (formKey.currentState!.validate()) {
                final value = int.parse(controller.text);
                Navigator.pop(context, value);
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
            child: const Text('Apply'),
          ),
        ],
      ),
    );

    if (result != null && result != _preparationTime) {
      setState(() => _preparationTime = result);
      _updatePreparationTime(result);
    }
  }

  // --- Time Management ---

  Future<void> _editSlot(String day, int index, Map slot) async {
    final draft = Map<String, dynamic>.from(slot);
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => ShiftEditDialog(initialData: draft),
    );

    if (result != null) {
      final slots = _workingHours[day]?['slots'] as List?;
      if (slots == null || index < 0 || index >= slots.length) return;
      
      setState(() {
        slots[index] = result;
      });
      
      final openTime = result['open'];
      final closeTime = result['close'];
      if (!_isTimeAfter(openTime, closeTime) && openTime != closeTime) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('ℹ️ Overnight shift detected (closes next day)'),
              backgroundColor: Colors.blue,
              duration: Duration(seconds: 2),
            ),
          );
        }
      }
    }
  }

  bool _isTimeAfter(String open, String close) {
    final o = _parseTime(open);
    final c = _parseTime(close);
    final openMinutes = o.hour * 60 + o.minute;
    final closeMinutes = c.hour * 60 + c.minute;
    return closeMinutes > openMinutes;
  }

  TimeOfDay _parseTime(String timeStr) {
    try {
      final parts = timeStr.split(':');
      return TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]));
    } catch (e) {
      return const TimeOfDay(hour: 9, minute: 0); // Default fallback
    }
  }



  String _formatTimeForDisplay(BuildContext context, String timeStr) {
    final time = _parseTime(timeStr);
    return time.format(context);
  }

  void _addSlot(String day) {
    setState(() {
      _workingHours[day] = _workingHours[day] ?? {};
      List slots = List.from(_workingHours[day]['slots'] ?? []);
      slots.add({'open': '09:00', 'close': '17:00', 'staffCount': 4, 'requiredStaff': 4});
      _workingHours[day]['slots'] = slots;
      
      if (_workingHours[day]['isOpen'] != true) {
        _workingHours[day]['isOpen'] = true;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${day.toUpperCase()} opened and shift added.'),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 2),
          ),
        );
      }
    });
  }

  void _removeSlot(String day, int index) {
    final List slots = _workingHours[day]['slots'] ?? [];
    if (slots.length <= 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content:
              Text('At least one slot is required. Turn off the day instead.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    setState(() {
      List newSlots = List.from(slots);
      newSlots.removeAt(index);
      _workingHours[day]['slots'] = newSlots;
    });
  }

  // --- UI Building ---

  @override
  Widget build(BuildContext context) {
    final branchFilter = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();

    final activeFilterBranch =
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    if (activeFilterBranch != null &&
        activeFilterBranch != _selectedBranchId &&
        !_hasUnsavedChanges) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedBranchId != activeFilterBranch) {
          setState(() {
            _selectedBranchId = activeFilterBranch;
            _isLoading = true;
          });
          _loadTimings();
        }
      });
    }

    String? desktopBranchId = activeFilterBranch ?? _selectedBranchId;
    if (desktopBranchId == null ||
        desktopBranchId.isEmpty ||
        (!userScope.isSuperAdmin && !userScope.branchIds.contains(desktopBranchId))) {
      if (userScope.branchIds.isNotEmpty) {
        desktopBranchId = userScope.branchIds.first;
      }
    }

    final Widget bodyContent;
    if (_isLoading) {
      bodyContent = const QoreMobileAsyncState(
        title: 'Loading timings',
        message: 'Preparing branch opening hours.',
        isLoading: true,
      );
    } else if (_hasError) {
      bodyContent = QoreMobileAsyncState(
        title: 'Could not load timings',
        message: _errorMessage ?? 'Please retry.',
        icon: Icons.error_outline_rounded,
        onRetry: _initializeScreen,
      );
    } else {
      bodyContent = PopScope(
        canPop: !_hasUnsavedChanges,
        onPopInvokedWithResult: (didPop, result) async {
          if (didPop) return;
          final shouldPop = await _onWillPop();
          if (shouldPop && context.mounted) {
            Navigator.pop(context, result);
          }
        },
        child: ResponsiveLayout(
          mobile: _buildMobileLayout(),
          tablet: desktopBranchId != null
              ? RestaurantTimingScreenLarge(
                  branchId: desktopBranchId,
                  onChangeBranch: _changeBranch,
                )
              : _buildMobileLayout(),
          desktop: desktopBranchId != null
              ? RestaurantTimingScreenLarge(
                  branchId: desktopBranchId,
                  onChangeBranch: _changeBranch,
                )
              : _buildMobileLayout(),
        ),
      );
    }

    if (ResponsiveHelper.isLargeWorkspace(context)) {
      return bodyContent;
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Time Management'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () async {
            if (_hasUnsavedChanges) {
              final shouldPop = await _onWillPop();
              if (shouldPop && context.mounted) {
                Navigator.pop(context);
              }
            } else {
              Navigator.pop(context);
            }
          },
        ),
      ),
      body: bodyContent,
    );
  }

  Widget _buildMobileLayout() {
    if (_isLoading) {
      return const QoreMobileAsyncState(
        title: 'Loading timings',
        message: 'Preparing branch opening hours.',
        isLoading: true,
      );
    }

    if (_hasError) {
      return QoreMobileAsyncState(
        title: 'Could not load timings',
        message: _errorMessage ?? 'Please retry.',
        icon: Icons.error_outline_rounded,
        onRetry: _initializeScreen,
      );
    }

    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Column(
      children: [
        // Branch selector header for users with multiple branches
        if (userScope.branchIds.length > 1)
          _buildBranchHeader(userScope, branchFilter),

        if (_selectedBranchId != null) ...[
          // Unsaved changes indicator
          if (_hasUnsavedChanges)
            Container(
              width: double.infinity,
              color: isDark
                  ? Colors.orange.withValues(alpha: 0.16)
                  : Colors.orange.shade50,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.edit_note,
                      size: 18,
                      color:
                          isDark ? Colors.orange.shade300 : Colors.orange[700]),
                  const SizedBox(width: 8),
                  Text(
                    'You have unsaved changes',
                    style: TextStyle(
                        color: isDark
                            ? Colors.orange.shade300
                            : Colors.orange[700],
                        fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 80),
              children: [
                // 1. Kitchen Operations (Estimated Time)
                _buildKitchenOperationsCard(),

                // 2. Quick Actions
                _buildBulkActions(),

                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 24, 16, 8),
                  child: Text(
                    'Operating Hours',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF8AB4F8),
                    ),
                  ),
                ),

                // 3. Daily Cards
                ..._days.map((day) => _buildDayCard(day)),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              decoration: BoxDecoration(
                color: colors.surface,
                border: Border(top: BorderSide(color: colors.border)),
                boxShadow: colors.panelShadow(blur: 14, y: -4),
              ),
              child: ElevatedButton.icon(
                onPressed:
                    _isSaving || !_hasUnsavedChanges ? null : _saveTimings,
                icon: _isSaving
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.onPrimary,
                        ),
                      )
                    : const Icon(Icons.save_outlined),
                label: Text(_isSaving ? 'Saving...' : 'Save Timing Changes'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                  disabledBackgroundColor: colors.surfaceSubtle,
                  disabledForegroundColor: colors.textMuted,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ),
        ] else
          const Expanded(
            child: Center(
              child: Text(
                'Please select a branch to manage timings',
                style: TextStyle(color: Colors.grey, fontSize: 16),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _changeBranch() async {
    final result = await showDialog<List<String>>(
      context: context,
      builder: (context) => BranchSelectorDialog(
        initialSelectedBranchIds:
            _selectedBranchId != null ? [_selectedBranchId!] : [],
        isMultiSelect: false,
      ),
    );

    if (result != null &&
        result.isNotEmpty &&
        result.first != _selectedBranchId) {
      // Check for unsaved changes before switching
      if (_hasUnsavedChanges) {
        final shouldDiscard = await _onWillPop();
        if (!shouldDiscard) return;
      }

      setState(() {
        _selectedBranchId = result.first;
        _isLoading = true;
      });
      if (mounted) {
        context.read<BranchFilterService>().selectBranch(result.first);
      }
      _loadTimings();
    }
  }

  Widget _buildBranchHeader(
      UserScopeService userScope, BranchFilterService branchFilter) {
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.border)),
        boxShadow: colors.panelShadow(blur: 4, y: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'MANAGING BRANCH',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.bold,
              color: colors.textMuted,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 8),
          InkWell(
            onTap: _changeBranch,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: isDark ? 0.14 : 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: colors.primary.withValues(alpha: isDark ? 0.35 : 0.22),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.store, color: colors.primary, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      branchFilter
                          .getBranchName(_selectedBranchId ?? 'Select Branch'),
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  Icon(Icons.swap_horiz, color: colors.primary, size: 20),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBulkActions() {
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      width: double.infinity,
      color: colors.primary.withValues(alpha: isDark ? 0.12 : 0.08),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text("Quick Actions",
              style: TextStyle(
                  color: colors.primary, fontWeight: FontWeight.bold)),
          TextButton.icon(
            icon: const Icon(Icons.copy_all, size: 18),
            label: const Text("Apply Monday to All"),
            style: TextButton.styleFrom(foregroundColor: colors.primary),
            onPressed: _copyMondayToAll,
          ),
        ],
      ),
    );
  }

  Widget _buildDayCard(String day) {
    final dayData = _workingHours[day] ?? {'isOpen': false, 'slots': []};
    final bool isOpen = dayData['isOpen'] ?? false;
    final List slots = dayData['slots'] ?? [];
    final String? validationError = _validateSlots(day);
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Card(
      color: colors.surface,
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      elevation: isDark ? 0 : 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: validationError != null
            ? const BorderSide(color: Colors.orange, width: 2)
            : BorderSide(color: colors.border),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: isOpen,
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          title: Row(
            children: [
              Text(
                day.toUpperCase(),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: isOpen ? colors.textPrimary : colors.textMuted,
                  fontSize: 15,
                ),
              ),
              const Spacer(),
              if (validationError != null)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Icon(Icons.warning_amber,
                      size: 18,
                      color: isDark
                          ? Colors.orange.shade300
                          : Colors.orange[700]),
                ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isOpen
                      ? (isDark
                          ? colors.success.withValues(alpha: 0.18)
                          : Colors.green.shade100)
                      : colors.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isOpen ? 'OPEN' : 'CLOSED',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: isOpen
                        ? (isDark ? colors.success : Colors.green.shade800)
                        : colors.textMuted,
                  ),
                ),
              ),
            ],
          ),
          trailing: Switch.adaptive(
            value: isOpen,
            activeColor: Colors.green,
            activeTrackColor: Colors.green.withOpacity(
                Theme.of(context).brightness == Brightness.dark ? 0.2 : 0.1),
            inactiveTrackColor: Theme.of(context).brightness == Brightness.dark
                ? Colors.white10
                : Colors.grey[200],
            trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
            onChanged: (val) {
              setState(() {
                _workingHours[day] = _workingHours[day] ?? {};
                _workingHours[day]['isOpen'] = val;
                // Initialize a default slot if enabling and no slots exist
                if (val &&
                    (_workingHours[day]['slots'] == null ||
                        (_workingHours[day]['slots'] as List).isEmpty)) {
                  _workingHours[day]['slots'] = [
                    {'open': '09:00', 'close': '22:00', 'staffCount': 4, 'requiredStaff': 4}
                  ];
                }
              });
            },
          ),
          children: [
            if (!isOpen)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 12),
                color: Colors.grey.withOpacity(
                    Theme.of(context).brightness == Brightness.dark
                        ? 0.1
                        : 0.05),
                child: const Center(
                  child: Text('Closed all day. Add a shift to open.',
                      style: TextStyle(
                          color: Colors.grey, fontStyle: FontStyle.italic)),
                ),
              ),
            Opacity(
              opacity: isOpen ? 1.0 : 0.5,
              child: Column(
                children: [
                  const Divider(height: 1),
                  if (validationError != null)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      color: isDark
                          ? Colors.orange.withValues(alpha: 0.16)
                          : Colors.orange.shade50,
                      child: Row(
                        children: [
                          Icon(Icons.warning,
                              size: 16,
                              color: isDark
                                  ? Colors.orange.shade300
                                  : Colors.orange[700]),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              validationError,
                              style: TextStyle(
                                  color: isDark
                                      ? Colors.orange.shade300
                                      : Colors.orange[700],
                                  fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 8),
                  if (slots.isEmpty && isOpen)
                    const Padding(
                      padding: EdgeInsets.all(16.0),
                      child: Text('No shifts added. Store appears offline.',
                          style: TextStyle(color: Colors.orange)),
                    ),
                  ...slots.asMap().entries.map((entry) {
                    final index = entry.key;
                    final slot = entry.value;
                    return _buildSlotRow(day, index, slot, slots.length);
                  }),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: OutlinedButton.icon(
                      onPressed: () => _addSlot(day),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add Shift'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF8AB4F8),
                        side: const BorderSide(color: Color(0xFF8AB4F8)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSlotRow(String day, int index, Map slot, int totalSlots) {
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: InkWell(
        onTap: () => _editSlot(day, index, slot),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.surfaceRaised,
            border: Border.all(color: colors.border),
            borderRadius: BorderRadius.circular(12),
            boxShadow: colors.panelShadow(blur: 4, y: 2),
          ),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: isDark ? 0.16 : 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Center(
                  child: Text(
                    '${index + 1}',
                    style: TextStyle(
                      color: colors.primary,
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_formatTimeForDisplay(context, slot['open'] ?? '09:00')} - ${_formatTimeForDisplay(context, slot['close'] ?? '22:00')}',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Staff: ${slot['staffCount'] ?? 4} / Required: ${slot['requiredStaff'] ?? 4}',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.edit_outlined, color: Color(0xFF8AB4F8), size: 20),
                onPressed: () => _editSlot(day, index, slot),
                tooltip: "Edit Shift",
              ),
              if (totalSlots > 1)
                IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 20),
                  onPressed: () => _removeSlot(day, index),
                  tooltip: "Remove Shift",
                ),
            ],
          ),
        ),
      ),
    );
  }
}
