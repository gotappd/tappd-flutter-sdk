import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';

import 'push_binding.dart';
import 'push_message.dart';
import 'tappd_sdk.dart';

/// Converts a Firebase [RemoteMessage] for the SDK.
TappdPushMessage tappdMessageFromRemote(RemoteMessage message) =>
    TappdPushMessage(
      messageId: message.messageId,
      data: Map<String, dynamic>.from(message.data),
      title: message.notification?.title,
      body: message.notification?.body,
    );

/// [TappdPushSource] backed by `firebase_messaging`, using the Firebase app
/// your project already set up. Only listens to Firebase's broadcast streams.
class FirebasePushSource extends TappdPushSource {
  FirebasePushSource([FirebaseMessaging? messaging])
      : _messaging = messaging ?? FirebaseMessaging.instance;

  final FirebaseMessaging _messaging;

  // Tappd sends with FCM registration tokens (firebase-admin `token` target).
  // firebase_messaging 17 marks these as deprecated in favour of FID
  // registration (register/onRegistered), which Tappd doesn't send to yet.
  @override
  // ignore: deprecated_member_use
  Future<String?> getToken() => _messaging.getToken();

  @override
  // ignore: deprecated_member_use
  Stream<String> get onTokenRefresh => _messaging.onTokenRefresh;

  @override
  Stream<TappdPushMessage> get onMessageOpenedApp =>
      FirebaseMessaging.onMessageOpenedApp.map(tappdMessageFromRemote);

  @override
  Stream<TappdPushMessage> get onMessage =>
      FirebaseMessaging.onMessage.map(tappdMessageFromRemote);

  @override
  Future<TappdPushMessage?> getInitialMessage() async {
    final m = await _messaging.getInitialMessage();
    return m == null ? null : tappdMessageFromRemote(m);
  }
}

/// One-line Firebase setup:
///
/// ```dart
/// final push = await TappdFirebaseMessaging.attach(TappdSDK.instance);
/// // Your own getInitialMessage() handling stays as it is; pass the result on:
/// final initial = await FirebaseMessaging.instance.getInitialMessage();
/// await push.handleInitialMessage(initial);
/// ```
class TappdFirebaseMessaging {
  TappdFirebaseMessaging._(this.binding);

  final TappdPushBinding binding;

  /// Registers the FCM token with Tappd, follows `onTokenRefresh` and reports
  /// opens of Tappd pushes from `onMessageOpenedApp`.
  ///
  /// It doesn't request permission, show notifications or set
  /// `onBackgroundMessage`: those stay with your app. It listens to
  /// `onMessage` (a broadcast stream, so your own listener still gets every
  /// message) only to act on Tappd in-app message sync pushes.
  static Future<TappdFirebaseMessaging> attach(
    TappdSDK sdk, {
    FirebaseMessaging? messaging,
    bool trackOpens = true,
    bool readInitialMessage = false,
  }) async {
    final binding = await TappdPushBinding.attach(
      sdk,
      FirebasePushSource(messaging),
      trackOpens: trackOpens,
      readInitialMessage: readInitialMessage,
    );
    return TappdFirebaseMessaging._(binding);
  }

  /// Reports the message your own `getInitialMessage()` call returned.
  Future<void> handleInitialMessage(RemoteMessage? message) =>
      binding.handleInitialMessage(
          message == null ? null : tappdMessageFromRemote(message));

  Future<void> detach() => binding.cancel();
}
