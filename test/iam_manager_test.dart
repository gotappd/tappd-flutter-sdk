import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tappd_flutter_sdk/src/iam/iam_games.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

import 'helpers.dart';
import 'iam_fixtures.dart';

const manual = TappdInAppMessageSettings(autoDisplay: false, polling: false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeTappdServer server;
  late MemoryStorage storage;
  late TestClock clock;
  late List<Map<String, dynamic>> inbox;
  late List<String> shown;

  Future<TappdSDK> sdkWithIam() async {
    final sdk = await createSdk(server, storage: storage, clock: clock, inAppMessages: manual);
    sdk.inAppMessages.setMessageRenderCallback((m) => shown.add(m.id));
    return sdk;
  }

  setUp(() {
    server = FakeTappdServer();
    storage = MemoryStorage();
    clock = TestClock();
    inbox = [];
    shown = [];
    resetIamGameStore();
    server.responders['/in-app-messages'] = (_) => FakeTappdServer.ok({'messages': inbox, 'count': inbox.length});
  });

  test('fetches with the customer identifiers and the App ID header', () async {
    final sdk = await sdkWithIam();
    await sdk.identify(const TappdCustomer(externalId: 'member-1'));
    await sdk.idle();
    await sdk.inAppMessages.getInAppMessages(forceRefresh: true);
    final get = server.to('/in-app-messages').last;
    expect(get.method, 'GET');
    expect(get.query['externalId'], 'member-1');
    expect(get.query['userId'], 'usr_server_member-1');
    expect(get.headers['X-App-Id'], 'test-app-id');
  });

  test('shows the highest-priority message and records view, open and delivery', () async {
    inbox = [
      iamMessage('low', priority: 'low', createdAt: '2026-12-01T00:00:00Z'),
      iamMessage('high', priority: 'high'),
      iamMessage('normal'),
    ];
    final sdk = await sdkWithIam();
    await sdk.inAppMessages.displayPendingMessages(forceRefresh: true);
    await sdk.idle();

    expect(shown, ['high']);
    expect(sdk.inAppMessages.activeMessageId, 'high');
    expect(server.events('message.viewed').single.body['properties'], {'messageId': 'high'});
    final interaction = server.to('/in-app-messages/high/interactions').single.body;
    expect(interaction['type'], 'opened');
    expect(interaction['anonymousId'], sdk.anonymousId);
    expect(server.to('/in-app-messages/high/delivered'), hasLength(1));
  });

  test('one at a time: the next message shows after the first is dismissed', () async {
    inbox = [iamMessage('a', priority: 'high'), iamMessage('b')];
    final sdk = await sdkWithIam();
    await sdk.inAppMessages.displayPendingMessages(forceRefresh: true);
    await sdk.inAppMessages.displayPendingMessages(forceRefresh: true);
    expect(shown, ['a']);

    await sdk.inAppMessages.dismissMessage('a', closeSource: 'close_button');
    await sdk.idle();
    expect(shown, ['a', 'b']);
    expect(server.events('message.dismissed').single.body['properties'],
        {'messageId': 'a', 'closeSource': 'close_button'});
    expect(server.events('message.closed').first.body['properties']['closeSource'], 'dismiss');
    expect(server.to('/in-app-messages/a/dismiss'), hasLength(1));
  });

  test('a message is shown once, even after a restart, unless the journey repeats', () async {
    inbox = [iamMessage('once'), iamMessage('again', recurring: true)];
    final first = await sdkWithIam();
    await first.inAppMessages.displayPendingMessages(forceRefresh: true);
    await first.inAppMessages.dismissMessage('once');
    await first.inAppMessages.dismissMessage('again');
    expect(shown, ['once', 'again']);
    first.dispose();

    shown.clear();
    final second = await sdkWithIam();
    await second.inAppMessages.displayPendingMessages(forceRefresh: true);
    expect(shown, ['again']);
  });

  test('expired messages are skipped', () async {
    inbox = [iamMessage('old', expiresAt: '2026-12-13T00:00:00Z'), iamMessage('fresh')];
    final sdk = await sdkWithIam();
    await sdk.inAppMessages.displayPendingMessages(forceRefresh: true);
    expect(shown, ['fresh']);
  });

  test('an event-triggered message waits for its event', () async {
    inbox = [
      iamMessage('after-order', trigger: {'type': 'event', 'eventName': 'order.completed'}),
    ];
    final sdk = await sdkWithIam();
    await sdk.inAppMessages.displayPendingMessages(forceRefresh: true);
    expect(shown, isEmpty);

    await sdk.track('stamp.added');
    await sdk.idle();
    expect(shown, isEmpty);

    await sdk.track('order.completed');
    await sdk.idle();
    await pumpEventQueue();
    expect(shown, ['after-order']);
  });

  test('messages returned by /track are shown', () async {
    server.responders['/track'] = (req) => req.body['eventName'] == 'cart.viewed'
        ? FakeTappdServer.ok({'inAppMessages': [iamMessage('personal')]})
        : null;
    final sdk = await sdkWithIam();
    await sdk.track('cart.viewed');
    await sdk.idle();
    await pumpEventQueue();
    expect(shown, ['personal']);
  });

  test('without a host nothing is shown or recorded', () async {
    inbox = [iamMessage('a')];
    final sdk = await createSdk(server, storage: storage, clock: clock, inAppMessages: manual);
    await sdk.inAppMessages.displayPendingMessages(forceRefresh: true);
    await sdk.idle();
    expect(server.events('message.viewed'), isEmpty);
    expect(sdk.inAppMessages.activeMessageId, isNull);
  });

  test('falls back to the cache when the fetch fails', () async {
    inbox = [iamMessage('cached', trigger: {'type': 'event', 'eventName': 'never'})];
    final sdk = await sdkWithIam();
    await sdk.inAppMessages.getInAppMessages(forceRefresh: true);
    server.offline = true;
    final list = await sdk.inAppMessages.getInAppMessages(forceRefresh: true);
    expect(list.map((m) => m.id), ['cached']);
  });

  test('repeat fetches within two seconds use the cache', () async {
    final sdk = await sdkWithIam();
    await sdk.inAppMessages.getInAppMessages(forceRefresh: true);
    await sdk.inAppMessages.getInAppMessages();
    expect(server.to('/in-app-messages'), hasLength(1));
    clock.advance(const Duration(seconds: 3));
    await sdk.inAppMessages.getInAppMessages();
    expect(server.to('/in-app-messages'), hasLength(2));
  });

  group('button actions', () {
    test('close asks the host to close; the click is recorded', () async {
      final sdk = await sdkWithIam();
      final close = await sdk.inAppMessages
          .processInAppButtonInteraction('m1', '#', 'No thanks', {'type': 'close'});
      await sdk.idle();
      expect(close, isTrue);
      expect(server.events('message.clicked').single.body['properties'],
          {'messageId': 'm1', 'buttonText': 'No thanks', 'buttonLink': '#', 'actionType': 'close'});
      expect(server.to('/in-app-messages/m1/interactions').single.body['type'], 'clicked');
    });

    test('track_event and update_profile go to the bridge', () async {
      final sdk = await sdkWithIam();
      await sdk.identify(const TappdCustomer(externalId: 'member-1'));
      await sdk.inAppMessages.processInAppButtonInteraction('m1', '#', 'Yes', {
        'type': 'track_event',
        'eventName': 'offer.accepted',
        'eventProperties': {'offer': 'free-coffee'},
      });
      await sdk.inAppMessages.processInAppButtonInteraction('m1', '#', 'Save', {
        'type': 'update_profile',
        'profileAttributes': {'favorite_drink': 'flat white'},
      });
      await sdk.idle();
      final calls = server.to('/bridge/action');
      expect(calls[0].body['actionType'], 'track_event');
      expect(calls[0].body['actionData'], {'eventName': 'offer.accepted', 'eventProperties': {'offer': 'free-coffee'}});
      expect(calls[0].body['external_id'], 'member-1');
      expect(calls[1].body['actionType'], 'update_profile');
    });

    test('links open through the link handler', () async {
      final sdk = await sdkWithIam();
      final opened = <Uri>[];
      sdk.inAppMessages.linkHandler = (uri) async {
        opened.add(uri);
        return true;
      };
      await sdk.inAppMessages.processInAppButtonInteraction('m1', 'https://x.test/a', 'Go', null);
      await sdk.inAppMessages.processInAppButtonInteraction('m1', '#', 'Go', {'type': 'link', 'link': 'loyalmate://rewards'});
      expect(opened.map((u) => '$u'), ['https://x.test/a', 'loyalmate://rewards']);
    });

    test('a click is kept as an attribution touch', () async {
      final sdk = await sdkWithIam();
      await sdk.inAppMessages.processInAppButtonInteraction('m1', '#', 'Go', null);
      await sdk.track('order.completed');
      final touches = server.events('order.completed').single.body['attributionTouches'] as List;
      expect(touches.single['channel'], 'in_app_message');
      expect(touches.single['messageId'], 'm1');
    });
  });

  test('form submit records the field names and sends the answers', () async {
    final sdk = await sdkWithIam();
    await sdk.inAppMessages.submitInAppForm('m1', {'email': 'sam@example.com'}, {'type': 'update_profile'});
    await sdk.idle();
    expect(server.events('message.form_submitted').single.body['properties'],
        {'messageId': 'm1', 'fieldKeys': ['email']});
    final capture = server.to('/bridge/capture').single.body;
    expect(capture['formData'], {'email': 'sam@example.com'});
    expect(capture['submitAction'], {'type': 'update_profile'});
  });

  test('playing a game records the prize and keeps it in the cache', () async {
    inbox = [
      iamMessage('g', config: {
        'game': {
          'prizes': [
            {'label': '10% off'},
            {'label': 'Free coffee'}
          ]
        }
      }, trigger: {'type': 'event', 'eventName': 'never'})
    ];
    server.responders['/in-app-messages/g/play'] = (req) => FakeTappdServer.ok(
        {'prizeIndex': 1, 'label': 'Free coffee', 'code': 'COFFEE1', 'message': null});
    final sdk = await sdkWithIam();
    await sdk.inAppMessages.getInAppMessages(forceRefresh: true);
    final r = await sdk.inAppMessages.playInAppGame('g', 'wheel');
    await sdk.idle();
    expect(r.label, 'Free coffee');
    expect(r.code, 'COFFEE1');
    expect(server.to('/in-app-messages/g/play').single.body['gameType'], 'wheel');
    expect(server.events('message.game_played').single.body['properties'],
        {'messageId': 'g', 'gameType': 'wheel', 'prizeIndex': 1, 'prize': 'Free coffee', 'won': true});
    final cached = sdk.inAppMessages.cachedMessages.single;
    expect(cached.config['game']['result']['code'], 'COFFEE1');
  });

  test('an in-app message sync push fetches and shows that message', () async {
    inbox = [
      iamMessage('pushed', trigger: {'type': 'event', 'eventName': 'never'}),
    ];
    final sdk = await sdkWithIam();
    final handled = await sdk.inAppMessages
        .handleForegroundPush({'tappd_message_type': 'iam_sync', 'iamId': 'pushed'});
    expect(handled, isTrue);
    expect(shown, ['pushed']);
    expect(await sdk.inAppMessages.handleForegroundPush({'type': 'order_ready'}), isFalse);
  });

  test('reset forgets cached messages', () async {
    inbox = [iamMessage('a', trigger: {'type': 'event', 'eventName': 'never'})];
    final sdk = await sdkWithIam();
    await sdk.inAppMessages.getInAppMessages(forceRefresh: true);
    expect(storage.values.containsKey('_tappd_message_cache'), isTrue);
    await sdk.reset();
    expect(sdk.inAppMessages.cachedMessages, isEmpty);
    expect(storage.values.containsKey('_tappd_message_cache'), isFalse);
  });

  test('the cache survives a restart and drops expired messages', () async {
    storage.values['_tappd_message_cache'] = jsonEncode({
      'messages': [
        ['keep', iamMessage('keep', trigger: {'type': 'event', 'eventName': 'never'})],
        ['gone', iamMessage('gone', expiresAt: '2026-01-01T00:00:00Z')],
      ],
      'timestamp': clock.now.millisecondsSinceEpoch,
    });
    final sdk = await sdkWithIam();
    expect(sdk.inAppMessages.cachedMessages.map((m) => m.id), ['keep']);
  });

  test('banners: fetch per placement, cached, and display/click/dismiss', () async {
    server.responders['/banners'] = (req) => FakeTappdServer.ok({
          'banners': [
            {'bannerId': 'b1', 'variantId': 'v1', 'selector': req.query['selector']}
          ]
        });
    server.responders['/banners/b1/display'] = (_) => FakeTappdServer.ok({'displayId': 'd1'});
    final sdk = await sdkWithIam();
    final banners = await sdk.inAppMessages.getBanners('home');
    await sdk.inAppMessages.getBanners('home');
    expect(banners.single['bannerId'], 'b1');
    expect(server.to('/banners'), hasLength(1));
    expect(server.to('/banners').single.query['selector'], 'home');
    final displayId = await sdk.inAppMessages.trackBannerDisplay('b1', 'v1', 'home');
    expect(displayId, 'd1');
    await sdk.inAppMessages.trackBannerClick('b1', displayId);
    await sdk.inAppMessages.trackBannerDismiss('b1', displayId);
    expect(server.to('/banners/b1/click').single.body['displayId'], 'd1');
    expect(server.to('/banners/b1/dismiss'), hasLength(1));
  });
}
