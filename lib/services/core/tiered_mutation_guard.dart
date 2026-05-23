import 'app_feature_service.dart';
import 'feature_access_matrix.dart';
import 'screen_action_service.dart';

class TieredMutationGuard {
  const TieredMutationGuard._();

  static void requireRequirement({
    required AppFeatureService features,
    required FeatureAccessRequirement requirement,
    String? actionLabel,
  }) {
    if (requirement.allowsOperational(features)) return;
    final label = actionLabel?.trim().isNotEmpty == true
        ? actionLabel!.trim()
        : requirement.label;
    throw StateError('$label is not enabled for this tier.');
  }

  static void requireRouteKey({
    required AppFeatureService features,
    required String routeKey,
    String? actionLabel,
  }) {
    requireRequirement(
      features: features,
      requirement: FeatureAccessMatrix.requirementForRouteKey(routeKey),
      actionLabel: actionLabel,
    );
  }

  static void requireScreenAction({
    required AppFeatureService features,
    required ScreenAction action,
    String? actionLabel,
  }) {
    requireRequirement(
      features: features,
      requirement: FeatureAccessMatrix.requirementForScreenAction(action),
      actionLabel: actionLabel,
    );
  }
}
