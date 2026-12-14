import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tappd_flutter_sdk/src/storage.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

import 'helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeTappdServer server;
  late MemoryStorage storage;
  late TestClock clock;

  setUp(() {
    server = FakeTappdServer();
    storage = MemoryStorage();
    clock = TestClock();
  });

  group('start-up', () {
    test('creates and keeps an anonymous ID and device ID', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      expect(sdk.anonymousId, startsWith('anon_'));
      expect(sdk.deviceId, startsWith('device_'));
      expect(storage.values[StorageKeys.anonymousId], sdk.anonymousId);

      final again = await createSdk(server, storage: storage, clock: clock);
      expect(again.anonymousId, sdk.anonymousId);
      expect(again.deviceId, sdk.deviceId);
    });

    test('starts a session and tracks app.opened with isFirstLaunch', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final start = server.to('/session/start').single;
      expect(start.body['sessionId'], sdk.sessionId);
      expect(start.body['anonymousId'], sdk.anonymousId);
      expect(start.body['platform'], 'android');
      expect(start.body['version'], '14');
      expect(start.body['startedAt'], clock.now.millisecondsSinceEpoch);
      expect(start.body['appId'], 'test-app-id');
      expect(start.headers['X-App-Id'], 'test-app-id');

      expect(server.events('app.opened').single.body['properties'],
          {'isFirstLaunch': true});

      server.clear();
      await createSdk(server, storage: storage, clock: clock);
      expect(server.events('app.opened').single.body['properties'],
          {'isFirstLaunch': false});
    });

    test('rejects an empty App ID', () async {
      expect(
        () => TappdSDK.create(const TappdConfig(appId: ' '),
            autoRetry: false),
        throwsArgumentError,
      );
    });
  });

  group('track', () {
    test('anonymous events carry the anonymous ID as userId', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      clock.advance(const Duration(seconds: 42));
      final result = await sdk.track('menu.viewed', {'cafe': 'Brunswick'});
      expect(result.isDelivered, isTrue);
      final body = server.events('menu.viewed').single.body;
      expect(body['userId'], sdk.anonymousId);
      expect(body['anonymousId'], sdk.anonymousId);
      expect(body.containsKey('external_id'), isFalse);
      expect(body['properties'], {'cafe': 'Brunswick'});
      expect(body['sessionId'], sdk.sessionId);
      expect(body['sessionDuration'], 42);
      expect(body['platform'], 'android');
      expect(body['attributionTouches'], isEmpty);
      expect(body['timestamp'], clock.now.toUtc().toIso8601String());
    });

    test('converts DateTime, enums and nested values to JSON', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.track('order.completed', {
        'at': DateTime.utc(2026, 12, 1, 8),
        'size': AppLifecycleState.paused,
        'items': [
          {'name': 'Flat white', 'qty': 2}
        ],
      });
      expect(server.events('order.completed').single.body['properties'], {
        'at': '2026-12-01T08:00:00.000Z',
        'size': 'paused',
        'items': [
          {'name': 'Flat white', 'qty': 2}
        ],
      });
    });

    test('never throws, even for a bad event name', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final r = await sdk.track('');
      expect(r.status, DeliveryStatus.dropped);
    });

    test('a new session starts after the timeout', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final first = sdk.sessionId;
      clock.advance(const Duration(minutes: 10));
      await sdk.track('a');
      expect(sdk.sessionId, first);
      clock.advance(const Duration(minutes: 31));
      await sdk.track('b');
      expect(sdk.sessionId, isNot(first));
      expect(server.to('/session/start').length, 2);
      expect(server.events('b').single.body['sessionId'], sdk.sessionId);
    });
  });

  group('identify', () {
    test('sends the customer, the anonymous ID to merge, and system attributes',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final anon = sdk.anonymousId;
      final result = await sdk.identify(const TappdCustomer(
        externalId: 'member-123',
        email: 'sam@example.com',
        phone: '+61400000000',
        name: 'Sam Lee',
        city: 'Melbourne',
        attributes: {'stamps': 7, 'favourite_cafe': 'Brunswick'},
      ));
      await sdk.idle();

      expect(result.isDelivered, isTrue);
      final body = server.to('/identify').single.body;
      expect(body['external_id'], 'member-123');
      expect(body['email'], 'sam@example.com');
      expect(body['phone'], '+61400000000');
      expect(body['name'], 'Sam Lee');
      expect(body['anonymousId'], anon);
      expect(body['timezone'], 'Australia/Melbourne');
      expect(body['systemAttributes'], {
        'timezone': 'Australia/Melbourne',
        'city': 'Melbourne',
        'last_device_name': 'Pixel 8',
      });
      expect(body['attributes'], {'stamps': 7, 'favourite_cafe': 'Brunswick'});
      expect(body['appId'], 'test-app-id');
    });

    test('stores the server userId, merges attribution and links the session',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final anon = sdk.anonymousId;
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.idle();

      expect(sdk.externalId, 'member-123');
      expect(sdk.userId, 'usr_server_member-123');
      expect(storage.values[StorageKeys.externalId], 'member-123');
      expect(storage.values[StorageKeys.userId], 'usr_server_member-123');

      final merge = server.to('/attribution/identify-merge').single.body;
      expect(merge['anonymousId'], anon);
      expect(merge['external_id'], 'member-123');
      expect(merge['userId'], 'usr_server_member-123');
      expect(merge['customerId'], 'cust_1');

      final hb = server.to('/session/heartbeat').single.body;
      expect(hb['sessionId'], sdk.sessionId);
      expect(hb['external_id'], 'member-123');
    });

    test('events after identify carry external_id; the anonymous ID stays',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final anon = sdk.anonymousId;
      await sdk.track('before.login');
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.idle();
      await sdk.track('after.login');

      final before = server.events('before.login').single.body;
      final after = server.events('after.login').single.body;
      expect(before['userId'], anon);
      expect(before.containsKey('external_id'), isFalse);
      expect(after['external_id'], 'member-123');
      expect(after['userId'], 'usr_server_member-123');
      expect(after['anonymousId'], anon,
          reason: 'the server merges by anonymousId');
    });

    test('identity survives a restart', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.idle();
      server.clear();

      final restarted = await createSdk(server, storage: storage, clock: clock);
      expect(restarted.externalId, 'member-123');
      expect(restarted.userId, 'usr_server_member-123');
      expect(server.events('app.opened').single.body['external_id'],
          'member-123');
    });

    test('identify while offline is queued and sent first when back online',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      server.offline = true;
      final r = await sdk.identify(const TappdCustomer(externalId: 'm-9'));
      await sdk.track('stamp.added');
      expect(r.status, DeliveryStatus.queued);
      expect(sdk.queuedRequestCount, 2);
      expect(sdk.userId, 'usr_m-9', reason: 'local guess until the server answers');

      server.offline = false;
      server.clear();
      await sdk.flush();
      await sdk.idle();
      expect(server.paths.take(2), ['/identify', '/track']);
      expect(sdk.userId, 'usr_server_m-9');
      expect(sdk.queuedRequestCount, 0);
    });

    test('requires an externalId', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      expect(() => sdk.identify(const TappdCustomer(externalId: '')),
          throwsArgumentError);
    });

    test('setCustomAttributes needs identify first, then reuses externalId',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      expect(() => sdk.setCustomAttributes({'a': 1}), throwsStateError);
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.setCustomAttributes({'tier': 'gold'});
      final last = server.to('/identify').last.body;
      expect(last['external_id'], 'member-123');
      expect(last['attributes'], {'tier': 'gold'});
    });
  });

  group('reset', () {
    test('forgets the customer and starts a new anonymous ID and session',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.idle();
      final oldAnon = sdk.anonymousId;
      final oldSession = sdk.sessionId;

      await sdk.reset();
      await sdk.idle();
      expect(sdk.externalId, isNull);
      expect(sdk.userId, isNull);
      expect(sdk.anonymousId, isNot(oldAnon));
      expect(sdk.sessionId, isNot(oldSession));
      expect(storage.values.containsKey(StorageKeys.externalId), isFalse);

      await sdk.track('after.logout');
      final body = server.events('after.logout').single.body;
      expect(body['userId'], sdk.anonymousId);
      expect(body.containsKey('external_id'), isFalse);
    });
  });

  group('screens and lifecycle', () {
    test('screen.viewed is sent with the duration when leaving a screen',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.trackScreen('Home', {'tab': 'rewards'});
      clock.advance(const Duration(seconds: 12));
      await sdk.trackScreen('Menu');
      await sdk.idle();
      final viewed = server.events('screen.viewed').single.body['properties'];
      expect(viewed, {'tab': 'rewards', 'screenName': 'Home', 'duration': 12});
    });

    test('background ends the screen; foreground within the timeout keeps '
        'the session', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final session = sdk.sessionId;
      await sdk.trackScreen('Rewards');
      clock.advance(const Duration(seconds: 5));
      await sdk.handleLifecycleChange(AppLifecycleState.paused);
      await sdk.idle();
      expect(server.events('app.background'), hasLength(1));
      expect(server.events('screen.viewed').single.body['properties']
          ['duration'], 5);

      clock.advance(const Duration(minutes: 5));
      await sdk.handleLifecycleChange(AppLifecycleState.resumed);
      await sdk.idle();
      expect(sdk.sessionId, session);
      expect(server.to('/session/heartbeat'), hasLength(1));
      expect(server.events('app.foreground'), hasLength(1));
    });

    test('foreground after the timeout starts a new session', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final session = sdk.sessionId;
      await sdk.handleLifecycleChange(AppLifecycleState.paused);
      clock.advance(const Duration(minutes: 45));
      await sdk.handleLifecycleChange(AppLifecycleState.resumed);
      await sdk.idle();
      expect(sdk.sessionId, isNot(session));
      expect(server.to('/session/start'), hasLength(2));
      expect(server.to('/session/heartbeat'), isEmpty);
    });

    test('resumed without a pause first (cold start) does nothing', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      server.clear();
      await sdk.handleLifecycleChange(AppLifecycleState.resumed);
      await sdk.idle();
      expect(server.requests, isEmpty);
    });

    test('foreground sends what was queued while offline', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      server.offline = true;
      await sdk.track('offline.event');
      await sdk.handleLifecycleChange(AppLifecycleState.paused);
      server.offline = false;
      await sdk.handleLifecycleChange(AppLifecycleState.resumed);
      await sdk.idle();
      expect(server.events('offline.event'), hasLength(1));
      expect(sdk.queuedRequestCount, 0);
    });

    test('deep links record the path and UTM tags', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.trackDeepLink(Uri.parse(
          'loyalmate://cafe/42?utm_source=tappd&utm_campaign=winter'));
      expect(server.events('deep_link.opened').single.body['properties'], {
        'url': 'loyalmate://cafe/42?utm_source=tappd&utm_campaign=winter',
        'path': '/42',
        'utm': {'source': 'tappd', 'campaign': 'winter'},
      });
    });
  });
}
