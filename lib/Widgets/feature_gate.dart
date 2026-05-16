import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../main.dart';
import '../services/core/app_feature_service.dart';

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
    final userScope = context.watch<UserScopeService>();
    if (userScope.isDevAdmin) return child;

    final featureService = context.watch<AppFeatureService>();
    final allowed = subFeature == null
        ? featureService.isEnabled(module)
        : featureService.isSubFeatureEnabled(module, subFeature!);
    if (allowed) return child;
    return fallback ?? const SizedBox.shrink();
  }
}
