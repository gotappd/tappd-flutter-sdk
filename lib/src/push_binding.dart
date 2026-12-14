import 'dart:async';

import 'push_message.dart';
import 'tappd_sdk.dart';

/// Where push tokens and notification opens come from. The Firebase version
/// is `FirebasePushSource` in `package:tappd_flutter_sdk/firebase.dart`;
/// implement this yourself to use another push library.
abstract class TappdPushSource {
  /// The current token, or null if there isn't one yet.
  Future<String?> getToken();

  /// New tokens after rotation.
  Stream<String> get onTokenRefresh;

  /// Notifications the person tapped while the app was running or in the
  /// background.
  Stream<TappdPushMessage> get onMessageOpenedApp;

  /// The notification that launched the app from a terminated state.
  Future<TappdPushMessage?> getInitialMessage();

  /// Messages received while the app is in the foreground. Used for in-app
  /// message sync pushes. Default: none.
  Stream<TappdPushMessage> get onMessage => const Stream.empty();

  /// `android` or `ios`, or null to let the SDK decide.
  String? get platform => null;
}

/// Connects a [TappdPushSource] to the SDK: registers the token, follows
/// token rotation and reports opens of Tappd pushes.
///
/// It only listens. It never requests permission, shows notifications, sets a
/// background handler or consumes the initial message unless asked to, so it
/// sits next to your own push handling without changing it. In-app message
/// sync pushes received in the foreground fetch and show that message.
class TappdPushBinding {
  TappdPushBinding._(this._sdk, this._source);

  final TappdSDK _sdk;
  final TappdPushSource _source;
  final List<StreamSubscription<Object?>> _subscriptions = [];
  final Set<String> _reportedOpens = {};

  /// Starts listening. With [trackOpens] off, report opens yourself with
  /// [TappdSDK.trackPushOpened]. Leave [readInitialMessage] off if your app
  /// calls `getInitialMessage()` itself (it can be read only once): pass the
  /// message to [handleInitialMessage] instead.
  static Future<TappdPushBinding> attach(
    TappdSDK sdk,
    TappdPushSource source, {
    bool trackOpens = true,
    bool readInitialMessage = false,
    int tokenAttempts = 5,
    Duration tokenRetryDelay = const Duration(seconds: 3),
  }) async {
    final binding = TappdPushBinding._(sdk, source);
    binding._subscriptions.add(source.onTokenRefresh.listen((token) {
      unawaited(sdk.setPushToken(token, platform: source.platform));
    }));
    if (trackOpens) {
      binding._subscriptions
          .add(source.onMessageOpenedApp.listen(binding._reportOpen));
    }
    // In-app message sync and test pushes: fetch and show the message.
    binding._subscriptions.add(source.onMessage.listen((m) {
      unawaited(sdk.inAppMessages.handleForegroundPush(m.data));
    }));
    unawaited(binding._fetchToken(tokenAttempts, tokenRetryDelay));
    if (trackOpens && readInitialMessage) {
      try {
        await binding.handleInitialMessage(await source.getInitialMessage());
      } catch (_) {}
    }
    return binding;
  }

  Future<void> _fetchToken(int attempts, Duration delay) async {
    for (var i = 0; i < attempts; i++) {
      try {
        final token = await _source.getToken();
        if (token != null && token.isNotEmpty) {
          await _sdk.setPushToken(token, platform: _source.platform);
          return;
        }
      } catch (_) {
        // iOS throws until the APNs token arrives; onTokenRefresh covers it too.
      }
      if (i < attempts - 1) await Future<void>.delayed(delay * (i + 1));
    }
  }

  /// Reports the message your app got from `getInitialMessage()`.
  Future<void> handleInitialMessage(TappdPushMessage? message) async {
    if (message != null) await _reportOpen(message);
  }

  Future<void> _reportOpen(TappdPushMessage message) async {
    // The same open can reach us from both getInitialMessage and the stream.
    final key = message.messageId ?? message.deliveryLogId;
    if (key != null && !_reportedOpens.add(key)) return;
    await _sdk.trackPushOpened(message);
    // A push that links an in-app message shows it.
    await _sdk.inAppMessages.handleNotificationOpen(message.data);
  }

  /// Stops listening.
  Future<void> cancel() async {
    for (final s in _subscriptions) {
      await s.cancel();
    }
    _subscriptions.clear();
  }
}
