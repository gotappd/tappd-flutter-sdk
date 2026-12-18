import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import 'api_client.dart';
import 'attribution.dart';
import 'config.dart';
import 'device_info.dart';
import 'geofencing.dart';
import 'iam/iam_manager.dart';
import 'ids.dart';
import 'push_message.dart';
import 'request_queue.dart';
import 'storage.dart';
import 'version.dart';

/// Push subscription state for the current customer.
class TappdPushSubscription {
  const TappdPushSubscription({
    required this.subscribed,
    required this.status,
    required this.deviceCount,
  });

  final bool subscribed;
  final String status;
  final int deviceCount;
}

class _Session {
  _Session(this.id, this.startedAt) : lastActivityAt = startedAt;
  final String id;
  final DateTime startedAt;
  DateTime lastActivityAt;
}

class _Screen {
  _Screen(this.name, this.startedAt, this.properties);
  final String name;
  DateTime startedAt;
  final Map<String, Object?> properties;
}

/// The Tappd SDK for Flutter.
///
/// ```dart
/// final tappd = await TappdSDK.initialize(const TappdConfig(appId: 'YOUR_APP_ID'));
/// await tappd.identify(const TappdCustomer(externalId: 'member-123', email: 'sam@example.com'));
/// await tappd.track('order.completed', {'total': 6.5});
/// ```
///
/// Every call is safe to make offline: requests wait in a queue on the device
/// and are sent, in order, when the network is back.
class TappdSDK with WidgetsBindingObserver {
  TappdSDK._(
    this.config, {
    required TappdStorage storage,
    required TappdApiClient api,
    required TappdDeviceInfoProvider deviceInfoProvider,
    required DateTime Function() clock,
    required bool autoRetry,
    bool background = false,
  })  : _storage = storage,
        _api = api,
        _deviceInfoProvider = deviceInfoProvider,
        _clock = clock,
        _background = background {
    _attribution = AttributionStore(storage, clock: clock);
    _queue = RequestQueue(
      storage: storage,
      send: _api.post,
      maxSize: config.maxQueueSize,
      maxAge: config.maxQueueAge,
      autoRetry: autoRetry,
      storageKey: background ? StorageKeys.backgroundQueue : StorageKeys.queue,
      onSettled: _onSettled,
      log: _log,
      clock: clock,
    );
    inAppMessages = TappdInAppMessages(_IamBridge(this), config.inAppMessages);
    geofencing = TappdGeofencing(
      storage: storage,
      fetch: (position) => getGeofences(position: position),
      report: (id, trigger, position, at) =>
          reportGeofenceEvent(id, trigger, position: position, at: at),
      clock: clock,
      log: _log,
    );
  }

  static TappdSDK? _instance;

  /// The SDK started by [initialize].
  static TappdSDK get instance {
    final i = _instance;
    if (i == null) {
      throw StateError(
          'Call TappdSDK.initialize() before using TappdSDK.instance.');
    }
    return i;
  }

  /// True once [initialize] has run.
  static bool get isInitialized => _instance != null;

  /// Starts the SDK. Call it once, early (for example in `main()` after
  /// `WidgetsFlutterBinding.ensureInitialized()`). Calling it again returns
  /// the running instance.
  static Future<TappdSDK> initialize(TappdConfig config) async {
    final existing = _instance;
    if (existing != null) {
      if (existing.config.appId == config.appId &&
          existing.config.apiUrl == config.apiUrl) {
        return existing;
      }
      existing.dispose();
    }
    final sdk = await create(config);
    _instance = sdk;
    return sdk;
  }

  /// Builds an SDK without registering it as [instance]. For tests and for
  /// apps that need more than one Tappd app.
  static Future<TappdSDK> create(
    TappdConfig config, {
    @visibleForTesting DateTime Function()? clock,
    @visibleForTesting bool autoRetry = true,
  }) =>
      _create(config, clock: clock, autoRetry: autoRetry);

  /// Builds a light SDK for a background isolate, such as a geofence or
  /// background push callback. It reads the customer saved by the app, and
  /// starts no session, lifecycle tracking, in-app messages or push
  /// registration. Its offline queue is kept apart from the app's. Call
  /// [dispose] when done.
  static Future<TappdSDK> createForBackground(
    TappdConfig config, {
    @visibleForTesting DateTime Function()? clock,
    @visibleForTesting bool autoRetry = true,
  }) =>
      _create(config, clock: clock, autoRetry: autoRetry, background: true);

  /// Reports a geofence crossing from a background isolate, where
  /// [initialize] hasn't run: for example the callback of `native_geofence`.
  /// Sends the crossing (and any dwell it completes) and waits for the send.
  /// Pass the same [TappdConfig] the app uses.
  static Future<void> handleGeofenceEventInBackground(
    TappdConfig config,
    String geofenceId,
    TappdGeofenceTrigger trigger, {
    TappdLatLng? position,
    DateTime? at,
    @visibleForTesting DateTime Function()? clock,
  }) async {
    final sdk = await createForBackground(config, clock: clock);
    try {
      await sdk.geofencing
          .handleEvent(geofenceId, trigger, position: position, at: at);
      await sdk._queue.settled();
    } finally {
      sdk.dispose();
    }
  }

  static Future<TappdSDK> _create(
    TappdConfig config, {
    DateTime Function()? clock,
    bool autoRetry = true,
    bool background = false,
  }) async {
    if (config.appId.trim().isEmpty) {
      throw ArgumentError.value(config.appId, 'appId', 'App ID is required');
    }
    final sdk = TappdSDK._(
      config,
      storage: config.storage ?? SharedPreferencesStorage(),
      api: TappdApiClient(
          apiUrl: config.apiUrl,
          appId: config.appId,
          httpClient: config.httpClient),
      deviceInfoProvider:
          config.deviceInfoProvider ?? PlatformDeviceInfoProvider(),
      clock: clock ?? DateTime.now,
      autoRetry: autoRetry,
      background: background,
    );
    await sdk._start();
    return sdk;
  }

  /// Resets the shared instance. Tests only.
  @visibleForTesting
  static void resetInstanceForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final TappdConfig config;
  final TappdStorage _storage;
  final TappdApiClient _api;
  final TappdDeviceInfoProvider _deviceInfoProvider;
  final DateTime Function() _clock;
  late final AttributionStore _attribution;
  late final RequestQueue _queue;

  /// In-app messages: fetch, display queue and tracking. Show them with
  /// `TappdInAppMessageHost`.
  late final TappdInAppMessages inAppMessages;

  /// Geofencing: start it with a [TappdGeofenceMonitor] for your location
  /// library, and the SDK keeps the nearest geofences watched and reports
  /// entries, exits and dwells.
  late final TappdGeofencing geofencing;

  final bool _background;

  late String _anonymousId;
  String? _externalId;
  String? _userId;
  String? _deviceId;
  TappdDeviceInfo? _deviceInfo;
  _Session? _session;
  _Screen? _screen;
  String? _pushToken;
  String? _pushPlatform;
  String? _pushRegistrationInFlight;
  bool _inBackground = false;
  bool _observing = false;
  bool _disposed = false;

  // ---------------------------------------------------------------------------
  // Start-up
  // ---------------------------------------------------------------------------

  Future<void> _start() async {
    _anonymousId = await _loadOrCreate(StorageKeys.anonymousId, 'anon');
    _deviceId = await _loadOrCreate(StorageKeys.deviceId, 'device');
    _externalId = await _storage.getString(StorageKeys.externalId);
    _userId = await _storage.getString(StorageKeys.userId);
    _pushToken = await _storage.getString(StorageKeys.pushToken);
    try {
      _deviceInfo = await _deviceInfoProvider.deviceInfo();
    } catch (_) {
      _deviceInfo = TappdDeviceInfo(platform: tappdPlatformName());
    }
    await _queue.load();

    if (_background) {
      unawaited(_queue.flush(force: true));
      _log('Started in the background');
      return;
    }

    _startNewSession();

    if (config.observeAppLifecycle) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }

    if (config.autoTrack) {
      unawaited(track('app.opened', {'isFirstLaunch': await _isFirstLaunch()}));
    }

    await inAppMessages.start();

    // Send anything left from the last run, and refresh the push registration.
    unawaited(_queue.flush(force: true));
    unawaited(_registerPushIfNeeded());

    _log('Initialized with App ID ${_short(config.appId)}');
  }

  Future<String> _loadOrCreate(String key, String prefix) async {
    try {
      final existing = await _storage.getString(key);
      if (existing != null && existing.isNotEmpty) return existing;
      final created = generateId(prefix, now: _clock());
      await _storage.setString(key, created);
      return created;
    } catch (e) {
      _log('Storage error, using an in-memory $prefix ID: $e');
      return generateId(prefix, now: _clock());
    }
  }

  Future<bool> _isFirstLaunch() async {
    try {
      final v = await _storage.getString(StorageKeys.firstLaunch);
      if (v == null) {
        await _storage.setString(StorageKeys.firstLaunch, 'false');
        return true;
      }
    } catch (_) {}
    return false;
  }

  // ---------------------------------------------------------------------------
  // Read-only state
  // ---------------------------------------------------------------------------

  /// ID for this install before (and after) the person logs in.
  String get anonymousId => _anonymousId;

  /// Your ID for the identified customer, or null before [identify].
  String? get externalId => _externalId;

  /// Tappd's user ID for the identified customer, or null.
  String? get userId => _userId;

  /// The current session ID.
  String? get sessionId => _session?.id;

  /// Stable ID for this install, sent with push registration.
  String? get deviceId => _deviceId;

  /// The last push token given to [setPushToken].
  String? get pushToken => _pushToken;

  /// Requests waiting to be sent.
  int get queuedRequestCount => _queue.length;

  /// Same as [anonymousId]; matches the React Native SDK.
  String getAnonymousId() => _anonymousId;

  /// Same as [sessionId]; matches the React Native SDK.
  String? getSessionId() => _session?.id;

  // ---------------------------------------------------------------------------
  // Sessions and lifecycle
  // ---------------------------------------------------------------------------

  void _startNewSession() {
    final now = _clock();
    _session = _Session(generateId('sess', now: now), now);
    _log('New session ${_short(_session!.id)}');
    unawaited(_queue.enqueue('/session/start', {
      'sessionId': _session!.id,
      'anonymousId': _anonymousId,
      'userId': _userId,
      'external_id': _externalId,
      'startedAt': now.millisecondsSinceEpoch,
      ..._basicDeviceInfo(),
    }));
  }

  /// Starts a new session if the last one timed out. Returns true if it did.
  bool _refreshSession() {
    final s = _session;
    if (s == null ||
        _clock().difference(s.lastActivityAt) > config.sessionTimeout) {
      if (s != null) _log('Session expired, starting a new one');
      _startNewSession();
      return true;
    }
    return false;
  }

  void _touchSession() => _session?.lastActivityAt = _clock();

  void _heartbeat() {
    final s = _session;
    if (s == null) return;
    unawaited(_queue.enqueue('/session/heartbeat', {
      'sessionId': s.id,
      'anonymousId': _anonymousId,
      'userId': _userId,
      'external_id': _externalId,
    }));
  }

  Map<String, Object?> _basicDeviceInfo() => {
        'platform': _deviceInfo?.platform ?? tappdPlatformName(),
        'version': _deviceInfo?.osVersion,
      };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(handleLifecycleChange(state));
  }

  /// Applies an app lifecycle change. Called for you when
  /// [TappdConfig.observeAppLifecycle] is on.
  @visibleForTesting
  Future<void> handleLifecycleChange(AppLifecycleState state) async {
    if (_disposed) return;
    if (state == AppLifecycleState.resumed && _inBackground) {
      _inBackground = false;
      final started = _refreshSession();
      _touchSession();
      if (!started) _heartbeat();
      _screen?.startedAt = _clock();
      if (config.autoTrack) unawaited(track('app.foreground'));
      inAppMessages.onForeground();
      geofencing.onForeground();
      unawaited(_queue.flush(force: true));
      unawaited(_registerPushIfNeeded());
    } else if (state == AppLifecycleState.paused && !_inBackground) {
      _inBackground = true;
      if (config.autoTrack) unawaited(track('app.background'));
      inAppMessages.onBackground();
      geofencing.onBackground();
      _endScreen();
    }
  }

  // ---------------------------------------------------------------------------
  // Identify
  // ---------------------------------------------------------------------------

  /// Links this install to a customer. Call it when the person signs in, and
  /// again whenever their details change.
  ///
  /// Events tracked before sign-in (under [anonymousId]) are merged into the
  /// customer. A push token set with [setPushToken] before sign-in is
  /// registered now.
  ///
  /// Returns once the request was sent or queued; it doesn't throw for
  /// network errors.
  Future<DeliveryResult> identify(TappdCustomer customer) async {
    final externalId = customer.externalId.trim();
    if (externalId.isEmpty) {
      throw ArgumentError.value(
          customer.externalId, 'externalId', 'externalId is required');
    }

    final switching = _externalId != null && _externalId != externalId;
    if (switching) {
      _log('identify() with a different externalId; call reset() on logout '
          'so the next person starts with a fresh anonymous ID');
    }

    final timezone = customer.timezone ?? await _safeTimezone();
    final payload = await _identifyPayload(customer, externalId, timezone);

    // No awaits between updating the identity and queueing the request, so a
    // push registration can't be queued in front of this identify.
    if (switching) _userId = null;
    _externalId = externalId;
    _userId ??= 'usr_$externalId';
    final pending = _queue.enqueue('/identify', payload);

    await _storage.setString(StorageKeys.externalId, externalId);
    await _storage.setString(StorageKeys.userId, _userId!);
    if (timezone != null) {
      await _storage.setString(StorageKeys.timezone, timezone);
    }

    final result = await pending;
    _log('Identify ${result.status.name}: $externalId');

    // Registers the push token for this customer (queued after identify).
    unawaited(_registerPushIfNeeded());
    inAppMessages.onIdentify();
    return result;
  }

  Future<Map<String, dynamic>> _identifyPayload(
      TappdCustomer c, String externalId, String? timezone) async {
    final system = <String, String>{};
    if (timezone != null) system['timezone'] = timezone;
    if (c.locale != null) system['locale'] = c.locale!;
    if (c.country != null) system['country'] = c.country!;
    if (c.city != null) system['city'] = c.city!;
    final deviceName = c.deviceName ?? _deviceInfo?.label;
    if (deviceName != null) system['last_device_name'] = deviceName;

    return {
      'external_id': externalId,
      'name': c.name,
      'email': c.email,
      'phone': c.phone,
      'timezone': timezone,
      if (system.isNotEmpty) 'systemAttributes': system,
      'anonymousId': _anonymousId,
      'attributes': _jsonSafe(c.attributes),
    };
  }

  /// Updates attributes of the identified customer. Throws [StateError] before
  /// [identify].
  Future<DeliveryResult> setCustomAttributes(Map<String, Object?> attributes) {
    final ext = _externalId;
    if (ext == null) {
      throw StateError('Call identify() before setCustomAttributes().');
    }
    return identify(TappdCustomer(externalId: ext, attributes: attributes));
  }

  /// Updates standard fields (email, phone, name…) of the identified customer.
  Future<DeliveryResult> setUserAttributes({
    String? email,
    String? phone,
    String? name,
    String? locale,
    String? country,
    String? city,
    Map<String, Object?> attributes = const {},
  }) {
    final ext = _externalId;
    if (ext == null) {
      throw StateError('Call identify() before setUserAttributes().');
    }
    return identify(TappdCustomer(
      externalId: ext,
      email: email,
      phone: phone,
      name: name,
      locale: locale,
      country: country,
      city: city,
      attributes: attributes,
    ));
  }

  // ---------------------------------------------------------------------------
  // Events
  // ---------------------------------------------------------------------------

  /// Records an event, for example `order.completed` or `stamp.added`.
  /// Never throws: a failed send is retried from the queue.
  Future<DeliveryResult> track(String eventName,
      [Map<String, Object?>? properties]) async {
    try {
      if (eventName.trim().isEmpty) {
        throw ArgumentError.value(eventName, 'eventName', 'is required');
      }
      _refreshSession();
      _touchSession();
      final s = _session!;
      final now = _clock();
      final touches = await _attribution.load();
      final timezone = _externalId != null ? await _timezoneIfChanged() : null;

      final result = await _queue.enqueue('/track', {
        'eventName': eventName,
        'properties': _jsonSafe(properties ?? const {}),
        'sessionId': s.id,
        'sessionStartTime': s.startedAt.millisecondsSinceEpoch,
        'sessionDuration': now.difference(s.startedAt).inSeconds,
        'userId': _userId ?? _anonymousId,
        'external_id': _externalId,
        'anonymousId': _anonymousId,
        'timezone': timezone,
        'attributionTouches': touches,
        // When the event happened on the device (the API uses its own receive
        // time today; this keeps the original time for queued events).
        'timestamp': now.toUtc().toIso8601String(),
        ..._basicDeviceInfo(),
      });
      unawaited(inAppMessages.onEventTracked(eventName, result.response));
      return result;
    } catch (e) {
      _log('track($eventName) failed: $e');
      return DeliveryResult(DeliveryStatus.dropped, error: e);
    }
  }

  /// Records time on a screen. The SDK sends `screen.viewed` with the screen
  /// name and `duration` (seconds) when the person leaves it or the app goes
  /// to the background. Use [TappdNavigatorObserver] to do this for you.
  Future<void> trackScreen(String screenName,
      [Map<String, Object?>? properties]) async {
    if (screenName.isEmpty) return;
    if (_screen?.name == screenName) return;
    _endScreen();
    _refreshSession();
    _touchSession();
    _screen = _Screen(screenName, _clock(), {...?properties});
    _log('Screen: $screenName');
    inAppMessages.onScreen();
  }

  void _endScreen() {
    final s = _screen;
    if (s == null) return;
    _screen = null;
    final duration = _clock().difference(s.startedAt).inSeconds;
    unawaited(track('screen.viewed', {
      ...s.properties,
      'screenName': s.name,
      'duration': duration,
    }));
  }

  /// Records `deep_link.opened` with the path and UTM parameters, like the
  /// React Native SDK. Call it from your deep link handler (go_router
  /// `redirect`, app_links, uni_links…).
  Future<DeliveryResult> trackDeepLink(Uri uri) {
    final utm = <String, String>{};
    for (final p in const ['source', 'medium', 'campaign', 'term', 'content']) {
      final v = uri.queryParameters['utm_$p'];
      if (v != null && v.isNotEmpty) utm[p] = v;
    }
    return track('deep_link.opened', {
      'url': uri.toString(),
      'path': uri.path,
      if (utm.isNotEmpty) 'utm': utm,
    });
  }

  // ---------------------------------------------------------------------------
  // Push
  // ---------------------------------------------------------------------------

  /// Gives the SDK the device's FCM registration token. Call it at start-up
  /// with `FirebaseMessaging.instance.getToken()` and again from
  /// `onTokenRefresh`, or let `TappdFirebaseMessaging.attach` do it.
  ///
  /// The token is registered once the customer is identified (Tappd sends push
  /// to customers, not anonymous installs). It is registered again when the
  /// token or the customer changes, and refreshed once a day.
  Future<DeliveryResult?> setPushToken(String token, {String? platform}) async {
    final t = token.trim();
    if (t.isEmpty) return null;
    if (platform != null) _pushPlatform = platform;
    if (_pushToken != t) {
      _pushToken = t;
      await _storage.setString(StorageKeys.pushToken, t);
      _log('Push token set: ${_short(t)}');
    }
    return _registerPushIfNeeded();
  }

  /// Registers a push token right away, like the React Native SDK's
  /// `registerPushToken`. Prefer [setPushToken], which also waits for identify.
  Future<DeliveryResult?> registerPushToken(
      String token, String platform) async {
    _pushPlatform = platform;
    _pushToken = token.trim();
    await _storage.setString(StorageKeys.pushToken, _pushToken!);
    return _registerPushIfNeeded(force: true);
  }

  String? get _registrationKey {
    final t = _pushToken;
    final ext = _externalId;
    if (t == null || ext == null) return null;
    return '$ext|$t';
  }

  Future<DeliveryResult?> _registerPushIfNeeded({bool force = false}) async {
    final key = _registrationKey;
    if (key == null) {
      if (_pushToken != null) {
        _log('Push token will be registered after identify()');
      }
      return null;
    }
    if (_pushRegistrationInFlight == key && !force) return null;
    if (!force) {
      final raw = await _storage.getString(StorageKeys.pushRegistration);
      if (raw != null) {
        try {
          final saved = jsonDecode(raw) as Map<String, dynamic>;
          final at = DateTime.tryParse(saved['at']?.toString() ?? '');
          if (saved['key'] == key &&
              at != null &&
              _clock().difference(at) < const Duration(hours: 24)) {
            return null;
          }
        } catch (_) {}
      }
    }
    _pushRegistrationInFlight = key;
    final info = _deviceInfo ?? TappdDeviceInfo(platform: tappdPlatformName());
    final result = await _queue.enqueue('/register-device', {
      'userId': _userId,
      'external_id': _externalId,
      'anonymousId': _anonymousId,
      'pushToken': _pushToken,
      'platform': _pushPlatform ?? info.platform,
      'deviceId': _deviceId,
      'deviceModel': info.deviceModel,
      'deviceBrand': info.deviceBrand,
      'deviceName': info.deviceName,
      'osName': info.osName,
      'osVersion': info.osVersion,
      'carrier': info.carrier,
      'metadata': {
        'sdk': sdkName,
        'sdkVersion': sdkVersion,
        'pushProvider': 'fcm',
      },
    });
    if (result.status != DeliveryStatus.queued &&
        _pushRegistrationInFlight == key) {
      _pushRegistrationInFlight = null;
    }
    return result;
  }

  /// Reports that the person opened a push (tapped the notification).
  /// Pushes that didn't come from Tappd are ignored, so it is safe to call for
  /// every notification your app opens.
  Future<DeliveryResult?> trackPushOpened(TappdPushMessage message) =>
      _pushInteraction(message, 'opened');

  /// Same as [trackPushOpened]; accepts a raw message map. Matches the React
  /// Native SDK's `trackPushOpen(remoteMessage)`.
  Future<DeliveryResult?> trackPushOpen(Map<String, dynamic> remoteMessage) =>
      trackPushOpened(TappdPushMessage.fromMap(remoteMessage));

  /// Reports a tap on one of the push's action buttons ([TappdPushMessage.actions]).
  Future<DeliveryResult?> trackPushActionTapped(
    TappdPushMessage message,
    String actionId, {
    String? actionType,
  }) {
    final type = actionType ??
        message.actions
            .where((a) => a.id == actionId)
            .map((a) => a.action)
            .firstOrNull;
    return _pushInteraction(message, 'clicked',
        actionId: actionId, actionType: type);
  }

  /// Reports that the person dismissed a push.
  ///
  /// With [actionId] (a "Dismiss" button), Tappd counts the button tap without
  /// marking the message clicked. Without it, the SDK records a
  /// `push_notification.dismissed` event: the push API has no plain
  /// "dismissed" state yet, so this doesn't change the delivery log.
  Future<DeliveryResult?> trackPushDismissed(TappdPushMessage message,
      {String? actionId}) {
    if (actionId != null) {
      return _pushInteraction(message, 'clicked',
          actionId: actionId, actionType: 'dismiss');
    }
    if (!message.isFromTappd) return Future.value(null);
    return track('push_notification.dismissed',
        message.toEventProperties(platform: _platform));
  }

  String get _platform =>
      _pushPlatform ?? _deviceInfo?.platform ?? tappdPlatformName();

  Future<DeliveryResult?> _pushInteraction(
    TappdPushMessage message,
    String type, {
    String? actionId,
    String? actionType,
  }) async {
    if (!message.isFromTappd) {
      _log('Ignoring a push that did not come from Tappd');
      return null;
    }
    try {
      final properties = message.toEventProperties(platform: _platform);
      final deliveryLogId = message.deliveryLogId;
      await _attribution.record(
        channel: 'push',
        touchType: type == 'clicked' ? 'click' : 'impression',
        messageId: message.messageId ?? deliveryLogId,
        deliveryLogId: deliveryLogId,
        journeyId: message.journeyId,
        enrollmentId: message.enrollmentId,
        stepId: message.stepId,
        source: 'push',
        sessionId: _session?.id,
      );

      if (deliveryLogId == null) {
        return await track('push_notification.$type', {
          ...properties,
          if (actionId != null) 'actionId': actionId,
          if (actionType != null) 'actionType': actionType,
        });
      }
      return await _queue.enqueue('/push/interactions', {
        'type': type,
        'deliveryLogId': deliveryLogId,
        'enrollmentId': message.enrollmentId,
        'journeyId': message.journeyId,
        'stepId': message.stepId,
        'customerId': message.customerId,
        'platform': _platform,
        'deviceId': _deviceId,
        'anonymousId': _anonymousId,
        'actionId': actionId,
        'actionType': actionType,
        'metadata': properties,
      });
    } catch (e) {
      _log('Push $type report failed: $e');
      return DeliveryResult(DeliveryStatus.dropped, error: e);
    }
  }

  /// Push subscription state for the identified customer.
  Future<TappdPushSubscription> checkPushSubscription() async {
    final res = await _api.get('/push-subscription-status', {
      'userId': _userId ?? _anonymousId,
      'external_id': _externalId,
    });
    final data = res['data'];
    if (res['success'] == true && data is Map) {
      return TappdPushSubscription(
        subscribed: data['subscribed'] == true,
        status: data['status']?.toString() ?? 'unknown',
        deviceCount: (data['deviceCount'] as num?)?.toInt() ?? 0,
      );
    }
    throw StateError('Could not read the push subscription status');
  }

  // ---------------------------------------------------------------------------
  // Geofences
  // ---------------------------------------------------------------------------

  /// The geofences this device should watch: the nearest ones to [position]
  /// (up to the phone's limit), or the latest ones without a position.
  /// [geofencing] calls this for you; use it directly only if you manage the
  /// watched regions yourself.
  Future<TappdGeofenceList> getGeofences({TappdLatLng? position}) async {
    final ok = position != null && position.isValid;
    final res = await _api.get('/geofences', {
      if (ok) 'latitude': position.latitude.toString(),
      if (ok) 'longitude': position.longitude.toString(),
    });
    final data = res['data'];
    return data is Map
        ? TappdGeofenceList.fromJson(Map<String, dynamic>.from(data))
        : const TappdGeofenceList();
  }

  /// Records a crossing for the current customer: Tappd saves
  /// `geofence.entered`, `geofence.exited` or `geofence.dwelled`. Queued and
  /// retried like [track]. [geofencing] calls this for you; use it directly
  /// only if you watch regions and time dwell yourself.
  Future<DeliveryResult> reportGeofenceEvent(
      String geofenceId, TappdGeofenceTrigger trigger,
      {TappdLatLng? position, DateTime? at}) async {
    try {
      final ok = position != null && position.isValid;
      return await _queue.enqueue('/geofences/events', {
        'geofenceId': geofenceId,
        'trigger': trigger.name,
        'userId': _userId ?? _anonymousId,
        'external_id': _externalId,
        'anonymousId': _anonymousId,
        'sessionId': _session?.id,
        if (ok) 'latitude': position.latitude,
        if (ok) 'longitude': position.longitude,
        'timestamp': (at ?? _clock()).toUtc().toIso8601String(),
      });
    } catch (e) {
      _log('Geofence report failed: $e');
      return DeliveryResult(DeliveryStatus.dropped, error: e);
    }
  }

  // ---------------------------------------------------------------------------
  // Queue callbacks
  // ---------------------------------------------------------------------------

  void _onSettled(QueuedRequest request, DeliveryResult result) {
    switch (request.path) {
      case '/identify':
        if (result.isDelivered) unawaited(_afterIdentify(request, result));
        break;
      case '/register-device':
        unawaited(_afterRegister(request, result));
        break;
      case '/push/interactions':
        // The delivery log wasn't found (for example a test send): keep the
        // open as an event, like the React Native SDK.
        if (result.status == DeliveryStatus.dropped &&
            result.error is TappdHttpException) {
          final type = request.body['type'];
          final props = request.body['metadata'];
          unawaited(_queue.enqueue('/track', {
            'eventName': 'push_notification.$type',
            'properties': props is Map ? props : const {},
            'userId': _userId ?? _anonymousId,
            'external_id': _externalId,
            'anonymousId': _anonymousId,
            'sessionId': _session?.id,
            ..._basicDeviceInfo(),
          }));
        }
        break;
    }
  }

  Future<void> _afterIdentify(
      QueuedRequest request, DeliveryResult result) async {
    final data = result.response?['data'];
    final ext = request.body['external_id'];
    if (data is Map && ext == _externalId) {
      final serverUserId = data['userId'];
      if (serverUserId is String && serverUserId.isNotEmpty) {
        _userId = serverUserId;
        await _storage.setString(StorageKeys.userId, serverUserId);
      }
    }
    // Attribution: move touches recorded while anonymous to the customer.
    unawaited(_queue.enqueue('/attribution/identify-merge', {
      'anonymousId': request.body['anonymousId'],
      'userId': _userId,
      'external_id': ext,
      'customerId': data is Map ? data['customerId']?.toString() : null,
    }));
    final touches = await _attribution.load();
    if (touches.isNotEmpty) {
      unawaited(_queue.enqueue('/attribution/touches', {
        'touches': touches,
        'anonymousId': request.body['anonymousId'],
        'userId': _userId,
        'external_id': ext,
      }));
    }
    // Link the current session to the customer and refresh last seen.
    _heartbeat();
  }

  Future<void> _afterRegister(
      QueuedRequest request, DeliveryResult result) async {
    final key = '${request.body['external_id']}|${request.body['pushToken']}';
    if (_pushRegistrationInFlight == key) _pushRegistrationInFlight = null;
    if (result.isDelivered) {
      await _storage.setString(StorageKeys.pushRegistration,
          jsonEncode({'key': key, 'at': _clock().toUtc().toIso8601String()}));
      _log('Push token registered');
    } else {
      // 404 means the customer doesn't exist yet: identify() registers again.
      await _storage.remove(StorageKeys.pushRegistration);
      _log('Push registration not accepted: ${result.error}');
    }
  }

  // ---------------------------------------------------------------------------
  // Reset, flush, dispose
  // ---------------------------------------------------------------------------

  /// Call on logout. Forgets the customer, starts a new anonymous ID and a new
  /// session. Requests already queued are still sent under the identity they
  /// were made with. The push token is kept and registered for the next
  /// customer who signs in.
  Future<void> reset() async {
    _endScreen();
    _externalId = null;
    _userId = null;
    _pushRegistrationInFlight = null;
    await _storage.remove(StorageKeys.externalId);
    await _storage.remove(StorageKeys.userId);
    await _storage.remove(StorageKeys.pushRegistration);
    await _storage.remove(StorageKeys.anonymousId);
    _anonymousId = await _loadOrCreate(StorageKeys.anonymousId, 'anon');
    await inAppMessages.reset();
    _startNewSession();
    _log('Reset');
  }

  /// Sends queued requests now, ignoring the retry wait.
  Future<void> flush() => _queue.flush(force: true);

  /// Waits for queued work and storage writes in progress. For tests.
  @visibleForTesting
  Future<void> idle() async {
    await Future<void>.delayed(Duration.zero);
    await _queue.settled();
    await Future<void>.delayed(Duration.zero);
    await _queue.settled();
  }

  /// Stops listening to the app lifecycle and retry timers.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    _queue.dispose();
    inAppMessages.dispose();
    geofencing.dispose();
    _api.close();
    if (identical(_instance, this)) _instance = null;
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  Future<String?> _safeTimezone() async {
    try {
      return await _deviceInfoProvider.timezone();
    } catch (_) {
      return null;
    }
  }

  Future<String?> _timezoneIfChanged() async {
    final current = await _safeTimezone();
    if (current == null) return null;
    final stored = await _storage.getString(StorageKeys.timezone);
    if (stored == current) return null;
    await _storage.setString(StorageKeys.timezone, current);
    return current;
  }

  /// Converts values JSON can't carry (DateTime, Uri, enums…) to strings.
  static Map<String, dynamic> _jsonSafe(Map<String, Object?> input) {
    Object? convert(Object? v) {
      if (v == null || v is num || v is bool || v is String) return v;
      if (v is DateTime) return v.toUtc().toIso8601String();
      if (v is Map) {
        return v.map((k, value) => MapEntry(k.toString(), convert(value)));
      }
      if (v is Iterable) return v.map(convert).toList();
      if (v is Enum) return v.name;
      return v.toString();
    }

    return input.map((k, v) => MapEntry(k, convert(v)));
  }

  static String _short(String s) =>
      s.length <= 12 ? s : '${s.substring(0, 12)}…';

  void _log(String message) {
    if (!config.debug) return;
    final logger = config.logger;
    if (logger != null) {
      logger('[Tappd] $message');
    } else {
      debugPrint('[Tappd] $message');
    }
  }
}

class _IamBridge implements IamSdkBridge {
  _IamBridge(this._sdk);
  final TappdSDK _sdk;

  @override
  TappdApiClient get api => _sdk._api;
  @override
  RequestQueue get queue => _sdk._queue;
  @override
  TappdStorage get storage => _sdk._storage;
  @override
  DateTime now() => _sdk._clock();
  @override
  String get anonymousId => _sdk._anonymousId;
  @override
  String? get userId => _sdk._userId;
  @override
  String? get externalId => _sdk._externalId;
  @override
  String? get sessionId => _sdk._session?.id;
  @override
  Future<DeliveryResult> track(
          String eventName, Map<String, Object?> properties) =>
      _sdk.track(eventName, properties);
  @override
  Future<void> recordTouch(
      Map<String, dynamic> message, String touchType) async {
    String? s(Object? v) => v == null || v == '' ? null : v.toString();
    await _sdk._attribution.record(
      channel: 'in_app_message',
      touchType: touchType,
      messageId: s(message['_id']),
      deliveryLogId: s(message['deliveryLogId']),
      journeyId: s(message['journeyId']),
      enrollmentId: s(message['enrollmentId']),
      stepId: s(message['stepId']),
      source: 'iam',
      sessionId: _sdk._session?.id,
    );
  }

  @override
  void log(String message) => _sdk._log(message);
}
