import 'dart:async';

import 'package:adjust_sdk/adjust.dart';
import 'package:adjust_sdk/adjust_event.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../easy_ads.dart';
import 'easy_firebase_service.dart';

/// Definition of a single Taichi tROAS revenue threshold.
class TaichiThreshold {
  /// Firebase Analytics event name (e.g. `taichi_0015`, `taichi_01`).
  final String eventName;

  /// Revenue threshold in micros (`1 USD = 1000000 micros`).
  final int thresholdMicros;

  /// Suffix for local SharedPreferences keys:
  /// - Strategy 1 flag: `troas_reached_first_<keySuffix>`
  /// - Strategy 2 cache: `troas_cache_<keySuffix>`
  final String keySuffix;

  const TaichiThreshold({
    required this.eventName,
    required this.thresholdMicros,
    required this.keySuffix,
  });
}

/// Snapshot of current Taichi strategy and persisted SharedPreferences state
/// for QA/debug inspection.
class TaichiDebugSnapshot {
  final int strategyType;
  final int sharedCacheMicros;
  final List<TaichiThreshold> thresholds;
  final Map<String, int> perThresholdCacheMicros;
  final Map<String, bool> perThresholdReached;

  const TaichiDebugSnapshot({
    required this.strategyType,
    required this.sharedCacheMicros,
    required this.thresholds,
    required this.perThresholdCacheMicros,
    required this.perThresholdReached,
  });
}

/// Callback invoked whenever a Taichi threshold is reached.
typedef TaichiEventCallback = FutureOr<void> Function(
  String eventName,
  int valueMicros,
  String currency,
);

/// Internal Firebase logger delegate (injectable for unit testing).
typedef TaichiFirebaseLogger = Future<void> Function({
  required String eventName,
  required int valueMicros,
  required String currency,
});

/// Internal Adjust event tracker delegate (injectable for unit testing).
typedef TaichiAdjustEventTracker = void Function(
  String token,
  int valueMicros,
  String currency,
  bool includeRevenue,
);

/// Multi-threshold Taichi (tROAS) ad-revenue accumulator matching Android Native
/// `csc_ads_lib` (`FirebaseTracking.postTaichiEvent`).
///
/// Controlled by Remote Config key `taichi_threshold_type`:
/// - `0`: disabled
/// - `1`: Strategy 1 (high threshold gate — cumulative `troas_cache`, never
///   reset; fires accumulated total on first reach, then individual impression
///   revenue thereafter)
/// - `2`: Strategy 2 (low threshold bucket — default; independent cache per
///   threshold, fires accumulated total and resets that threshold's cache to 0)
class EasyTaichiService {
  factory EasyTaichiService() => _instance;

  EasyTaichiService._internal({
    Future<SharedPreferences> Function()? prefsProvider,
    TaichiFirebaseLogger? firebaseLogger,
    TaichiAdjustEventTracker? adjustEventTracker,
  })  : _prefsProvider = prefsProvider ?? _defaultPrefsProvider,
        _firebaseLogger = firebaseLogger ?? _defaultFirebaseLogger,
        _adjustEventTracker =
            adjustEventTracker ?? _defaultAdjustEventTracker;

  @visibleForTesting
  EasyTaichiService.forTesting({
    Future<SharedPreferences> Function()? prefsProvider,
    TaichiFirebaseLogger? firebaseLogger,
    TaichiAdjustEventTracker? adjustEventTracker,
    List<TaichiThreshold>? thresholds,
    int Function()? thresholdTypeProvider,
    Map<String, String>? adjustEventTokens,
    bool includeRevenueInAdjustEvent = false,
    TaichiEventCallback? onTaichiEvent,
  })  : _prefsProvider = prefsProvider ?? _defaultPrefsProvider,
        _firebaseLogger = firebaseLogger ?? _defaultFirebaseLogger,
        _adjustEventTracker =
            adjustEventTracker ?? _defaultAdjustEventTracker {
    configure(
      thresholds: thresholds,
      thresholdTypeProvider: thresholdTypeProvider,
      adjustEventTokens: adjustEventTokens,
      includeRevenueInAdjustEvent: includeRevenueInAdjustEvent,
      onTaichiEvent: onTaichiEvent,
    );
  }

  static final EasyTaichiService _instance = EasyTaichiService._internal();

  static const String keyTaichiThresholdType = 'taichi_threshold_type';
  static const String keyTroasCache = 'troas_cache';
  static const String defaultCurrency = 'USD';

  /// Default strategy matches `csc_ads_lib` 0.1.3 (`2` = Strategy 2).
  static const int defaultThresholdType = 2;

  /// Default 9 multi-threshold milestones ($0.015 .. $0.15).
  static const List<TaichiThreshold> defaultThresholds = [
    TaichiThreshold(
      eventName: 'taichi_015',
      thresholdMicros: 150000,
      keySuffix: '015',
    ),
    TaichiThreshold(
      eventName: 'taichi_013',
      thresholdMicros: 130000,
      keySuffix: '013',
    ),
    TaichiThreshold(
      eventName: 'taichi_01',
      thresholdMicros: 100000,
      keySuffix: '01',
    ),
    TaichiThreshold(
      eventName: 'taichi_007',
      thresholdMicros: 70000,
      keySuffix: '007',
    ),
    TaichiThreshold(
      eventName: 'taichi_005',
      thresholdMicros: 50000,
      keySuffix: '005',
    ),
    TaichiThreshold(
      eventName: 'taichi_004',
      thresholdMicros: 40000,
      keySuffix: '004',
    ),
    TaichiThreshold(
      eventName: 'taichi_003',
      thresholdMicros: 30000,
      keySuffix: '003',
    ),
    TaichiThreshold(
      eventName: 'taichi_002',
      thresholdMicros: 20000,
      keySuffix: '002',
    ),
    TaichiThreshold(
      eventName: 'taichi_0015',
      thresholdMicros: 15000,
      keySuffix: '0015',
    ),
  ];

  final Future<SharedPreferences> Function() _prefsProvider;
  final TaichiFirebaseLogger _firebaseLogger;
  final TaichiAdjustEventTracker _adjustEventTracker;

  List<TaichiThreshold> _thresholds = defaultThresholds;
  int Function()? _thresholdTypeProvider;
  Map<String, String> _adjustEventTokens = const {};
  bool _includeRevenueInAdjustEvent = false;
  TaichiEventCallback? _onTaichiEvent;

  Future<void> _queue = Future<void>.value();

  static Future<SharedPreferences> _defaultPrefsProvider() async {
    return EasyAds.sharedPreferences ?? await SharedPreferences.getInstance();
  }

  static Future<void> _defaultFirebaseLogger({
    required String eventName,
    required int valueMicros,
    required String currency,
  }) {
    return EasyFirebaseService().logTaichiEvent(
      eventName: eventName,
      valueMicros: valueMicros,
      currency: currency,
    );
  }

  static void _defaultAdjustEventTracker(
    String token,
    int valueMicros,
    String currency,
    bool includeRevenue,
  ) {
    final trimmed = token.trim();
    if (trimmed.isEmpty) return;
    try {
      final adjustEvent = AdjustEvent(trimmed);
      if (includeRevenue) {
        adjustEvent.setRevenue(valueMicros / 1000000.0, currency);
      }
      Adjust.trackEvent(adjustEvent);
    } catch (e) {
      debugPrint('EasyTaichiService Adjust trackEvent error ($trimmed): $e');
    }
  }

  /// Configures Taichi thresholds, Remote Config strategy provider, and
  /// client-level Adjust/event hooks.
  ///
  /// Client apps can either:
  /// - Provide [onTaichiEvent] to dispatch app-specific Adjust event tokens
  ///   directly from the client layer, or
  /// - Provide [adjustEventTokens] (`eventName -> 6-char Adjust token`) so the
  ///   library dispatches Adjust events automatically.
  ///
  /// Avoid setting both for the same event to prevent duplicate Adjust tracking.
  void configure({
    List<TaichiThreshold>? thresholds,
    int Function()? thresholdTypeProvider,
    Map<String, String>? adjustEventTokens,
    bool includeRevenueInAdjustEvent = false,
    TaichiEventCallback? onTaichiEvent,
  }) {
    if (thresholds != null && thresholds.isNotEmpty) {
      _thresholds = List<TaichiThreshold>.unmodifiable(thresholds);
    }
    if (thresholdTypeProvider != null) {
      _thresholdTypeProvider = thresholdTypeProvider;
    }
    if (adjustEventTokens != null) {
      _adjustEventTokens = Map<String, String>.unmodifiable(adjustEventTokens);
    }
    _includeRevenueInAdjustEvent = includeRevenueInAdjustEvent;
    if (onTaichiEvent != null) {
      _onTaichiEvent = onTaichiEvent;
    }
  }

  @visibleForTesting
  void reset() {
    _thresholds = defaultThresholds;
    _thresholdTypeProvider = null;
    _adjustEventTokens = const {};
    _includeRevenueInAdjustEvent = false;
    _onTaichiEvent = null;
    _queue = Future<void>.value();
  }

  int _resolveThresholdType() {
    final provider = _thresholdTypeProvider;
    if (provider != null) {
      try {
        return provider();
      } catch (_) {
        return defaultThresholdType;
      }
    }
    if (Firebase.apps.isEmpty) {
      return defaultThresholdType;
    }
    try {
      final rc = FirebaseRemoteConfig.instance;
      final value = rc.getValue(keyTaichiThresholdType);
      if (value.source == ValueSource.valueStatic) {
        return defaultThresholdType;
      }
      return value.asInt();
    } catch (_) {
      return defaultThresholdType;
    }
  }

  /// Queues and processes a paid ad impression's revenue in micros (`1 USD = 1e6`).
  ///
  /// Returns the list of Taichi event names triggered by this impression.
  /// Calls are serialized internally so concurrent `onPaidEvent` callbacks never
  /// race on `SharedPreferences` accumulation.
  Future<List<String>> postTaichiEvent(
    double valueMicros, {
    String currencyCode = defaultCurrency,
  }) {
    final next = _queue.then(
      (_) => _processTaichiEvent(valueMicros, currencyCode: currencyCode),
    );
    _queue = next.then<void>((_) {}).catchError((_) {});
    return next;
  }

  /// Reads the current strategy and persisted Taichi cache values for QA tools.
  Future<TaichiDebugSnapshot> getDebugSnapshot() {
    final next = _queue.then((_) => _readDebugSnapshot());
    _queue = next.then<void>((_) {}).catchError((_) {});
    return next;
  }

  /// Clears all persisted Taichi cache and first-reach flags so QA can re-test
  /// from a clean state without reinstalling the app.
  Future<void> clearCache() {
    final next = _queue.then((_) => _clearCacheInternal());
    _queue = next.catchError((_) {});
    return next;
  }

  Future<TaichiDebugSnapshot> _readDebugSnapshot() async {
    final strategyType = _resolveThresholdType();
    final perCache = <String, int>{};
    final perReached = <String, bool>{};
    int sharedCache = 0;

    try {
      final prefs = await _prefsProvider();
      sharedCache = _readIntMicros(prefs, keyTroasCache);
      for (final t in _thresholds) {
        perCache[t.eventName] =
            _readIntMicros(prefs, 'troas_cache_${t.keySuffix}');
        final isFirst = prefs.getBool('troas_reached_first_${t.keySuffix}') ?? true;
        perReached[t.eventName] = !isFirst;
      }
    } catch (e) {
      debugPrint('[Taichi] getDebugSnapshot error: $e');
    }

    return TaichiDebugSnapshot(
      strategyType: strategyType,
      sharedCacheMicros: sharedCache,
      thresholds: _thresholds,
      perThresholdCacheMicros: perCache,
      perThresholdReached: perReached,
    );
  }

  Future<void> _clearCacheInternal() async {
    try {
      final prefs = await _prefsProvider();
      await prefs.remove(keyTroasCache);
      for (final t in _thresholds) {
        await prefs.remove('troas_cache_${t.keySuffix}');
        await prefs.remove('troas_reached_first_${t.keySuffix}');
      }
      debugPrint('[Taichi] Cleared all cached troas values');
    } catch (e) {
      debugPrint('[Taichi] clearCache error: $e');
    }
  }

  Future<List<String>> _processTaichiEvent(
    double valueMicros, {
    required String currencyCode,
  }) async {
    if (!valueMicros.isFinite || valueMicros <= 0) return const [];
    final revenueMicros = valueMicros.round();
    if (revenueMicros <= 0) return const [];

    final strategyType = _resolveThresholdType();
    if (strategyType != 1 && strategyType != 2) {
      debugPrint('[Taichi] Disabled (taichi_threshold_type=$strategyType)');
      return const [];
    }

    SharedPreferences prefs;
    try {
      prefs = await _prefsProvider();
    } catch (e) {
      debugPrint('[Taichi] SharedPreferences error: $e');
      return const [];
    }

    if (strategyType == 1) {
      return _logTaichiStrategy1(prefs, revenueMicros);
    } else {
      return _logTaichiStrategy2(prefs, revenueMicros);
    }
  }

  Future<List<String>> _logTaichiStrategy1(
    SharedPreferences prefs,
    int revenueMicros,
  ) async {
    final totalMicros = _readIntMicros(prefs, keyTroasCache) + revenueMicros;
    final triggered = <String>[];

    for (final threshold in _thresholds) {
      if (totalMicros < threshold.thresholdMicros) continue;

      final firstKey = 'troas_reached_first_${threshold.keySuffix}';
      final isFirstReach = prefs.getBool(firstKey) ?? true;
      final int eventMicros;
      if (isFirstReach) {
        await prefs.setBool(firstKey, false);
        eventMicros = totalMicros;
      } else {
        eventMicros = revenueMicros;
      }

      await _emitTaichiEvent(threshold.eventName, eventMicros);
      triggered.add(threshold.eventName);
    }

    await prefs.setInt(keyTroasCache, totalMicros);
    debugPrint(
      '[Taichi][S1] +$revenueMicros micros -> total=$totalMicros, '
      'triggered=$triggered',
    );
    return triggered;
  }

  Future<List<String>> _logTaichiStrategy2(
    SharedPreferences prefs,
    int revenueMicros,
  ) async {
    final triggered = <String>[];

    for (final threshold in _thresholds) {
      final cacheKey = 'troas_cache_${threshold.keySuffix}';
      final totalMicros = _readIntMicros(prefs, cacheKey) + revenueMicros;
      if (totalMicros < threshold.thresholdMicros) {
        await prefs.setInt(cacheKey, totalMicros);
      } else {
        await _emitTaichiEvent(threshold.eventName, totalMicros);
        await prefs.setInt(cacheKey, 0);
        triggered.add(threshold.eventName);
      }
    }

    debugPrint(
      '[Taichi][S2] +$revenueMicros micros -> triggered=$triggered',
    );
    return triggered;
  }

  Future<void> _emitTaichiEvent(String eventName, int valueMicros) async {
    debugPrint(
      '[Taichi] Firing Firebase event=$eventName '
      'value=${valueMicros / 1000000.0} $defaultCurrency',
    );
    try {
      await _firebaseLogger(
        eventName: eventName,
        valueMicros: valueMicros,
        currency: defaultCurrency,
      );
    } catch (e) {
      debugPrint('[Taichi] Firebase log error ($eventName): $e');
    }

    final adjustToken = _adjustEventTokens[eventName];
    if (adjustToken != null && adjustToken.trim().isNotEmpty) {
      _adjustEventTracker(
        adjustToken,
        valueMicros,
        defaultCurrency,
        _includeRevenueInAdjustEvent,
      );
    }

    final callback = _onTaichiEvent;
    if (callback != null) {
      try {
        await callback(eventName, valueMicros, defaultCurrency);
      } catch (e) {
        debugPrint('[Taichi] onTaichiEvent callback error ($eventName): $e');
      }
    }
  }

  int _readIntMicros(SharedPreferences prefs, String key) {
    final raw = prefs.get(key);
    if (raw is int) return raw;
    if (raw is double) return (raw * 1000000.0).round();
    return 0;
  }
}
