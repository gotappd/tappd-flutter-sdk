## 0.3.0

- Geofencing: `TappdSDK.geofencing` watches the nearest geofences from Tappd through a `TappdGeofenceMonitor` for your location library, fetches again after the device moves or every 12 hours, and reports `geofence.entered`, `geofence.exited` and `geofence.dwelled`. Dwell is timed by the SDK, so it works on iOS too.
- `TappdSDK.handleGeofenceEventInBackground` and `TappdSDK.createForBackground` for crossings delivered to a background isolate. Their queue is kept apart from the app's.
- `getGeofences` and `reportGeofenceEvent` for apps that manage regions themselves.

## 0.2.0

- In-app messages: modal, popup, full screen, banner and notification layouts; pages with swipe; text, image, button, row, spacer, countdown, HTML (web view), form and input blocks; wheel, scratch card and gift box games. Show them with `TappdInAppMessageHost`.
- One message at a time by priority, shown once unless the journey repeats, event triggers, expiry, polling while active, and messages returned by `track()`.
- Views, clicks, dismissals, form answers, button actions and game plays are reported like the React Native SDK.
- In-app message sync pushes from Firebase show their message.
- Banner placements API: `getBanners`, `trackBannerDisplay`, `trackBannerClick`, `trackBannerDismiss`.

## 0.1.0

- First release: identify, track, sessions, screen tracking, offline queue with retries.
- Push: FCM token registration that works alongside an existing firebase_messaging setup, token rotation, open, action button and dismiss reporting.
