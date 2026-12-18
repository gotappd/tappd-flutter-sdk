# Tappd SDK for Flutter

Identify customers, track events and sessions, and send push notifications from Tappd to your Flutter app on iOS and Android.

- Works offline: requests wait on the device and are sent in order when the network is back.
- Registers the device's FCM token with Tappd next to your existing `firebase_messaging` setup, without taking over your notification handling.
- Shows in-app messages (modals, full screens, banners, toasts, forms and games) designed in Tappd.
- Records geofence entries, exits and dwells for journeys and segments, with the location library you choose.
- Same data model as the Tappd React Native SDK, so events, sessions and customers look the same in Tappd.

## Requirements

- Flutter 3.27 or later, Dart 3.6 or later
- Android API 21 or later, iOS 13 or later. With firebase_messaging 17: Android API 24 and iOS 15.
- For push: Firebase Cloud Messaging set up in your app (`firebase_core` and `firebase_messaging`)

## Install

```bash
flutter pub add tappd_flutter_sdk
```

Full guide: [docs.tappd.io/mobile-sdk/flutter](https://docs.tappd.io/mobile-sdk/flutter).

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

It never requests permission, shows a notification or sets `onBackgroundMessage`. Those stay with your app. It listens to `onMessage` only to show in-app messages sent by Tappd sync pushes; your own `onMessage` listener still gets every message. Notifications that didn't come from Tappd are ignored.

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

## In-app messages

Add the host once, around your navigator. It shows messages from your journeys and campaigns above every screen, one at a time.

```dart
MaterialApp(
  builder: (context, child) => TappdInAppMessageHost(child: child!),
);

// go_router
MaterialApp.router(
  routerConfig: router,
  builder: (context, child) => TappdInAppMessageHost(child: child!),
);
```

The SDK fetches messages at start, after `identify`, on screen changes and every 60 seconds while the person is active. Messages triggered by an event show when you `track` it.

Supported:

- Layouts: modal, popup, full screen, banner (top, bottom, center) and notification toast, with pages, swipe and the close button.
- Blocks: text, image (shapes, borders, links), button, row, spacer, countdown, HTML (in a web view, links open outside), form and input fields.
- Games: spin the wheel, scratch card and gift boxes. The prize comes from Tappd.
- Button actions: close, link, track an event, update the profile, play the game, copy the code.
- The Android back button closes a message before it reaches your navigator.

Links from messages open with url_launcher. To route deep links yourself, pass `onOpenLink`:

```dart
TappdInAppMessageHost(
  onOpenLink: (uri) async {
    if (uri.scheme != 'loyalmate') return false; // let the SDK open web links
    router.go(uri.path);
    return true;
  },
  child: child!,
);
```

Messages use the platform font. Pass `textStyle: TextStyle(fontFamily: 'Inter')` to use your app's font.

### Control when messages show

```dart
const TappdConfig(
  appId: 'YOUR_APP_ID',
  inAppMessages: TappdInAppMessageSettings(
    autoDisplay: false,          // show them yourself
    pollingInterval: Duration(minutes: 2),
  ),
);

await TappdSDK.instance.inAppMessages.displayPendingMessages(forceRefresh: true);
```

To draw messages yourself, call `TappdSDK.instance.inAppMessages.setMessageRenderCallback((message) { ... })` instead of adding the host, and report what happens with `trackMessageEvent`, `processInAppButtonInteraction`, `submitInAppForm` and `dismissMessage`.

### Banner placements

```dart
final banners = await TappdSDK.instance.inAppMessages.getBanners('home');
final displayId = await TappdSDK.instance.inAppMessages
    .trackBannerDisplay(banner['bannerId'], banner['variantId'], 'home');
```

## Geofencing

Create geofences in Tappd (**Audience → Geofences**). When a customer enters, leaves or stays in one, Tappd records `geofence.entered`, `geofence.exited` or `geofence.dwelled` with `geofenceId`, `geofenceName` and the properties you set on the geofence. Use these events to start journeys and build segments.

The SDK picks the geofences to watch, keeps them up to date and sends the crossings. A phone watches only about 20 regions per app, so the SDK watches the nearest ones. It fetches again after the device moves far enough, and at least every 12 hours. It also times dwell, so your location library only reports entries and exits.

Watching regions on the device is done by a location library, through a small `TappdGeofenceMonitor`. This example uses [native_geofence](https://pub.dev/packages/native_geofence). Its crossings arrive in a background isolate, so they go to `TappdSDK.handleGeofenceEventInBackground` with the same config as the app:

```dart
import 'package:native_geofence/native_geofence.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

const tappdConfig = TappdConfig(appId: 'YOUR_APP_ID');

class NativeGeofenceMonitor extends TappdGeofenceMonitor {
  @override
  Future<void> setRegions(List<TappdGeofence> regions) async {
    final manager = NativeGeofenceManager.instance;
    await manager.removeAllGeofences();
    for (final g in regions) {
      await manager.createGeofence(
        Geofence(
          id: g.id,
          location: Location(latitude: g.latitude, longitude: g.longitude),
          radiusMeters: g.radius,
          // Both, for every geofence: the SDK sends only what it records.
          triggers: {GeofenceEvent.enter, GeofenceEvent.exit},
          iosSettings: const IosGeofenceSettings(initialTrigger: true),
          androidSettings:
              AndroidGeofenceSettings(
                  initialTriggers: {GeofenceEvent.enter, GeofenceEvent.exit}),
        ),
        tappdGeofenceTriggered,
      );
    }
  }

  // Optional: with a position, Tappd returns the nearest geofences.
  // For example with geolocator: Geolocator.getLastKnownPosition().
  @override
  Future<TappdLatLng?> currentPosition() async => null;
}

@pragma('vm:entry-point')
Future<void> tappdGeofenceTriggered(GeofenceCallbackParams params) async {
  final trigger = switch (params.event) {
    GeofenceEvent.enter => TappdGeofenceTrigger.enter,
    GeofenceEvent.exit => TappdGeofenceTrigger.exit,
    GeofenceEvent.dwell => TappdGeofenceTrigger.dwell,
  };
  for (final g in params.geofences) {
    await TappdSDK.handleGeofenceEventInBackground(tappdConfig, g.id, trigger,
        at: params.triggeredAt);
  }
}
```

Start it on every app launch, once the customer has given location permission. Crossings while the app is closed need "Always" permission, and the platform setup in the native_geofence README.

```dart
await NativeGeofenceManager.instance.initialize();
await TappdSDK.instance.geofencing.start(NativeGeofenceMonitor());
```

If your app follows the device's location, pass it on with `geofencing.updatePosition(TappdLatLng(lat, lng))`, and the SDK fetches again when it needs to. Call `geofencing.stop()` when the customer turns location off.

Good to know:

* The SDK sends a dwell when its time is up while the app is open. Otherwise it sends the dwell at the exit, or the next time the app opens, with the time the dwell was reached.
* Tappd ignores a repeat of the same crossing within a minute, and applies the cooldown set on the geofence.
* Reports are queued and retried like other events. Reports from the background isolate use their own queue.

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
| `inAppMessages` | on, automatic | `TappdInAppMessageSettings` |

## Example app

```bash
cd example
flutter run --dart-define=TAPPD_APP_ID=YOUR_TEST_APP_ID
```

On an Android emulator talking to a local api-sdk, add `--dart-define=TAPPD_API_URL=http://10.0.2.2:3002/api/v1/sdk`. Debug builds of the example allow plain HTTP for that; release builds don't. Add `google-services.json` (Android) or `GoogleService-Info.plist` (iOS) to try real push. Without them, the example registers a test token instead.

## Tests

```bash
flutter analyze
flutter test
```

End-to-end against a local or test workspace (never production):

```bash
TAPPD_E2E_APP_ID=YOUR_TEST_APP_ID TAPPD_E2E_API_URL=http://localhost:3002/api/v1/sdk flutter test test/live_api_test.dart
```

## Not in this version

- Live Activities and the preference center link from the React Native SDK.
- Unregistering a device on sign-out (needs an API endpoint).

## License

MIT
