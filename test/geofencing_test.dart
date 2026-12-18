import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tappd_flutter_sdk/src/geofencing.dart' show geofenceStateKey;
import 'package:tappd_flutter_sdk/src/storage.dart' show StorageKeys;
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

import 'helpers.dart';

class FakeMonitor extends TappdGeofenceMonitor {
  FakeMonitor({this.position});
  TappdLatLng? position;
  final List<List<TappdGeofence>> calls = [];
  List<TappdGeofence> get watching => calls.isEmpty ? const [] : calls.last;

  @override
  Future<void> setRegions(List<TappdGeofence> regions) async {
    calls.add(regions);
  }

  @override
  Future<TappdLatLng?> currentPosition() async => position;
}

Map<String, dynamic> fence(String id,
        {bool enter = true,
        bool exit = false,
        bool dwell = false,
        int dwellSeconds = 300,
        double lat = -37.81,
        double lng = 144.96}) =>
    {
      'id': id,
      'name': 'Store $id',
      'latitude': lat,
      'longitude': lng,
      'radius': 150,
      'triggers': {'enter': enter, 'exit': exit, 'dwell': dwell},
      'dwellSeconds': dwellSeconds,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeTappdServer server;
  late MemoryStorage storage;
  late TestClock clock;
  late List<Map<String, dynamic>> fences;
  double? resync;

  const melbourne = TappdLatLng(-37.8136, 144.9631);

  setUp(() {
    server = FakeTappdServer();
    storage = MemoryStorage();
    clock = TestClock();
    fences = [fence('g1')];
    resync = 5000;
    server.responders['/geofences'] = (r) => r.method == 'GET'
        ? FakeTappdServer.ok({
            'geofences': fences,
            'maxRegions': 20,
            'resyncAfterMeters': resync,
          })
        : null;
  });

  List<SentRequest> reports([String? trigger]) => server
      .to('/geofences/events')
      .where((r) => trigger == null || r.body['trigger'] == trigger)
      .toList();

  Future<TappdSDK> started(FakeMonitor monitor) async {
    final sdk = await createSdk(server, storage: storage, clock: clock);
    await sdk.geofencing.start(monitor);
    return sdk;
  }

  test('getGeofences sends the position and reads the list', () async {
    final sdk = await createSdk(server, storage: storage, clock: clock);
    fences = [fence('g1', exit: true, dwell: true, dwellSeconds: 600)];
    final list = await sdk.getGeofences(position: melbourne);
    final get = server.to('/geofences').single;
    expect(get.query['latitude'], '-37.8136');
    expect(get.query['longitude'], '144.9631');
    expect(list.resyncAfterMeters, 5000);
    final g = list.geofences.single;
    expect(g.id, 'g1');
    expect(g.radius, 150);
    expect(g.exit && g.dwell, isTrue);
    expect(g.dwellSeconds, 600);
    sdk.dispose();
  });

  test('start fetches near the current position and sets the regions',
      () async {
    fences = [fence('g1'), fence('g2', enter: false, dwell: true)];
    final monitor = FakeMonitor(position: melbourne);
    final sdk = await started(monitor);
    expect(server.to('/geofences').single.query['latitude'], '-37.8136');
    expect(monitor.watching.map((g) => g.id), ['g1', 'g2']);
    expect(sdk.geofencing.regions, hasLength(2));
    sdk.dispose();
  });

  test('reports an entry once, for the current customer', () async {
    final sdk = await started(FakeMonitor());
    await sdk.identify(const TappdCustomer(externalId: 'member-1'));
    await sdk.geofencing
        .handleEvent('g1', TappdGeofenceTrigger.enter, position: melbourne);
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.enter);
    await sdk.idle();
    final r = reports().single;
    expect(r.body['geofenceId'], 'g1');
    expect(r.body['trigger'], 'enter');
    expect(r.body['external_id'], 'member-1');
    expect(r.body['anonymousId'], sdk.anonymousId);
    expect(r.body['latitude'], -37.8136);
    expect(r.body['timestamp'], clock.now.toUtc().toIso8601String());
    expect(sdk.geofencing.insideIds, {'g1'});
    sdk.dispose();
  });

  test('sends only the crossings the geofence records', () async {
    fences = [fence('g1')]; // entry only
    final sdk = await started(FakeMonitor());
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.enter);
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.exit);
    await sdk.idle();
    expect(reports().map((r) => r.body['trigger']), ['enter']);
    expect(sdk.geofencing.insideIds, isEmpty);
    sdk.dispose();
  });

  test('an entry-only geofence reports a second visit', () async {
    final sdk = await started(FakeMonitor());
    for (final t in [
      TappdGeofenceTrigger.enter,
      TappdGeofenceTrigger.exit,
      TappdGeofenceTrigger.enter,
    ]) {
      await sdk.geofencing.handleEvent('g1', t);
    }
    await sdk.idle();
    expect(reports().map((r) => r.body['trigger']), ['enter', 'enter']);
    sdk.dispose();
  });

  test('being outside when watching starts is not an exit', () async {
    fences = [fence('g1', enter: false, exit: true)];
    final sdk = await started(FakeMonitor());
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.exit);
    await sdk.idle();
    expect(reports(), isEmpty);
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.enter);
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.exit);
    await sdk.idle();
    expect(reports().map((r) => r.body['trigger']), ['exit']);
    sdk.dispose();
  });

  test('reports dwell once its time is up, with the time it was reached',
      () async {
    fences = [fence('g1', enter: false, dwell: true, dwellSeconds: 300)];
    final sdk = await started(FakeMonitor());
    final entered = clock.now;
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.enter);
    clock.advance(const Duration(seconds: 299));
    await sdk.geofencing.checkDwell();
    expect(reports(), isEmpty);

    clock.advance(const Duration(minutes: 10));
    await sdk.geofencing.checkDwell();
    await sdk.geofencing.checkDwell();
    await sdk.idle();
    final dwell = reports('dwell').single;
    expect(dwell.body['timestamp'],
        entered.add(const Duration(seconds: 300)).toUtc().toIso8601String());
    expect(reports(), hasLength(1)); // no entry: it's off for this geofence
    sdk.dispose();
  });

  test('an exit after the dwell time sends the dwell first', () async {
    fences = [fence('g1', exit: true, dwell: true, dwellSeconds: 120)];
    final sdk = await started(FakeMonitor());
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.enter);
    sdk.geofencing.onBackground(); // no timers: the exit has to catch it
    clock.advance(const Duration(minutes: 5));
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.exit);
    await sdk.idle();
    expect(reports().map((r) => r.body['trigger']), ['enter', 'dwell', 'exit']);
    sdk.dispose();
  });

  test('leaving early cancels the dwell', () async {
    fences = [fence('g1', dwell: true, dwellSeconds: 600)];
    final sdk = await started(FakeMonitor());
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.enter);
    clock.advance(const Duration(minutes: 2));
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.exit);
    clock.advance(const Duration(hours: 1));
    await sdk.geofencing.checkDwell();
    await sdk.idle();
    expect(reports().map((r) => r.body['trigger']), ['enter']);
    sdk.dispose();
  });

  test('a dwell from the monitor (Android) is sent once', () async {
    fences = [fence('g1', dwell: true)];
    final sdk = await started(FakeMonitor());
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.enter);
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.dwell);
    clock.advance(const Duration(hours: 1));
    await sdk.geofencing.checkDwell();
    await sdk.idle();
    expect(reports().map((r) => r.body['trigger']), ['enter', 'dwell']);
    sdk.dispose();
  });

  test('fetches again after moving far enough or when the list is old',
      () async {
    final monitor = FakeMonitor(position: melbourne);
    final sdk = await started(monitor);
    expect(server.to('/geofences'), hasLength(1));

    await sdk.geofencing
        .updatePosition(const TappdLatLng(-37.82, 144.97)); // ~1 km
    expect(server.to('/geofences'), hasLength(1));

    fences = [fence('g9')];
    await sdk.geofencing
        .updatePosition(const TappdLatLng(-37.9, 145.1)); // ~15 km
    expect(server.to('/geofences'), hasLength(2));
    expect(monitor.watching.single.id, 'g9');

    clock.advance(const Duration(hours: 13));
    await sdk.geofencing.updatePosition(const TappdLatLng(-37.9, 145.1));
    expect(server.to('/geofences'), hasLength(3));
    sdk.dispose();
  });

  test('forgets being inside geofences that are no longer watched', () async {
    final sdk = await started(FakeMonitor());
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.enter);
    fences = [fence('g2')];
    await sdk.geofencing.refresh();
    expect(sdk.geofencing.insideIds, isEmpty);
    sdk.dispose();
  });

  test('keeps the regions when a fetch fails', () async {
    final monitor = FakeMonitor();
    final sdk = await started(monitor);
    server.offline = true;
    await sdk.geofencing.refresh();
    expect(sdk.geofencing.regions.single.id, 'g1');
    expect(monitor.calls, hasLength(1));
    sdk.dispose();
  });

  test('stop clears the regions and the state', () async {
    final monitor = FakeMonitor();
    final sdk = await started(monitor);
    await sdk.geofencing.handleEvent('g1', TappdGeofenceTrigger.enter);
    await sdk.geofencing.stop();
    expect(monitor.watching, isEmpty);
    expect(storage.values.containsKey(geofenceStateKey), isFalse);
    expect(sdk.geofencing.isStarted, isFalse);
    sdk.dispose();
  });

  group('background isolate', () {
    TappdConfig config() => TappdConfig(
          appId: 'test-app-id',
          apiUrl: FakeTappdServer.base,
          httpClient: server.client,
          storage: storage,
          deviceInfoProvider: FakeDeviceInfo(),
          observeAppLifecycle: false,
        );

    test('reports for the saved customer without starting a session', () async {
      fences = [fence('g1', dwell: true, dwellSeconds: 60)];
      final sdk = await started(FakeMonitor());
      await sdk.identify(const TappdCustomer(externalId: 'member-7'));
      await sdk.idle();
      server.clear();

      await TappdSDK.handleGeofenceEventInBackground(
          config(), 'g1', TappdGeofenceTrigger.enter,
          clock: clock.call);
      expect(server.paths, ['/geofences/events']);
      expect(reports().single.body['external_id'], 'member-7');

      // The app sees the entry and sends the dwell when it's due.
      clock.advance(const Duration(minutes: 2));
      await sdk.geofencing.checkDwell();
      await sdk.idle();
      expect(reports().map((r) => r.body['trigger']), ['enter', 'dwell']);
      sdk.dispose();
    });

    test('keeps unsent reports in its own queue', () async {
      final sdk = await started(FakeMonitor());
      server.offline = true;
      await TappdSDK.handleGeofenceEventInBackground(
          config(), 'g1', TappdGeofenceTrigger.enter,
          clock: clock.call);
      final queued = jsonDecode(storage.values[StorageKeys.backgroundQueue]!)
          as List<dynamic>;
      expect((queued.single as Map)['path'], '/geofences/events');
      expect(storage.values[StorageKeys.queue] ?? '[]',
          isNot(contains('/geofences/events')));
      sdk.dispose();
    });
  });
}
