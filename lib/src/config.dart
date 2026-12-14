import 'package:http/http.dart' as http;

import 'device_info.dart';
import 'iam/iam_manager.dart';
import 'storage.dart';

/// Settings for [TappdSDK.initialize].
class TappdConfig {
  const TappdConfig({
    required this.appId,
    this.apiUrl = 'https://sdk.tappd.io/api/v1/sdk',
    this.autoTrack = true,
    this.sessionTimeout = const Duration(minutes: 30),
    this.debug = false,
    this.maxQueueSize = 1000,
    this.maxQueueAge = const Duration(days: 7),
    this.httpClient,
    this.storage,
    this.deviceInfoProvider,
    this.observeAppLifecycle = true,
    this.logger,
    this.inAppMessages = const TappdInAppMessageSettings(),
  });

  /// App ID from Tappd: Settings → Apps → your Android or iOS app.
  final String appId;

  /// Base URL of the Tappd SDK API. Change it only for testing.
  final String apiUrl;

  /// Track `app.opened`, `app.foreground`, `app.background` and screen time.
  final bool autoTrack;

  /// A session ends after this long without activity. Default 30 minutes.
  final Duration sessionTimeout;

  /// Print SDK logs with `debugPrint`.
  final bool debug;

  /// Requests kept while offline. The oldest are dropped past this.
  final int maxQueueSize;

  /// Queued requests older than this are dropped.
  final Duration maxQueueAge;

  /// HTTP client to use. Pass one to add a proxy, certificate pinning or a
  /// mock in tests.
  final http.Client? httpClient;

  /// Where IDs, the queue and push state are kept. Default: shared_preferences.
  final TappdStorage? storage;

  /// Device details and timezone. Default: device_info_plus + flutter_timezone.
  final TappdDeviceInfoProvider? deviceInfoProvider;

  /// Listen to app lifecycle (foreground/background). Turn off in unit tests
  /// that don't start the Flutter binding.
  final bool observeAppLifecycle;

  /// Receives SDK log lines when [debug] is on. Default: debugPrint.
  final void Function(String message)? logger;

  /// In-app message settings. Add `TappdInAppMessageHost` to show them.
  final TappdInAppMessageSettings inAppMessages;
}

/// Customer fields for [TappdSDK.identify].
///
/// [externalId] is your own ID for the customer (Loyalmate: the Firebase Auth
/// uid or your member number). Anything in [attributes] becomes a custom
/// attribute on the customer in Tappd.
class TappdCustomer {
  const TappdCustomer({
    required this.externalId,
    this.email,
    this.phone,
    this.name,
    this.timezone,
    this.locale,
    this.country,
    this.city,
    this.deviceName,
    this.attributes = const {},
  });

  final String externalId;
  final String? email;
  final String? phone;
  final String? name;

  /// IANA name such as `Australia/Melbourne`. Detected when left out.
  final String? timezone;
  final String? locale;
  final String? country;
  final String? city;

  /// Saved as `last_device_name`. Detected when left out.
  final String? deviceName;
  final Map<String, Object?> attributes;
}
