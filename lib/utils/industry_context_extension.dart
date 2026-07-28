import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import '../services/core/industry_context_service.dart';
import 'industry_strings.dart';
import '../Models/industry_model.dart';

extension IndustryContextExtension on BuildContext {
  /// Access IndustryContextService (read-only by default, or watch if listen: true)
  IndustryContextService industryService({bool listen = false}) {
    if (listen) {
      return Provider.of<IndustryContextService>(this, listen: true);
    }
    return Provider.of<IndustryContextService>(this, listen: false);
  }

  /// Get current IndustryType
  IndustryType get currentIndustry {
    try {
      return Provider.of<IndustryContextService>(this, listen: true).currentIndustry;
    } catch (_) {
      return IndustryType.food;
    }
  }

  /// Access IndustryStrings for current industry (listens for changes)
  IndustryStrings get industryStrings {
    try {
      return Provider.of<IndustryContextService>(this, listen: true).strings;
    } catch (_) {
      return const IndustryStrings(IndustryType.food);
    }
  }
}
