import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

/// A request the fake server received.
class SentRequest {
  SentRequest(this.method, this.path, this.body, this.headers, this.query);
  final String method;
  final String path;
  final Map<String, dynamic> body;
  final Map<String, String> headers;
  final Map<String, String> query;

  @override
  String toString() => '$method $path';
}

typedef Responder = http.Response? Function(SentRequest request);

/// Fake Tappd SDK API. Records every request; answers 200 `{success:true}`
/// unless [offline] is on (throws like a dropped connection) or a responder
/// for the path says otherwise.
class FakeTappdServer {
  FakeTappdServer();

  final List<SentRequest> requests = [];
  final Map<String, Responder> responders = {};
  bool offline = false;
  int _users = 0;

  static const base = 'https://sdk.test/api/v1/sdk';

  late final http.Client client = MockClient((req) async {
    if (offline) throw http.ClientException('Connection refused', req.url);
    final path = req.url.path.replaceFirst('/api/v1/sdk', '');
    Map<String, dynamic> body = {};
    if (req.body.isNotEmpty) {
      body = Map<String, dynamic>.from(jsonDecode(req.body) as Map);
    }
    final sent = SentRequest(
        req.method, path, body, req.headers, req.url.queryParameters);
    requests.add(sent);
    final custom = responders[path]?.call(sent);
    if (custom != null) return custom;
    if (path == '/identify') {
      _users++;
      return _json({
        'success': true,
        'data': {
          'userId': 'usr_server_${body['external_id']}',
          'customerId': 'cust_$_users',
        }
      });
    }
    if (path == '/register-device') {
      return _json({
        'success': true,
        'data': {'deviceId': 'dev_1', 'customerId': 'cust_1', 'status': 'active'}
      });
    }
    return _json({'success': true, 'data': {}});
  });

  static http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body), status,
      headers: {'content-type': 'application/json'});

  static http.Response ok(Object data) => _json({'success': true, 'data': data});

  static http.Response error(int status, String message) =>
      _json({'success': false, 'error': message}, status);

  List<String> get paths => requests.map((r) => r.path).toList();

  List<SentRequest> to(String path) =>
      requests.where((r) => r.path == path).toList();

  List<SentRequest> events(String name) => requests
      .where((r) => r.path == '/track' && r.body['eventName'] == name)
      .toList();

  void clear() => requests.clear();
}

class FakeDeviceInfo implements TappdDeviceInfoProvider {
  FakeDeviceInfo({this.tz = 'Australia/Melbourne'});
  String? tz;

  @override
  Future<TappdDeviceInfo> deviceInfo() async => const TappdDeviceInfo(
        platform: 'android',
        osName: 'Android',
        osVersion: '14',
        deviceModel: 'Pixel 8',
        deviceBrand: 'google',
        deviceName: 'Pixel 8',
      );

  @override
  Future<String?> timezone() async => tz;
}

/// A controllable clock.
class TestClock {
  TestClock([DateTime? start]) : now = start ?? DateTime.utc(2026, 12, 14, 9);
  DateTime now;
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}

Future<TappdSDK> createSdk(
  FakeTappdServer server, {
  TappdStorage? storage,
  TestClock? clock,
  bool autoTrack = true,
  FakeDeviceInfo? device,
  TappdInAppMessageSettings inAppMessages =
      const TappdInAppMessageSettings(enabled: false),
}) async {
  final sdk = await TappdSDK.create(
    TappdConfig(
      appId: 'test-app-id',
      apiUrl: FakeTappdServer.base,
      httpClient: server.client,
      storage: storage ?? MemoryStorage(),
      deviceInfoProvider: device ?? FakeDeviceInfo(),
      observeAppLifecycle: false,
      autoTrack: autoTrack,
      inAppMessages: inAppMessages,
    ),
    clock: clock?.call,
    autoRetry: false,
  );
  await sdk.idle();
  return sdk;
}
