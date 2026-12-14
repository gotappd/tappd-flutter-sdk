# Tappd SDK for Flutter

Identify customers, track events and sessions, and send push notifications from Tappd to your Flutter app on iOS and Android.

- Works offline: requests wait on the device and are sent in order when the network is back.
- Registers the device's FCM token with Tappd next to your existing `firebase_messaging` setup, without taking over your notification handling.
- Same data model as the Tappd React Native SDK, so events, sessions and customers look the same in Tappd.

In-app messages and banners are not in this version yet. See [Roadmap](#roadmap).

## Requirements

- Flutter 3.22 or later, Dart 3.4 or later
- Android API 21 or later, iOS 12 or later
- For push: Firebase Cloud Messaging set up in your app (`firebase_core` and `firebase_messaging`)

## Install

```yaml
dependencies:
  tappd_flutter_sdk:
    git:
      url: https://github.com/gotappd/tappd-flutter-sdk.git
```

## Start the SDK

Get your App ID in Tappd under **Settings → Developers**, from your Android or iOS app.

```dart
import 'package:flutter/widgets.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await TappdSDK.initialize(const TappdConfig(appId: 'YOUR_APP_ID'));
  runApp(const MyApp());
}
```

`TappdSDK.instance` returns the running SDK anywhere in your app.

## Identify customers

Call `identify` after sign-in, and again when the customer's details change. Use your own stable ID as `externalId` (for example the Firebase Auth uid).

```dart
await TappdSDK.instance.identify(TappdCustomer(
  externalId: user.uid,
  email: user.email,
  name: user.displayName,
  attributes: {'stamps': 7, 'favorite_cafe': 'Brunswick'},
));
```

Events tracked before sign-in are kept under an anonymous ID and merged into the customer when you call `identify`.

On sign-out, call `reset`. The next person who signs in on this device starts with a new anonymous ID:

```dart
await TappdSDK.instance.reset();
```

## Track events

```dart
await TappdSDK.instance.track('stamp.added', {'cafe': 'Brunswick', 'stamps': 8});
```

`track` never throws. It returns a `DeliveryResult`: `delivered`, `queued` (offline, sent later) or `dropped` (refused by the server).

## Screens and sessions

The SDK tracks `app.opened`, `app.foreground` and `app.background`, and starts a new session after 30 minutes without activity (`TappdConfig.sessionTimeout`).

To record time on each screen, add the observer. It sends `screen.viewed` with `screenName` and `duration` (seconds) when the person leaves a screen.

```dart
MaterialApp(navigatorObservers: [TappdNavigatorObserver()]);

// go_router: name your routes so screens have readable names.
GoRouter(observers: [TappdNavigatorObserver()], routes: [...]);
```

Or call `TappdSDK.instance.trackScreen('Rewards')` yourself.

## Push notifications

Tappd sends push through your own Firebase project. Upload its service account JSON (Firebase: **Project settings → Service accounts**) on your app in Tappd under **Settings → Developers**. Tokens from your existing `firebase_messaging` setup work as they are.

```dart
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:tappd_flutter_sdk/firebase.dart';

// After Firebase.initializeApp() and TappdSDK.initialize():
final push = await TappdFirebaseMessaging.attach(TappdSDK.instance);

// If your app reads the launch notification itself, pass it on.
// getInitialMessage() returns the message only once, so Tappd never reads it for you.
final initial = await FirebaseMessaging.instance.getInitialMessage();
await push.handleInitialMessage(initial);
```

`attach` does three things:

1. Registers the current FCM token with Tappd once the customer is identified. Tappd sends push to customers, so a token set before sign-in is registered at `identify`.
2. Registers again when the token rotates (`onTokenRefresh`), when a different customer signs in, and once a day.
3. Reports taps on Tappd notifications (`onMessageOpenedApp`) so opens show in your campaign and journey reports.

It never requests permission, shows a notification, sets `onBackgroundMessage` or listens to `onMessage`. Those stay with your app. Notifications that didn't come from Tappd are ignored.

### Without the helper

```dart
await TappdSDK.instance.setPushToken(token);              // android or ios is detected
await TappdSDK.instance.trackPushOpened(TappdPushMessage(
  messageId: message.messageId,
  data: message.data,
));
```

`TappdPushMessage.isFromTappd` tells you whether a message came from Tappd.

### Action buttons and dismissals

Tappd pushes can carry buttons in `data.tappd_actions` (`message.actions`). If your app shows them, report taps:

```dart
await TappdSDK.instance.trackPushActionTapped(message, 'action_1');
await TappdSDK.instance.trackPushDismissed(message, actionId: 'action_2'); // a "Dismiss" button
```

`trackPushDismissed` without a button records a `push_notification.dismissed` event. FCM doesn't tell an app when a notification is swiped away, so you can only report that if you show notifications yourself and detect it.

## Offline and retries

Every request goes through a queue on the device (shared_preferences):

- Requests are sent one at a time, in order.
- No network, timeouts, 429 and 5xx are retried with backoff: 2 s, 4 s, 8 s, and so on, up to 5 minutes. The queue also flushes when the app returns to the foreground.
- 4xx answers are dropped, because sending again would fail the same way.
- At most 1,000 requests, each kept up to 7 days (`maxQueueSize`, `maxQueueAge`).

Call `TappdSDK.instance.flush()` to send now.

Events sent from the queue get the time Tappd receives them. The original device time is included as `timestamp`.

## Configuration

| Option | Default | |
|---|---|---|
| `appId` | required | Your App ID |
| `apiUrl` | `https://sdk.tappd.io/api/v1/sdk` | Change only for testing |
| `autoTrack` | `true` | App open, foreground and background events |
| `sessionTimeout` | 30 minutes | Inactivity before a new session |
| `debug` | `false` | Log with `debugPrint` |
| `maxQueueSize` | 1,000 | Requests kept offline |
| `maxQueueAge` | 7 days | Oldest queued request kept |
| `httpClient` | `http.Client()` | For proxies, pinning or tests |
| `storage` | shared_preferences | Implement `TappdStorage` to use your own |

## Example app

```bash
cd example
flutter run --dart-define=TAPPD_APP_ID=YOUR_TEST_APP_ID
```

On an Android emulator talking to a local api-sdk, add `--dart-define=TAPPD_API_URL=http://10.0.2.2:3002/api/v1/sdk`. Add `google-services.json` (Android) or `GoogleService-Info.plist` (iOS) to try real push. Without them, the example registers a test token instead.

## Tests

```bash
flutter analyze
flutter test
```

End-to-end against a local or test workspace (never production):

```bash
TAPPD_E2E_APP_ID=YOUR_TEST_APP_ID TAPPD_E2E_API_URL=http://localhost:3002/api/v1/sdk flutter test test/live_api_test.dart
```

## Roadmap

- In-app messages and banners. The React Native renderer is about 4,000 lines of React Native views and a WebView for HTML messages. A Flutter port needs its own widget renderer for the block layout, games and forms. The API calls it uses (`GET /in-app-messages`, `/delivered`, `/interactions`, `/dismiss`, `/play`) can be reused unchanged.
- Unregister a device on sign-out (needs an API endpoint).

## License

MIT
