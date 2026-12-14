// End-to-end check against a running Tappd SDK API. Skipped unless
// TAPPD_E2E_APP_ID is set. Use a local or test workspace, never production:
//
//   TAPPD_E2E_API_URL=http://localhost:3002/api/v1/sdk \
//   TAPPD_E2E_APP_ID=<test app id> flutter test test/live_api_test.dart
//
// It doesn't start the Flutter test binding, so real HTTP requests go out.
@Tags(['e2e'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

import 'helpers.dart';

void main() {
  final appId = Platform.environment['TAPPD_E2E_APP_ID'];
  final apiUrl = Platform.environment['TAPPD_E2E_API_URL'] ??
      'http://localhost:3002/api/v1/sdk';
  final runId = DateTime.now().millisecondsSinceEpoch.toString();

  test('identify, track and register a device', () async {
    final log = <String>[];
    final sdk = await TappdSDK.create(TappdConfig(
      appId: appId!,
      apiUrl: apiUrl,
      storage: MemoryStorage(),
      deviceInfoProvider: FakeDeviceInfo(tz: 'Australia/Melbourne'),
      observeAppLifecycle: false,
      debug: true,
      logger: log.add,
    ));
    await sdk.idle();

    final externalId = 'flutter-e2e-$runId';
    await sdk.track('flutter_e2e.before_login', {'run': runId});
    final identify = await sdk.identify(TappdCustomer(
      externalId: externalId,
      email: 'flutter-e2e-$runId@example.com',
      name: 'Flutter E2E',
      attributes: {'source': 'flutter-sdk-e2e', 'run': runId},
    ));
    expect(identify.isDelivered, isTrue, reason: '$identify');

    final tracked =
        await sdk.track('flutter_e2e.stamp_added', {'stamps': 3, 'run': runId});
    expect(tracked.isDelivered, isTrue, reason: '$tracked');

    final reg = await sdk.setPushToken('flutter-e2e-token-$runId');
    expect(reg?.isDelivered, isTrue, reason: '$reg');
    expect(reg!.response?['success'], isTrue);

    await sdk.idle();
    final status = await sdk.checkPushSubscription();
    await sdk.idle();
    expect(sdk.queuedRequestCount, equals(0));

    // ignore: avoid_print
    print('E2E externalId=$externalId anonymousId=${sdk.anonymousId} '
        'userId=${sdk.userId} register=${reg.response} '
        'pushStatus=${status.status}/${status.deviceCount}');
    for (final l in log) {
      // ignore: avoid_print
      print(l);
    }
    sdk.dispose();
  }, skip: appId == null ? 'Set TAPPD_E2E_APP_ID to run' : false);
}
