import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tappd_flutter_sdk/src/storage.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

import 'helpers.dart';

const tappdData = {
  'tappd_delivery_log_id': '6760aa000000000000000001',
  'tappd_journey_id': 'j1',
  'tappd_enrollment_id': 'e1',
  'tappd_step_id': 's1',
  'tappd_customer_id': 'c1',
  'tappd_workspace_id': 'w1',
};

class FakePushSource extends TappdPushSource {
  String? token = 'fcm-token-1';
  int getTokenCalls = 0;
  int initialCalls = 0;
  Object? getTokenError;
  TappdPushMessage? initial;
  final refresh = StreamController<String>.broadcast();
  final opened = StreamController<TappdPushMessage>.broadcast();

  @override
  Future<String?> getToken() async {
    getTokenCalls++;
    if (getTokenError != null) {
      final e = getTokenError;
      getTokenError = null;
      throw e!;
    }
    return token;
  }

  @override
  Stream<String> get onTokenRefresh => refresh.stream;

  @override
  Stream<TappdPushMessage> get onMessageOpenedApp => opened.stream;

  @override
  Future<TappdPushMessage?> getInitialMessage() async {
    initialCalls++;
    return initial;
  }
}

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

  group('token registration', () {
    test('waits for identify, then registers after the identify request',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.setPushToken('fcm-token-1');
      await sdk.idle();
      expect(server.to('/register-device'), isEmpty,
          reason: 'Tappd needs a customer before it can store a device');
      expect(storage.values[StorageKeys.pushToken], 'fcm-token-1');

      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.idle();
      final paths = server.paths;
      expect(paths.indexOf('/identify'),
          lessThan(paths.indexOf('/register-device')));
    });

    test('register-device payload', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.idle();
      await sdk.setPushToken('fcm-token-1');
      await sdk.idle();

      final body = server.to('/register-device').single.body;
      expect(body, {
        'userId': 'usr_server_member-123',
        'external_id': 'member-123',
        'anonymousId': sdk.anonymousId,
        'pushToken': 'fcm-token-1',
        'platform': 'android',
        'deviceId': sdk.deviceId,
        'deviceModel': 'Pixel 8',
        'deviceBrand': 'google',
        'deviceName': 'Pixel 8',
        'osName': 'Android',
        'osVersion': '14',
        'metadata': {
          'sdk': 'tappd-flutter-sdk',
          'sdkVersion': sdkVersion,
          'pushProvider': 'fcm',
        },
        'appId': 'test-app-id',
      });
    });

    test('registers again on token rotation, not for the same token', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.setPushToken('fcm-token-1');
      await sdk.idle();
      await sdk.setPushToken('fcm-token-1');
      await sdk.idle();
      expect(server.to('/register-device'), hasLength(1));

      await sdk.setPushToken('fcm-token-2');
      await sdk.idle();
      final regs = server.to('/register-device');
      expect(regs, hasLength(2));
      expect(regs.last.body['pushToken'], 'fcm-token-2');
    });

    test('refreshes the registration once a day', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.setPushToken('fcm-token-1');
      await sdk.idle();
      clock.advance(const Duration(hours: 25));
      await sdk.setPushToken('fcm-token-1');
      await sdk.idle();
      expect(server.to('/register-device'), hasLength(2));
    });

    test('moves the device to the next customer after logout and login',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.identify(const TappdCustomer(externalId: 'member-1'));
      await sdk.setPushToken('fcm-token-1');
      await sdk.idle();
      await sdk.reset();
      await sdk.identify(const TappdCustomer(externalId: 'member-2'));
      await sdk.idle();
      final regs = server.to('/register-device');
      expect(regs.map((r) => r.body['external_id']), ['member-1', 'member-2']);
      expect(regs.last.body['pushToken'], 'fcm-token-1');
    });

    test('a token saved in an earlier run is registered on start', () async {
      final first = await createSdk(server, storage: storage, clock: clock);
      await first.identify(const TappdCustomer(externalId: 'member-123'));
      await first.setPushToken('fcm-token-1');
      await first.idle();
      server.clear();
      clock.advance(const Duration(days: 2));
      final second = await createSdk(server, storage: storage, clock: clock);
      await second.idle();
      expect(server.to('/register-device').single.body['pushToken'],
          'fcm-token-1');
    });

    test('a 404 (customer not found yet) is retried at the next identify',
        () async {
      server.responders['/register-device'] =
          (_) => FakeTappdServer.error(404, 'Customer not found');
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.setPushToken('fcm-token-1');
      await sdk.idle();
      expect(storage.values.containsKey(StorageKeys.pushRegistration), isFalse);

      server.responders.remove('/register-device');
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.idle();
      expect(server.to('/register-device'), hasLength(2));
      expect(storage.values[StorageKeys.pushRegistration], isNotNull);
    });

    test('offline registration is queued and sent when back online', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.idle();
      server.offline = true;
      final r = await sdk.setPushToken('fcm-token-1');
      expect(r?.status, DeliveryStatus.queued);
      server.offline = false;
      await sdk.flush();
      await sdk.idle();
      expect(server.to('/register-device'), hasLength(1));
    });

    test('iOS platform can be set by the push source', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      await sdk.setPushToken('fcm-ios', platform: 'ios');
      await sdk.idle();
      expect(server.to('/register-device').single.body['platform'], 'ios');
    });
  });

  group('push interactions', () {
    test('an open of a Tappd push is reported to /push/interactions',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.trackPushOpened(const TappdPushMessage(
        messageId: '0:1700000000%abc',
        data: tappdData,
        title: 'Your 10th coffee is free',
        body: 'Show this at the counter',
      ));
      await sdk.idle();
      final body = server.to('/push/interactions').single.body;
      expect(body['type'], 'opened');
      expect(body['deliveryLogId'], '6760aa000000000000000001');
      expect(body['journeyId'], 'j1');
      expect(body['enrollmentId'], 'e1');
      expect(body['stepId'], 's1');
      expect(body['customerId'], 'c1');
      expect(body['platform'], 'android');
      expect(body['deviceId'], sdk.deviceId);
      expect(body['anonymousId'], sdk.anonymousId);
      expect(body.containsKey('actionId'), isFalse);
      expect(body['metadata']['title'], 'Your 10th coffee is free');
      expect(body['metadata']['tappd_message_type'], 'push');
    });

    test('the open is kept as an attribution touch for later conversions',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.trackPushOpened(const TappdPushMessage(data: tappdData));
      await sdk.track('order.completed');
      final touches = server.events('order.completed').single.body[
          'attributionTouches'] as List;
      expect(touches.single['channel'], 'push');
      expect(touches.single['deliveryLogId'], '6760aa000000000000000001');
    });

    test('pushes from other senders are ignored', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      server.clear();
      final r = await sdk.trackPushOpened(const TappdPushMessage(
          data: {'type': 'order_ready', 'orderId': '991'}));
      await sdk.idle();
      expect(r, isNull);
      expect(server.requests, isEmpty);
    });

    test('a Tappd push without a delivery log is tracked as an event',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.trackPushOpened(const TappdPushMessage(
          data: {'tappd_message_type': 'push', 'tappd_journey_id': 'j1'}));
      await sdk.idle();
      expect(server.to('/push/interactions'), isEmpty);
      expect(server.events('push_notification.opened').single
          .body['properties']['journeyId'], 'j1');
    });

    test('falls back to an event when the delivery log is not found',
        () async {
      server.responders['/push/interactions'] =
          (_) => FakeTappdServer.error(404, 'Delivery log not found');
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.trackPushOpened(const TappdPushMessage(data: tappdData));
      await sdk.idle();
      expect(server.events('push_notification.opened'), hasLength(1));
    });

    test('action buttons: the tap is reported with its id and type', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final msg = TappdPushMessage(data: {
        ...tappdData,
        'tappd_actions': jsonEncode([
          {'id': 'action_1', 'title': 'Order now', 'action': 'open_url', 'url': 'https://x.test'},
          {'id': 'action_2', 'title': 'Not now', 'action': 'dismiss'},
        ]),
      });
      expect(msg.actions.map((a) => a.id), ['action_1', 'action_2']);

      await sdk.trackPushActionTapped(msg, 'action_1');
      await sdk.trackPushDismissed(msg, actionId: 'action_2');
      await sdk.idle();
      final calls = server.to('/push/interactions');
      expect(calls[0].body['type'], 'clicked');
      expect(calls[0].body['actionId'], 'action_1');
      expect(calls[0].body['actionType'], 'open_url');
      expect(calls[1].body['type'], 'clicked');
      expect(calls[1].body['actionId'], 'action_2');
      expect(calls[1].body['actionType'], 'dismiss');
    });

    test('a dismissal without a button is recorded as an event', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.trackPushDismissed(const TappdPushMessage(data: tappdData));
      await sdk.idle();
      expect(server.to('/push/interactions'), isEmpty);
      expect(server.events('push_notification.dismissed'), hasLength(1));
    });

    test('trackPushOpen accepts a raw RemoteMessage-style map', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.trackPushOpen({
        'messageId': 'm-1',
        'data': tappdData,
        'notification': {'title': 'Hi', 'body': 'There'},
      });
      await sdk.idle();
      expect(server.to('/push/interactions').single.body['metadata']
          ['notificationId'], 'm-1');
    });
  });

  group('TappdPushMessage.fromMap', () {
    test('reads flat data, nested data and JSON-string data', () {
      expect(TappdPushMessage.fromMap({'tappd_journey_id': 'j'}).journeyId, 'j');
      expect(
          TappdPushMessage.fromMap({
            'message_id': 'x',
            'data': {'tappd_journey_id': 'j'}
          }).messageId,
          'x');
      final m = TappdPushMessage.fromMap(
          {'data': jsonEncode({'tappd_delivery_log_id': 'd'})});
      expect(m.deliveryLogId, 'd');
      expect(m.isFromTappd, isTrue);
      expect(TappdPushMessage.fromMap({'data': 'nope'}).isFromTappd, isFalse);
    });

    test('url comes from click_action', () {
      expect(
          const TappdPushMessage(data: {'click_action': 'https://a.test'}).url,
          'https://a.test');
    });
  });

  group('TappdPushBinding', () {
    test('registers the current token and follows rotation', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      await sdk.identify(const TappdCustomer(externalId: 'member-123'));
      final source = FakePushSource();
      final binding = await TappdPushBinding.attach(sdk, source,
          tokenRetryDelay: Duration.zero);
      await pumpEventQueue();
      await sdk.idle();
      expect(server.to('/register-device').single.body['pushToken'],
          'fcm-token-1');

      source.refresh.add('fcm-token-2');
      await pumpEventQueue();
      await sdk.idle();
      expect(server.to('/register-device').last.body['pushToken'],
          'fcm-token-2');
      await binding.cancel();
    });

    test('retries getToken while it throws (iOS before the APNs token)',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final source = FakePushSource()..getTokenError = Exception('apns-token-not-set');
      await TappdPushBinding.attach(sdk, source, tokenRetryDelay: Duration.zero);
      await pumpEventQueue();
      expect(source.getTokenCalls, 2);
      expect(sdk.pushToken, 'fcm-token-1');
    });

    test('reports opens from the stream once, and never reads the initial '
        'message unless asked', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final source = FakePushSource();
      final binding = await TappdPushBinding.attach(sdk, source,
          tokenRetryDelay: Duration.zero);
      expect(source.initialCalls, 0,
          reason: "getInitialMessage can be read once: it's the app's");

      const msg = TappdPushMessage(messageId: 'm-1', data: tappdData);
      source.opened.add(msg);
      await pumpEventQueue();
      await binding.handleInitialMessage(msg);
      await sdk.idle();
      expect(server.to('/push/interactions'), hasLength(1));
    });

    test('readInitialMessage reports the launch notification', () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final source = FakePushSource()
        ..initial = const TappdPushMessage(messageId: 'm-2', data: tappdData);
      await TappdPushBinding.attach(sdk, source,
          readInitialMessage: true, tokenRetryDelay: Duration.zero);
      await sdk.idle();
      expect(source.initialCalls, 1);
      expect(server.to('/push/interactions'), hasLength(1));
    });

    test('other listeners on the same streams still get every event',
        () async {
      final sdk = await createSdk(server, storage: storage, clock: clock);
      final source = FakePushSource();
      final appSeen = <String?>[];
      source.opened.stream.listen((m) => appSeen.add(m.messageId));
      await TappdPushBinding.attach(sdk, source, tokenRetryDelay: Duration.zero);
      source.opened.add(const TappdPushMessage(
          messageId: 'own-1', data: {'type': 'order_ready'}));
      source.opened.add(const TappdPushMessage(messageId: 'm-3', data: tappdData));
      await pumpEventQueue();
      await sdk.idle();
      expect(appSeen, ['own-1', 'm-3']);
      expect(server.to('/push/interactions'), hasLength(1));
    });
  });
}
