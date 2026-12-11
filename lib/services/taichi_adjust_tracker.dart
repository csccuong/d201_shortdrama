import 'package:adjust_sdk/adjust.dart';
import 'package:adjust_sdk/adjust_event.dart';
import 'package:flutter/foundation.dart';

import '../core/constants/app_constants.dart';

typedef AdjustEventSender = void Function(
  String token, {
  double? revenue,
  String? currency,
});

/// Client-side Adjust event dispatcher for Taichi milestones triggered by
/// `easy_ads_flutter`'s `EasyTaichiService`.
///
/// Keeping app-specific 6-character Adjust Event Tokens in the client app
/// ensures `easy_ads_flutter` remains reusable across projects.
class TaichiAdjustTracker {
  TaichiAdjustTracker._();

  /// Set to `true` only if UA configures Taichi Adjust events as Revenue Events
  /// for Value/ROAS optimization. Kept `false` by default (matching Android
  /// Native `onTrackingEventAdjust`) to avoid double-counting ad revenue
  /// already reported via `Adjust.trackAdRevenue`.
  static const bool includeRevenueInAdjustEvent = false;

  static AdjustEventSender _sender = _defaultSender;

  @visibleForTesting
  static void setSenderForTesting(AdjustEventSender? sender) {
    _sender = sender ?? _defaultSender;
  }

  static void _defaultSender(
    String token, {
    double? revenue,
    String? currency,
  }) {
    final adjustEvent = AdjustEvent(token);
    if (revenue != null && currency != null && currency.isNotEmpty) {
      adjustEvent.setRevenue(revenue, currency);
    }
    Adjust.trackEvent(adjustEvent);
  }

  /// Dispatches the mapped Adjust Event Token for [eventName] when configured.
  static void trackTaichiEvent(
    String eventName,
    int valueMicros,
    String currency,
  ) {
    if (AppConstants.adjustToken.isEmpty) return;
    final token = AppConstants.adjustTaichiEventTokens[eventName]?.trim();
    if (token == null || token.isEmpty) return;

    try {
      _sender(
        token,
        revenue: includeRevenueInAdjustEvent ? valueMicros / 1000000.0 : null,
        currency: includeRevenueInAdjustEvent ? currency : null,
      );
      debugPrint(
        '[Taichi][Adjust] sent $eventName -> token=$token '
        '(value=${valueMicros / 1000000.0} $currency)',
      );
    } catch (e) {
      debugPrint('TaichiAdjustTracker error ($eventName/$token): $e');
    }
  }
}
