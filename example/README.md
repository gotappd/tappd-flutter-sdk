# Tappd Flutter SDK example

Sign in as a member, add a stamp, register a push token and open a second screen, with SDK logs in the console.

```bash
flutter run --dart-define=TAPPD_APP_ID=YOUR_TEST_APP_ID
```

Against a local api-sdk from an Android emulator, add `--dart-define=TAPPD_API_URL=http://10.0.2.2:3002/api/v1/sdk`.

Add `android/app/google-services.json` or `ios/Runner/GoogleService-Info.plist` to try real push. Without Firebase, use **Register a test push token**.
