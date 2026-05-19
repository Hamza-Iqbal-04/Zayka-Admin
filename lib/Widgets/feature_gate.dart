import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/core/app_feature_service.dart';
import '../services/core/feature_access_matrix.dart';

class FeatureGate extends StatelessWidget {
  final String module;
  final String? subFeature;
  final Widget child;
  final Widget? fallback;

  const FeatureGate({
    super.key,
    required this.module,
    this.subFeature,
    required this.child,
    this.fallback,
  });

  @override
  Widget build(BuildContext context) {
    // EC-4 FIX: Check isReadyForUi first to avoid flashing the fallback
    // widget during bootstrap. isEnabled() returns false when features
    // haven't loaded yet, which is indistinguishable from "genuinely
    // disabled" — causing the fallback to flash before the real state loads.
    final isReady = context.select<AppFeatureService, bool>(
      (features) => features.isReadyForUi,
    );
    if (!isReady) return const SizedBox.shrink();

    final allowed = context.select<AppFeatureService, bool>((features) {
      return FeatureAccessRequirement(
        label: subFeature == null ? module : '$module.$subFeature',
        anyOf: [FeatureKey(module, subFeature)],
      ).allowsOperational(features);
    });
    if (allowed) return child;
    return fallback ?? const SizedBox.shrink();
  }
}
