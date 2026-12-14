// In-app message engine: fetch, cache, triggers, one-at-a-time display queue,
// polling and tracking. Port of the in-app message part of the React Native
// SDK's index.ts. Rendering lives in widgets/; this file has no widgets.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../api_client.dart';
import '../request_queue.dart';
import '../storage.dart';
import 'iam_games.dart';
import 'iam_util.dart';

/// Settings for in-app messages, in `TappdConfig.inAppMessages`.
class TappdInAppMessageSettings {
  const TappdInAppMessageSettings({
    this.enabled = true,
    this.autoDisplay = true,
    this.pollingInterval = const Duration(seconds: 60),
    this.minPollingInterval = const Duration(seconds: 15),
    this.inactivityThreshold = const Duration(minutes: 5),
    this.fetchDedupe = const Duration(seconds: 2),
    this.launchFetchDelay = const Duration(seconds: 1),
    this.polling = true,
  });

  /// Fetch and show in-app messages. Off: the SDK never asks for them.
  final bool enabled;

  /// Show messages as they become eligible. Off: call
  /// [TappdInAppMessages.displayPendingMessages] yourself.
  final bool autoDisplay;

  /// How often to look for new messages while the person is active.
  final Duration pollingInterval;
  final Duration minPollingInterval;

  /// Polling stops after this long without activity.
  final Duration inactivityThreshold;

  /// Repeat fetches within this window use the cache.
  final Duration fetchDedupe;

  /// Wait before the first fetch after start.
  final Duration launchFetchDelay;

  /// Poll at all. Turn off in tests.
  final bool polling;
}

/// An in-app message as the API delivers it. [raw] is the JSON; the renderer
/// reads its `config`.
class TappdInAppMessage {
  TappdInAppMessage(this.raw);

  final Map<String, dynamic> raw;

  String get id => '${raw['_id'] ?? raw['id'] ?? ''}';
  Map<String, dynamic> get config => asMap(raw['config']);
  Map<String, dynamic> get triggerConfig =>
      asMap(raw['triggerConfig'] ?? config['triggerConfig']);
  DateTime? get expiresAt => parseDate(raw['expiresAt']);
  bool get isTest => raw['isTest'] == true;
  bool get journeyRecurring => raw['journeyRecurring'] == true;
  String get displayType => effectiveMessageType(config);

  bool isExpired(DateTime now) {
    final e = expiresAt;
    return e != null && now.isAfter(e);
  }

  @override
  String toString() => 'TappdInAppMessage($id, $displayType)';
}

/// Who receives a message to show. The default is [TappdInAppMessageHost].
typedef TappdMessageRenderCallback = void Function(TappdInAppMessage message);

/// Opens a link from a message. Return true when you handled it (for example
/// with go_router); false lets the SDK open it with url_launcher.
typedef TappdLinkHandler = Future<bool> Function(Uri uri);

/// What the engine needs from the SDK. Implemented inside TappdSDK.
abstract class IamSdkBridge {
  TappdApiClient get api;
  RequestQueue get queue;
  TappdStorage get storage;
  DateTime now();
  String get anonymousId;
  String? get userId;
  String? get externalId;
  String? get sessionId;
  Future<DeliveryResult> track(String eventName, Map<String, Object?> properties);
  Future<void> recordTouch(Map<String, dynamic> message, String touchType);
  void log(String message);
}

/// In-app messages for one SDK instance: `TappdSDK.instance.inAppMessages`.
class TappdInAppMessages {
  TappdInAppMessages(this._sdk, this.settings);

  final IamSdkBridge _sdk;
  final TappdInAppMessageSettings settings;

  static const cacheKey = '_tappd_message_cache';
  static const shownKey = '_tappd_shown_messages';

  final LinkedHashMap<String, Map<String, dynamic>> _cache = LinkedHashMap();
  final Set<String> _shown = {};
  final Set<String> _displayed = {};
  final Map<String, DateTime> _recentEvents = {};
  final Map<String, Set<String>> _eventTriggered = {};
  final List<void Function(List<TappdInAppMessage>)> _listeners = [];
  bool _shownLoaded = false;
  DateTime? _lastFetch;
  String? _activeMessageId;
  TappdMessageRenderCallback? _render;
  VoidCallback? _dismissCurrent;
  Timer? _pollTimer;
  Timer? _activityTimer;
  Timer? _launchTimer;
  DateTime _lastActivity = DateTime.now();
  bool _active = true;
  bool _foreground = true;
  bool _disposed = false;

  /// Opens message links; set by the host or your app.
  TappdLinkHandler? linkHandler;

  /// The message on screen, if any.
  String? get activeMessageId => _activeMessageId;

  /// Messages waiting in the cache.
  List<TappdInAppMessage> get cachedMessages =>
      _cache.values.map(TappdInAppMessage.new).toList();

  bool get enabled => settings.enabled;

  // ---------------------------------------------------------------------------
  // Start-up and lifecycle (called by TappdSDK)
  // ---------------------------------------------------------------------------

  Future<void> start() async {
    if (!enabled) return;
    _lastActivity = _sdk.now();
    await _loadShown();
    await _loadCache();
    if (!settings.autoDisplay) return;
    _launchTimer = Timer(settings.launchFetchDelay, () {
      unawaited(displayPendingMessages(forceRefresh: true));
    });
    _startPolling();
    _activityTimer = Timer.periodic(const Duration(minutes: 1), (_) => _checkInactivity());
  }

  void onForeground() {
    _foreground = true;
    updateActivity();
    _startPolling();
  }

  void onBackground() {
    _foreground = false;
    _stopPolling();
  }

  void onIdentify() {
    if (!enabled || !settings.autoDisplay) return;
    Timer(const Duration(milliseconds: 500), () {
      unawaited(displayPendingMessages(forceRefresh: true));
    });
  }

  void onScreen() {
    updateActivity();
    if (!enabled || !settings.autoDisplay) return;
    Timer(const Duration(milliseconds: 100), () {
      unawaited(displayPendingMessages(forceRefresh: true));
    });
  }

  /// Called after every tracked event with the API's response (null if queued).
  Future<void> onEventTracked(String eventName, Map<String, dynamic>? response) async {
    if (!enabled) return;
    updateActivity();
    final now = _sdk.now();
    _recentEvents[eventName] = now;
    _recentEvents.removeWhere((_, t) => now.difference(t) > const Duration(hours: 1));
    final personalized = asList(asMap(response?['data'])['inAppMessages']);
    if (personalized.isNotEmpty) {
      _sdk.log('Received ${personalized.length} message(s) from event tracking');
      for (final m in personalized.map(asMap)) {
        final id = '${m['_id'] ?? ''}';
        if (id.isNotEmpty) _cache[id] = m;
      }
      await _saveCache();
      await displayPendingMessages();
    } else {
      await _checkEventTriggers(eventName);
    }
  }

  /// Marks the person active; resumes polling after inactivity.
  void updateActivity() {
    final wasInactive = !_active;
    _lastActivity = _sdk.now();
    if (wasInactive && enabled && settings.autoDisplay) {
      _active = true;
      _sdk.log('Active again: fetching in-app messages');
      unawaited(displayPendingMessages(forceRefresh: true));
      _startPolling();
    }
    _active = true;
  }

  void _checkInactivity() {
    if (_active && _sdk.now().difference(_lastActivity) >= settings.inactivityThreshold) {
      _active = false;
      _stopPolling();
    }
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!enabled || !settings.autoDisplay || !settings.polling || !_active || !_foreground || _disposed) return;
    final interval = settings.pollingInterval < settings.minPollingInterval
        ? settings.minPollingInterval
        : settings.pollingInterval;
    _pollTimer = Timer.periodic(interval, (_) {
      _checkInactivity();
      if (_active) {
        unawaited(displayPendingMessages());
      } else {
        _stopPolling();
      }
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  /// Called on logout: forgets cached messages and event triggers.
  Future<void> reset() async {
    _stopPolling();
    _cache.clear();
    _recentEvents.clear();
    _eventTriggered.clear();
    _displayed.clear();
    _activeMessageId = null;
    _lastFetch = null;
    await _sdk.storage.remove(cacheKey);
    if (enabled && settings.autoDisplay) _startPolling();
  }

  void dispose() {
    _disposed = true;
    _stopPolling();
    _activityTimer?.cancel();
    _launchTimer?.cancel();
  }

  // ---------------------------------------------------------------------------
  // Rendering hooks
  // ---------------------------------------------------------------------------

  /// Who shows messages. [TappdInAppMessageHost] sets this; set your own to
  /// draw messages yourself.
  void setMessageRenderCallback(TappdMessageRenderCallback? callback) => _render = callback;

  /// Called by [dismissCurrentInAppMessage] to hide the message on screen.
  void setDismissCurrentHandler(VoidCallback? handler) => _dismissCurrent = handler;

  /// Hides the message on screen without recording anything.
  void dismissCurrentInAppMessage() => _dismissCurrent?.call();

  /// Notified with the list after each successful fetch. Returns a function
  /// that unsubscribes.
  VoidCallback subscribe(void Function(List<TappdInAppMessage> messages) listener) {
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  // ---------------------------------------------------------------------------
  // Cache
  // ---------------------------------------------------------------------------

  Future<void> _loadShown() async {
    if (_shownLoaded) return;
    _shownLoaded = true;
    try {
      final raw = await _sdk.storage.getString(shownKey);
      if (raw != null) {
        for (final id in asList(jsonDecode(raw))) {
          if (id is String && id.isNotEmpty) _shown.add(id);
        }
      }
    } catch (_) {}
  }

  Future<void> _saveShown() async {
    try {
      await _sdk.storage.setString(shownKey, jsonEncode(_shown.toList()));
    } catch (_) {}
  }

  bool _expired(Map<String, dynamic> m) => TappdInAppMessage(m).isExpired(_sdk.now());

  Future<void> _loadCache() async {
    try {
      final raw = await _sdk.storage.getString(cacheKey);
      if (raw == null) return;
      final data = asMap(jsonDecode(raw));
      final entries = asList(data['messages']);
      for (final e in entries) {
        final pair = asList(e);
        if (pair.length != 2) continue;
        final m = asMap(pair[1]);
        if (!_expired(m)) _cache['${pair[0]}'] = m;
      }
      final ts = data['timestamp'];
      if (ts is num) _lastFetch = DateTime.fromMillisecondsSinceEpoch(ts.toInt());
      if (_cache.isEmpty) {
        await _sdk.storage.remove(cacheKey);
      } else {
        await _saveCache();
        if (settings.autoDisplay) unawaited(displayPendingMessages());
      }
    } catch (e) {
      _sdk.log('Could not read the message cache: $e');
    }
  }

  Future<void> _saveCache() async {
    try {
      await _sdk.storage.setString(
          cacheKey,
          jsonEncode({
            'messages': _cache.entries.map((e) => [e.key, e.value]).toList(),
            'timestamp': (_lastFetch ?? _sdk.now()).millisecondsSinceEpoch,
          }));
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Fetch
  // ---------------------------------------------------------------------------

  /// Messages waiting for this person. Uses the cache within the dedupe
  /// window unless [forceRefresh]; falls back to the cache when offline.
  Future<List<TappdInAppMessage>> getInAppMessages({bool forceRefresh = false}) async {
    final now = _sdk.now();
    final before = _cache.length;
    _cache.removeWhere((_, m) => _expired(m));
    if (_cache.length != before) await _saveCache();

    final last = _lastFetch;
    if (!forceRefresh &&
        settings.fetchDedupe > Duration.zero &&
        last != null &&
        now.difference(last) < settings.fetchDedupe) {
      return cachedMessages;
    }

    try {
      final res = await _sdk.api.get('/in-app-messages', {
        'userId': _sdk.userId ?? _sdk.anonymousId,
        'externalId': _sdk.externalId,
      });
      final fetched = asList(asMap(res['data'])['messages']).map(asMap).where((m) => !_expired(m)).toList();
      final fetchedIds = fetched.map((m) => '${m['_id']}').toSet();
      _cache.removeWhere((id, m) => fetchedIds.contains(id) || _expired(m));
      for (final m in fetched) {
        final id = '${m['_id']}';
        _cache[id] = m;
        final trigger = TappdInAppMessage(m).triggerConfig;
        final eventName = asString(trigger['eventName']);
        if (trigger['type'] == 'event' && eventName != null && !_eventOccurred(eventName)) {
          _registerEventTrigger(eventName, id);
        }
      }
      _lastFetch = _sdk.now();
      await _saveCache();
      _sdk.log('Fetched ${fetched.length} in-app message(s)');
      final list = fetched.map(TappdInAppMessage.new).toList();
      for (final l in List.of(_listeners)) {
        try {
          l(list);
        } catch (_) {}
      }
      // Fetched plus still-valid cached ones (for example a message that came
      // with a /track response): the cache is the queue.
      return cachedMessages;
    } catch (e) {
      if (_cache.isNotEmpty) {
        _sdk.log('In-app message fetch failed, using the cache: $e');
        return cachedMessages;
      }
      rethrow;
    }
  }

  /// Fetches now and shows the next eligible message.
  Future<void> syncInAppMessages() => displayPendingMessages(forceRefresh: true);

  // ---------------------------------------------------------------------------
  // Display queue
  // ---------------------------------------------------------------------------

  bool _evaluateTrigger(TappdInAppMessage m) {
    final t = m.triggerConfig;
    final type = t['type'];
    if (t.isEmpty || type == null || type == 'immediate' || type == 'delay') return true;
    if (type == 'event') {
      final name = asString(t['eventName']);
      if (name == null) return false;
      if (_eventOccurred(name)) return true;
      _registerEventTrigger(name, m.id);
      return false;
    }
    return true;
  }

  bool _eventOccurred(String name, [Duration within = const Duration(hours: 1)]) {
    final t = _recentEvents[name];
    return t != null && _sdk.now().difference(t) < within;
  }

  void _registerEventTrigger(String eventName, String messageId) {
    _eventTriggered.putIfAbsent(eventName, () => <String>{}).add(messageId);
  }

  Future<void> _checkEventTriggers(String eventName) async {
    final waiting = _eventTriggered[eventName];
    if (waiting == null || waiting.isEmpty) return;
    final candidates = <Map<String, dynamic>>[];
    for (final id in waiting) {
      final m = _cache[id];
      if (m == null || _displayed.contains(id)) continue;
      final t = TappdInAppMessage(m).triggerConfig;
      if (t['type'] == 'event' && t['eventName'] == eventName) candidates.add(m);
    }
    if (candidates.isNotEmpty && _activeMessageId == null) {
      await displayInAppMessage(TappdInAppMessage(sortInAppMessagesByPriority(candidates).first));
    }
    waiting.removeWhere((id) => _displayed.contains(id) || _shown.contains(id));
    if (waiting.isEmpty) _eventTriggered.remove(eventName);
  }

  TappdInAppMessage? _pickNext(List<TappdInAppMessage> messages) {
    final now = _sdk.now();
    final candidates = messages
        .where((m) {
          if (m.id.isEmpty || _displayed.contains(m.id) || m.isExpired(now)) return false;
          if (_shown.contains(m.id) && !m.journeyRecurring) return false;
          return _evaluateTrigger(m);
        })
        .map((m) => m.raw)
        .toList();
    if (candidates.isEmpty) return null;
    return TappdInAppMessage(sortInAppMessagesByPriority(candidates).first);
  }

  /// Fetches (when due) and shows the highest-priority eligible message.
  Future<void> displayPendingMessages({bool forceRefresh = false}) async {
    if (!enabled || _disposed) return;
    try {
      await _loadShown();
      if (_activeMessageId != null) return;
      final messages = await getInAppMessages(forceRefresh: forceRefresh);
      final next = _pickNext(messages);
      if (next != null) await displayInAppMessage(next);
    } catch (e) {
      _sdk.log('Display pending messages error: $e');
    }
  }

  /// Shows one message, subject to the queue, expiry, trigger and shown-once
  /// rules unless [forceDisplay] (test sends always show).
  Future<bool> displayInAppMessage(TappdInAppMessage message, {bool forceDisplay = false}) async {
    try {
      await _loadShown();
      final force = forceDisplay || message.isTest;
      if (_activeMessageId != null && !force) return false;
      if (message.isExpired(_sdk.now())) return false;
      if (!force && _displayed.contains(message.id)) return false;
      if (!force &&
          message.triggerConfig['type'] == 'immediate' &&
          _shown.contains(message.id) &&
          !message.journeyRecurring) {
        return false;
      }
      if (!forceDisplay && !_evaluateTrigger(message)) return false;
      final render = _render;
      if (render == null) {
        _sdk.log('No in-app message host: add TappdInAppMessageHost or setMessageRenderCallback()');
        return false;
      }
      _activeMessageId = message.id;
      render(message);
      _displayed.add(message.id);
      _shown.add(message.id);
      unawaited(_saveShown());
      await trackMessageEvent(message.id, 'viewed', const {});
      await _markDelivered(message.id);
      _sdk.log('In-app message shown: ${message.id}');
      return true;
    } catch (e) {
      if (_activeMessageId == message.id) _activeMessageId = null;
      _sdk.log('Display message error: $e');
      return false;
    }
  }

  /// Shows a specific message, for example from an IAM push.
  Future<void> triggerInAppMessageById(String messageId,
      {bool forceRefresh = true, bool forceDisplay = false}) async {
    if (_activeMessageId != null && !forceDisplay) return;
    final attempts = forceDisplay ? 2 : 1;
    for (var attempt = 0; attempt < attempts; attempt++) {
      try {
        if (attempt > 0) await Future<void>.delayed(const Duration(milliseconds: 500));
        final messages = await getInAppMessages(forceRefresh: forceRefresh || attempt > 0);
        final target = messages.where((m) => m.id == messageId || '${m.raw['id']}' == messageId).firstOrNull;
        if (target == null) continue;
        await displayInAppMessage(target, forceDisplay: forceDisplay);
        return;
      } catch (e) {
        if (attempt == attempts - 1) _sdk.log('triggerInAppMessageById error: $e');
      }
    }
  }

  /// Closes a message: records it, tells the API, and shows the next one.
  /// [closeSource] says how: `close_button`, `overlay`, `back_button`,
  /// `button_action` or `programmatic`.
  Future<void> dismissMessage(String messageId, {String closeSource = 'programmatic'}) async {
    try {
      _displayed.remove(messageId);
      await trackMessageEvent(messageId, 'dismissed', {'closeSource': closeSource});
      await trackMessageEvent(messageId, 'closed', {'closeSource': 'dismiss'});
      unawaited(_sdk.queue.enqueue('/in-app-messages/${Uri.encodeComponent(messageId)}/dismiss', const {}));
      if (_cache.remove(messageId) != null) unawaited(_saveCache());
    } catch (e) {
      _sdk.log('Dismiss message error: $e');
    } finally {
      if (_activeMessageId == messageId) _activeMessageId = null;
    }
    await displayPendingMessages();
  }

  /// Closes the message on screen (or [messageId]).
  Future<void> closeIAM([String? messageId]) async {
    final id = messageId ?? _activeMessageId ?? (_displayed.isEmpty ? null : _displayed.first);
    if (id == null) return;
    await trackMessageEvent(id, 'closed', {'closeSource': 'closeIAM_method'});
    _dismissCurrent?.call();
    await dismissMessage(id);
  }

  Future<void> _markDelivered(String messageId) async {
    final r = await _sdk.queue.enqueue('/in-app-messages/${Uri.encodeComponent(messageId)}/delivered', const {});
    if (r.status != DeliveryStatus.dropped || r.statusCode == 404) {
      if (_cache.remove(messageId) != null) unawaited(_saveCache());
    }
  }

  // ---------------------------------------------------------------------------
  // Tracking and actions
  // ---------------------------------------------------------------------------

  /// Records `message.<eventType>` and, for views and clicks, the delivery
  /// log interaction.
  Future<void> trackMessageEvent(String messageId, String eventType, Map<String, dynamic> metadata) async {
    try {
      if (eventType == 'clicked') {
        await _sdk.recordTouch({...?_cache[messageId], '_id': messageId, ...metadata}, 'click');
      }
      unawaited(_sdk.track('message.$eventType', {'messageId': messageId, ...metadata}));
      if (eventType == 'viewed' || eventType == 'clicked') {
        unawaited(_sdk.queue.enqueue('/in-app-messages/${Uri.encodeComponent(messageId)}/interactions', {
          'type': eventType == 'viewed' ? 'opened' : 'clicked',
          'anonymousId': _sdk.anonymousId,
        }));
      }
    } catch (e) {
      _sdk.log('Track message event error: $e');
    }
  }

  /// A button tap. Records the click and runs its action: `close`,
  /// `track_event`, `update_profile`, `link`, or opens [link] when there is no
  /// action. Returns true when the message should close.
  Future<bool> processInAppButtonInteraction(
      String messageId, String link, String text, Map<String, dynamic>? action) async {
    final type = action?['type']?.toString();
    if (type == 'play_game' || type == 'copy_code') return false;
    await trackMessageEvent(messageId, 'clicked', {'buttonText': text, 'buttonLink': link, 'actionType': type});
    switch (type) {
      case null:
      case 'none':
        if (link.isNotEmpty && link != '#') await openLink(link);
        return false;
      case 'close':
        return true;
      case 'track_event':
        await _bridgeAction(messageId, 'track_event', {
          'eventName': action?['eventName'],
          'eventProperties': action?['eventProperties'],
        });
        return false;
      case 'update_profile':
        await _bridgeAction(messageId, 'update_profile', {'profileAttributes': action?['profileAttributes']});
        return false;
      case 'link':
        final target = asString(action?['link']) ?? link;
        if (target.isNotEmpty && target != '#') await openLink(target);
        return false;
    }
    return false;
  }

  /// Opens a link with [linkHandler], else url_launcher (set by the host).
  Future<void> openLink(String link) async {
    final uri = Uri.tryParse(link.trim());
    if (uri == null) return;
    try {
      final handler = linkHandler;
      if (handler != null) await handler(uri);
    } catch (e) {
      _sdk.log('Could not open $link: $e');
    }
  }

  /// A form submit: records `message.form_submitted` and sends the answers.
  Future<void> submitInAppForm(String messageId, Map<String, dynamic> formData, Object? submitAction) async {
    await trackMessageEvent(messageId, 'form_submitted', {'fieldKeys': formData.keys.toList()});
    await _sdk.queue.enqueue('/bridge/capture', {
      'messageId': messageId,
      'formData': formData,
      'submitAction': submitAction,
      'userId': _sdk.userId ?? _sdk.anonymousId,
      'external_id': _sdk.externalId,
    });
  }

  Future<void> _bridgeAction(String messageId, String actionType, Map<String, dynamic> actionData) async {
    await _sdk.queue.enqueue('/bridge/action', {
      'messageId': messageId,
      'actionType': actionType,
      'actionData': actionData,
      'userId': _sdk.userId ?? _sdk.anonymousId,
      'external_id': _sdk.externalId,
    });
  }

  /// Draws the prize for a game block. The server picks it once per message;
  /// repeats return the same result.
  Future<IamGameResult> playInAppGame(String messageId, String? gameType) async {
    final json = await _sdk.api.post('/in-app-messages/${Uri.encodeComponent(messageId)}/play', {
      'anonymousId': _sdk.anonymousId,
      'userId': _sdk.userId ?? _sdk.anonymousId,
      'external_id': _sdk.externalId,
      'gameType': gameType,
    });
    final result = parsePlayResponse(json);
    final cached = _cache[messageId];
    final game = cached == null ? null : asMap(asMap(cached['config'])['game']);
    if (game != null && game.isNotEmpty) {
      game['result'] = result.toJson();
      unawaited(_saveCache());
    }
    if (!result.alreadyPlayed) {
      unawaited(trackMessageEvent(messageId, 'game_played', {
        'gameType': gameType,
        'prizeIndex': result.prizeIndex,
        'prize': result.label,
        'won': result.code != null,
      }));
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // IAM pushes
  // ---------------------------------------------------------------------------

  static bool isIamSyncPushData(Map<String, dynamic>? data) {
    if (data == null) return false;
    final t = (data['tappd_message_type'] ?? '').toString().toLowerCase().trim();
    if (t == 'iam_test' || t == 'iam_sync') return true;
    return isTrue(data['tappd_iam_sync']);
  }

  static String iamIdFromPushData(Map<String, dynamic> data) =>
      (data['iamId'] ?? data['iam_id'] ?? data['iamid'] ?? '').toString();

  /// Call for pushes received in the foreground. For IAM sync/test pushes it
  /// fetches and shows the message (don't show a notification for those).
  Future<bool> handleForegroundPush(Map<String, dynamic> data) async {
    if (!enabled || !isIamSyncPushData(data)) return false;
    final id = iamIdFromPushData(data);
    try {
      await getInAppMessages(forceRefresh: true);
    } catch (_) {}
    if (id.isNotEmpty) await triggerInAppMessageById(id, forceRefresh: false, forceDisplay: true);
    return true;
  }

  /// Call when the person opens a push; shows the linked message if any.
  Future<void> handleNotificationOpen(Map<String, dynamic> data) async {
    if (!enabled) return;
    final id = iamIdFromPushData(data);
    if (!isIamSyncPushData(data) && id.isEmpty) return;
    try {
      await getInAppMessages(forceRefresh: true);
    } catch (_) {}
    if (id.isNotEmpty) await triggerInAppMessageById(id, forceRefresh: false, forceDisplay: true);
  }

  // ---------------------------------------------------------------------------
  // Banners (content placements)
  // ---------------------------------------------------------------------------

  final Map<String, ({List<Map<String, dynamic>> banners, DateTime at})> _bannerCache = {};

  /// Banners for a placement (screen or component name). Cached 5 minutes.
  Future<List<Map<String, dynamic>>> getBanners(String selector, {bool forceRefresh = false}) async {
    final cached = _bannerCache[selector];
    if (!forceRefresh && cached != null && _sdk.now().difference(cached.at) < const Duration(minutes: 5)) {
      return cached.banners;
    }
    final res = await _sdk.api.get('/banners', {
      'selector': selector,
      'userId': _sdk.userId ?? _sdk.anonymousId,
      'externalId': _sdk.externalId,
    });
    final banners = asList(asMap(res['data'])['banners']).map(asMap).toList();
    _bannerCache[selector] = (banners: banners, at: _sdk.now());
    return banners;
  }

  /// Records a banner display; returns the display ID for clicks and dismissals.
  Future<String> trackBannerDisplay(String bannerId, String variantId, String selector) async {
    try {
      final res = await _sdk.api.post('/banners/${Uri.encodeComponent(bannerId)}/display', {
        'variantId': variantId,
        'selector': selector,
        'userId': _sdk.userId ?? _sdk.anonymousId,
        'externalId': _sdk.externalId,
      });
      return asMap(res['data'])['displayId']?.toString() ?? '';
    } catch (e) {
      _sdk.log('Banner display error: $e');
      return '';
    }
  }

  Future<void> trackBannerClick(String bannerId, String displayId) =>
      _sdk.queue.enqueue('/banners/${Uri.encodeComponent(bannerId)}/click', {'displayId': displayId});

  Future<void> trackBannerDismiss(String bannerId, String displayId) =>
      _sdk.queue.enqueue('/banners/${Uri.encodeComponent(bannerId)}/dismiss', {'displayId': displayId});

  /// Releases the queue lock without recording anything (the host calls this
  /// when its message widget goes away on its own).
  @visibleForTesting
  void releaseActive(String messageId) {
    if (_activeMessageId == messageId) _activeMessageId = null;
  }
}
