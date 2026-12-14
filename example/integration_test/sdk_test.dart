// Runs on a real device or simulator with the real plugins (storage, device
// info, timezone, web view). HTTP is mocked, so no backend or Firebase is
// needed:
//
//   flutter test integration_test/sdk_test.dart -d <device id>
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';
import 'package:webview_flutter/webview_flutter.dart';

class FakeApi {
  final List<({String method, String path, Map<String, dynamic> body})> requests = [];
  List<Map<String, dynamic>> inbox = [];

  late final http.Client client = MockClient((req) async {
    final path = req.url.path.replaceFirst('/api/v1/sdk', '');
    final body = req.body.isEmpty ? <String, dynamic>{} : Map<String, dynamic>.from(jsonDecode(req.body) as Map);
    requests.add((method: req.method, path: path, body: body));
    Object data = {};
    if (path == '/identify') data = {'userId': 'usr_server_${body['external_id']}', 'customerId': 'c1'};
    if (path == '/in-app-messages') data = {'messages': inbox};
    if (path.endsWith('/play')) data = {'prizeIndex': 1, 'label': 'Free coffee', 'code': 'COFFEE1'};
    return http.Response(jsonEncode({'success': true, 'data': data}), 200,
        headers: {'content-type': 'application/json'});
  });

  List<Map<String, dynamic>> to(String path) =>
      requests.where((r) => r.path == path).map((r) => r.body).toList();
}

Future<TappdSDK> startSdk(FakeApi api) => TappdSDK.create(TappdConfig(
      appId: 'integration-test-app',
      apiUrl: 'https://sdk.test/api/v1/sdk',
      httpClient: api.client,
      inAppMessages: const TappdInAppMessageSettings(autoDisplay: false, polling: false),
    ));

Map<String, dynamic> block(String id, String type, int order, Map<String, dynamic> cfg) =>
    {'id': id, 'type': type, 'order': order, 'config': {type: cfg}};

Map<String, dynamic> message(String id, List<Map<String, dynamic>> blocks, {Map<String, dynamic> extra = const {}}) => {
      '_id': id,
      'triggerConfig': {'type': 'immediate'},
      'config': {
        'messageType': 'modal',
        'pages': [
          {'id': 'p1', 'blocks': blocks}
        ],
        ...extra,
      },
    };

/// Pumps frames for [d] of real time (web views and plugins answer in real time).
Future<void> pumpFor(WidgetTester tester, Duration d) async {
  final end = DateTime.now().add(d);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Start every test from a fresh install: no IDs, queue or shown messages.
  setUp(() async => (await SharedPreferences.getInstance()).clear());

  testWidgets('device info, timezone, storage, identify and push registration', (tester) async {
    final expected = Platform.isIOS ? 'ios' : 'android';
    final info = await PlatformDeviceInfoProvider().deviceInfo();
    expect(info.platform, expected);
    expect(info.osVersion, isNotEmpty);
    expect(info.deviceModel, isNotEmpty);
    final tz = await PlatformDeviceInfoProvider().timezone();
    expect(tz, isNotNull);
    debugPrint('Device: ${info.osName} ${info.osVersion} ${info.deviceModel}, timezone $tz');

    final api = FakeApi();
    final first = await startSdk(api);
    final anon = first.anonymousId;
    await first.identify(const TappdCustomer(externalId: 'it-member', email: 'it@example.com'));
    await first.track('it.event', {'n': 1});
    await first.setPushToken('it-push-token');
    await first.flush();
    first.dispose();

    final reg = api.to('/register-device').single;
    expect(reg['platform'], expected);
    expect(reg['pushToken'], 'it-push-token');
    expect(reg['osVersion'], info.osVersion);
    expect(api.to('/identify').single['systemAttributes']['timezone'], tz);
    expect(api.requests.where((r) => r.path == '/track' && r.body['eventName'] == 'it.event'), hasLength(1));

    // The anonymous ID and customer survive a restart (shared_preferences).
    final second = await startSdk(FakeApi());
    expect(second.anonymousId, anon);
    expect(second.externalId, 'it-member');
    await second.reset();
    second.dispose();
  });

  testWidgets('in-app messages: modal, HTML in a web view, close, wheel game', (tester) async {
    final api = FakeApi();
    final sdk = await startSdk(api);
    await sdk.identify(const TappdCustomer(externalId: 'it-member'));
    await tester.pumpWidget(WidgetsApp(
      color: const Color(0xFF5A822B),
      builder: (context, child) => TappdInAppMessageHost(sdk: sdk, onOpenLink: (_) async => true, child: child!),
      home: const Center(child: Text('App home')),
      pageRouteBuilder: <T>(RouteSettings s, WidgetBuilder b) =>
          PageRouteBuilder<T>(settings: s, pageBuilder: (c, _, _) => b(c)),
    ));

    api.inbox = [
      message('html-1', [
        block('t', 'text', 0, {'content': 'Integration modal'}),
        block('h', 'html', 1, {
          'content': '<div id="box" style="height:320px;background:#5a822b;color:#fff">waiting</div>'
              '<script>document.getElementById("box").textContent="js-ran";</script>'
        }),
        block('b', 'button', 2, {'text': 'Close it', 'action': {'type': 'close'}}),
      ]),
    ];
    await sdk.inAppMessages.displayPendingMessages(forceRefresh: true);
    await pumpFor(tester, const Duration(seconds: 2));
    expect(find.text('Integration modal'), findsOneWidget);

    // The script ran and reported the content height: the web view grows from
    // 40. A cold web view can take several seconds to start, so wait for it.
    final web = find.byType(WebViewWidget);
    expect(web, findsOneWidget);
    var height = tester.getSize(web).height;
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (height <= 300 && DateTime.now().isBefore(deadline)) {
      await pumpFor(tester, const Duration(milliseconds: 500));
      height = tester.getSize(web).height;
    }
    debugPrint('HTML block height: $height');
    expect(height, greaterThan(300));

    await tester.tap(find.text('Close it'));
    await pumpFor(tester, const Duration(seconds: 2));
    expect(find.text('Integration modal'), findsNothing);
    expect(api.requests.where((r) => r.path == '/in-app-messages/html-1/dismiss'), hasLength(1));

    api.inbox = [
      message('game-1', [
        block('w', 'wheel', 0, {}),
        block('r', 'text', 1, {'content': 'You won: [[game.prize]]'}),
        block('s', 'button', 2, {'text': 'Spin', 'action': {'type': 'play_game'}}),
      ], extra: {
        'game': {
          'prizes': [
            {'label': '5% off'},
            {'label': 'Free coffee'}
          ]
        }
      }),
    ];
    await sdk.inAppMessages.displayPendingMessages(forceRefresh: true);
    await pumpFor(tester, const Duration(seconds: 2));
    await tester.tap(find.text('Spin'));
    await pumpFor(tester, const Duration(seconds: 7));
    expect(find.text('You won: Free coffee'), findsOneWidget);
    expect(api.requests.where((r) => r.path == '/in-app-messages/game-1/play'), hasLength(1));

    await sdk.reset();
    sdk.dispose();
  });
}
