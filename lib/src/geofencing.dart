import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'storage.dart';

/// A geofence crossing.
enum TappdGeofenceTrigger {
  enter,
  exit,

  /// Stayed inside for the geofence's [TappdGeofence.dwellSeconds].
  dwell,
}

/// A position on Earth, in degrees.
class TappdLatLng {
  const TappdLatLng(this.latitude, this.longitude);

  final double latitude;
  final double longitude;

  bool get isValid =>
      latitude.isFinite &&
      longitude.isFinite &&
      latitude.abs() <= 90 &&
      longitude.abs() <= 180;

  Map<String, double> toJson() =>
      {'latitude': latitude, 'longitude': longitude};

  static TappdLatLng? fromJson(Object? json) {
    if (json is! Map) return null;
    final la = _num(json['latitude']);
    final lo = _num(json['longitude']);
    if (la == null || lo == null) return null;
    return TappdLatLng(la, lo);
  }

  @override
  String toString() => 'TappdLatLng($latitude, $longitude)';
}

/// A circular area created in Tappd (Audience → Geofences).
class TappdGeofence {
  const TappdGeofence({
    required this.id,
    required this.name,
    required this.latitude,
    required this.longitude,
    required this.radius,
    this.enter = true,
    this.exit = false,
    this.dwell = false,
    this.dwellSeconds = 300,
    this.distanceMeters,
  });

  final String id;
  final String name;
  final double latitude;
  final double longitude;

  /// Metres.
  final double radius;

  /// Which crossings Tappd records for this geofence.
  final bool enter;
  final bool exit;
  final bool dwell;

  /// For [dwell]: how long someone must stay inside.
  final int dwellSeconds;

  /// Distance from the position the list was fetched for, when there was one.
  final double? distanceMeters;

  TappdLatLng get center => TappdLatLng(latitude, longitude);

  factory TappdGeofence.fromJson(Map<String, dynamic> json) {
    final triggers = json['triggers'] is Map
        ? Map<String, dynamic>.from(json['triggers'] as Map)
        : const <String, dynamic>{};
    return TappdGeofence(
      id: json['id'].toString(),
      name: json['name']?.toString() ?? '',
      latitude: _num(json['latitude']) ?? 0,
      longitude: _num(json['longitude']) ?? 0,
      radius: _num(json['radius']) ?? 100,
      enter: triggers['enter'] != false,
      exit: triggers['exit'] == true,
      dwell: triggers['dwell'] == true,
      dwellSeconds: (_num(json['dwellSeconds']) ?? 300).round(),
      distanceMeters: _num(json['distanceMeters']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'latitude': latitude,
        'longitude': longitude,
        'radius': radius,
        'triggers': {'enter': enter, 'exit': exit, 'dwell': dwell},
        'dwellSeconds': dwellSeconds,
        if (distanceMeters != null) 'distanceMeters': distanceMeters,
      };

  @override
  String toString() => 'TappdGeofence($id, $name)';
}

/// The geofences this device should watch, from [TappdSDK.getGeofences].
class TappdGeofenceList {
  const TappdGeofenceList({
    this.geofences = const [],
    this.maxRegions = 20,
    this.resyncAfterMeters,
  });

  /// Nearest first when a position was given. Never more than [maxRegions].
  final List<TappdGeofence> geofences;

  /// How many regions a phone can watch for one app (iOS: 20).
  final int maxRegions;

  /// Fetch again after moving this far from where the list was fetched.
  /// Null when the list was fetched without a position.
  final double? resyncAfterMeters;

  factory TappdGeofenceList.fromJson(Map<String, dynamic> json) {
    final raw = json['geofences'];
    return TappdGeofenceList(
      geofences: raw is List
          ? [
              for (final g in raw)
                if (g is Map && g['id'] != null)
                  TappdGeofence.fromJson(Map<String, dynamic>.from(g)),
            ]
          : const [],
      maxRegions: (_num(json['maxRegions']) ?? 20).round(),
      resyncAfterMeters: _num(json['resyncAfterMeters']),
    );
  }
}

/// Great-circle distance in metres.
double tappdDistanceMeters(TappdLatLng a, TappdLatLng b) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(b.latitude - a.latitude);
  final dLng = rad(b.longitude - a.longitude);
  final h = math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(a.latitude)) *
          math.cos(rad(b.latitude)) *
          math.pow(math.sin(dLng / 2), 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(h)));
}

/// Watches regions on the device, with the location library your app uses
/// (for example `native_geofence`). The SDK decides which regions to watch;
/// the monitor only registers them and reports crossings back with
/// [TappdGeofencing.handleEvent], or [TappdSDK.handleGeofenceEventInBackground]
/// from a background isolate.
abstract class TappdGeofenceMonitor {
  /// Watch exactly [regions], replacing any regions watched before. An empty
  /// list means watch nothing. Watch both entries and exits of every region,
  /// whatever it records: the SDK needs both to know when a new visit starts,
  /// and sends only what the geofence records. Use [TappdGeofence.id] as the
  /// region ID.
  Future<void> setRegions(List<TappdGeofence> regions);

  /// Where the device is now, so the SDK fetches the nearest geofences.
  /// Return null if it isn't known (the SDK then fetches the latest ones).
  Future<TappdLatLng?> currentPosition() async => null;
}

/// Sends one crossing to Tappd. [at] is when it happened.
typedef GeofenceReporter = Future<void> Function(String geofenceId,
    TappdGeofenceTrigger trigger, TappdLatLng? position, DateTime at);

/// Fetches the geofences to watch near [position].
typedef GeofenceFetcher = Future<TappdGeofenceList> Function(
    TappdLatLng? position);

/// Storage key of the geofencing state. Shared by every isolate of the app.
const geofenceStateKey = '_tappd_geofences';

/// Geofencing for this app: which regions to watch, dwell timing, and
/// reporting crossings. Reach it through `TappdSDK.geofencing`.
///
/// ```dart
/// await tappd.geofencing.start(MyNativeGeofenceMonitor());
/// ```
///
/// The SDK keeps the watched regions to the nearest geofences (a phone can
/// watch only about 20), fetches again after the device moves far enough or
/// every [refreshAfter], and works out dwell itself, so the monitor only has
/// to report entries and exits. Dwell is reported when its time is up while
/// the app runs, otherwise at the exit or the next time the SDK runs, with the
/// time it was reached.
class TappdGeofencing {
  TappdGeofencing({
    required TappdStorage storage,
    required GeofenceFetcher fetch,
    required GeofenceReporter report,
    DateTime Function()? clock,
    void Function(String message)? log,
    this.refreshAfter = const Duration(hours: 12),
    this.checkInterval = const Duration(minutes: 1),
  })  : _storage = storage,
        _fetch = fetch,
        _report = report,
        _clock = clock ?? DateTime.now,
        _log = log ?? ((_) {});

  final TappdStorage _storage;
  final GeofenceFetcher _fetch;
  final GeofenceReporter _report;
  final DateTime Function() _clock;
  final void Function(String message) _log;

  /// Fetch the list again after this long, even without moving.
  final Duration refreshAfter;

  /// How often the running app checks for dwells reached and for crossings
  /// recorded by a background isolate.
  final Duration checkInterval;

  TappdGeofenceMonitor? _monitor;
  Timer? _ticker;
  Timer? _dwellTimer;
  bool _foreground = true;
  bool _disposed = false;
  Future<void> _chain = Future.value();
  _GeofenceState _state = _GeofenceState();

  /// True after [start] and before [stop].
  bool get isStarted => _monitor != null;

  /// The regions being watched.
  List<TappdGeofence> get regions => List.unmodifiable(_state.regions);

  /// IDs of geofences the device is inside, as far as the SDK knows.
  Set<String> get insideIds => _state.inside.keys.toSet();

  /// Starts geofencing: fetches the nearest geofences and passes them to
  /// [monitor]. Ask for location permission ("Always", for crossings while the
  /// app is closed) before calling it. Call it on every app start.
  Future<void> start(TappdGeofenceMonitor monitor,
      {TappdLatLng? position}) async {
    _monitor = monitor;
    await _serial(() async {
      await _load();
      await _checkDwell();
    });
    var where = position;
    if (where == null) {
      try {
        where = await monitor.currentPosition();
      } catch (e) {
        _log('Geofencing: no current position ($e)');
      }
    }
    await refresh(position: where);
    _startTicker();
  }

  /// Stops watching all regions and forgets the geofencing state.
  Future<void> stop() async {
    final monitor = _monitor;
    _monitor = null;
    _stopTimers();
    await _serial(() async {
      _state = _GeofenceState();
      await _storage.remove(geofenceStateKey);
    });
    if (monitor != null) {
      try {
        await monitor.setRegions(const []);
      } catch (e) {
        _log('Geofencing: could not clear regions ($e)');
      }
    }
  }

  /// Fetches the geofences again and updates the watched regions. Keeps the
  /// current regions if the fetch fails.
  Future<void> refresh({TappdLatLng? position}) async {
    final where = position != null && position.isValid ? position : null;
    TappdGeofenceList list;
    try {
      list = await _fetch(where);
    } catch (e) {
      _log('Geofencing: fetch failed ($e)');
      return;
    }
    await _serial(() async {
      await _load();
      _state.regions = list.geofences.take(list.maxRegions).toList();
      _state.fetchedAt = where;
      _state.fetchedTime = _clock();
      _state.resyncAfterMeters = list.resyncAfterMeters;
      // Forget being inside geofences no longer watched: no exit will come.
      final ids = _state.regions.map((g) => g.id).toSet();
      _state.inside.removeWhere((id, _) => !ids.contains(id));
      await _save();
    });
    final monitor = _monitor;
    if (monitor != null) {
      try {
        await monitor.setRegions(regions);
      } catch (e) {
        _log('Geofencing: could not set regions ($e)');
      }
    }
    _scheduleDwellTimer();
    _log('Geofencing: watching ${_state.regions.length} geofences');
  }

  /// Tell the SDK where the device is, for example from significant location
  /// changes. Fetches again once the device has moved far enough from where
  /// the list was fetched, or the list is older than [refreshAfter].
  Future<void> updatePosition(TappdLatLng position) async {
    if (!position.isValid) return;
    await _serial(_load);
    if (_needsRefresh(position)) {
      await refresh(position: position);
    }
    await _serial(_checkDwell);
  }

  /// Reports a crossing your monitor detected. Pass the ID of the region,
  /// which is the [TappdGeofence.id]. Entries start dwell timing and exits
  /// end it; the SDK sends only the crossings the geofence records.
  Future<void> handleEvent(String geofenceId, TappdGeofenceTrigger trigger,
      {TappdLatLng? position, DateTime? at}) async {
    final when = at ?? _clock();
    await _serial(() async {
      await _load();
      final g = _state.region(geofenceId);
      final sends = <(TappdGeofenceTrigger, DateTime)>[];
      switch (trigger) {
        case TappdGeofenceTrigger.enter:
          final already = _state.inside[geofenceId];
          // A repeated entry (some phones report one on registration) keeps
          // the original time, so dwell isn't restarted.
          if (already == null) {
            _state.inside[geofenceId] = _Inside(when);
          }
          if (g == null || g.enter) {
            if (already == null) sends.add((trigger, when));
          }
        case TappdGeofenceTrigger.exit:
          final inside = _state.inside.remove(geofenceId);
          if (g != null && g.dwell && inside != null && !inside.dwellReported) {
            final reached = inside.since.add(Duration(seconds: g.dwellSeconds));
            if (!reached.isAfter(when)) {
              sends.add((TappdGeofenceTrigger.dwell, reached));
            }
          }
          // Only leaving counts: some libraries also report "outside" for every
          // region when watching starts.
          if (inside != null && (g == null || g.exit)) {
            sends.add((trigger, when));
          }
        case TappdGeofenceTrigger.dwell:
          // From monitors that detect dwell themselves (Android).
          final inside =
              _state.inside.putIfAbsent(geofenceId, () => _Inside(when));
          if (!inside.dwellReported && (g == null || g.dwell)) {
            inside.dwellReported = true;
            sends.add((trigger, when));
          }
      }
      await _save();
      for (final (t, time) in sends) {
        await _send(geofenceId, t, position, time);
      }
      await _checkDwell();
    });
    _scheduleDwellTimer();
  }

  /// Sends dwells whose time is up. Runs on start, on every crossing and
  /// while the app is in the foreground; call it yourself after work done in
  /// the background if you like.
  Future<void> checkDwell() => _serial(() async {
        await _load();
        await _checkDwell();
      });

  /// The app came to the foreground: catch up on dwells and crossings from
  /// the background, and fetch again if the list is old.
  void onForeground() {
    _foreground = true;
    if (!isStarted) return;
    _startTicker();
    unawaited(() async {
      await checkDwell();
      if (_needsRefresh(null)) {
        TappdLatLng? where;
        try {
          where = await _monitor?.currentPosition();
        } catch (_) {}
        await refresh(position: where ?? _state.fetchedAt);
      }
    }());
  }

  /// The app went to the background: stop the timers. Crossings still reach
  /// the monitor.
  void onBackground() {
    _foreground = false;
    _stopTimers();
  }

  /// Stops the timers. The watched regions stay registered.
  void dispose() {
    _disposed = true;
    _stopTimers();
  }

  // ---------------------------------------------------------------------------

  bool _needsRefresh(TappdLatLng? position) {
    final fetched = _state.fetchedTime;
    if (fetched == null) return true;
    if (_clock().difference(fetched) >= refreshAfter) return true;
    if (position == null) return false;
    final from = _state.fetchedAt;
    if (from == null) return true;
    final resync = _state.resyncAfterMeters;
    if (resync == null) return false;
    return tappdDistanceMeters(from, position) >= resync;
  }

  Future<void> _checkDwell() async {
    final now = _clock();
    final sends = <(String, DateTime)>[];
    _state.inside.removeWhere(
        (_, i) => now.difference(i.since) > const Duration(days: 7));
    _state.inside.forEach((id, inside) {
      final g = _state.region(id);
      if (g == null || !g.dwell || inside.dwellReported) return;
      final reached = inside.since.add(Duration(seconds: g.dwellSeconds));
      if (!reached.isAfter(now)) {
        inside.dwellReported = true;
        sends.add((id, reached));
      }
    });
    if (sends.isEmpty) return;
    await _save();
    for (final (id, at) in sends) {
      await _send(id, TappdGeofenceTrigger.dwell, null, at);
    }
  }

  Future<void> _send(String id, TappdGeofenceTrigger trigger,
      TappdLatLng? position, DateTime at) async {
    try {
      await _report(id, trigger, position, at);
    } catch (e) {
      _log('Geofencing: report failed ($e)');
    }
  }

  void _startTicker() {
    if (_disposed || !_foreground || !isStarted) return;
    _ticker ??= Timer.periodic(checkInterval, (_) => unawaited(checkDwell()));
    _scheduleDwellTimer();
  }

  void _scheduleDwellTimer() {
    _dwellTimer?.cancel();
    _dwellTimer = null;
    if (_disposed || !_foreground || !isStarted) return;
    DateTime? next;
    _state.inside.forEach((id, inside) {
      final g = _state.region(id);
      if (g == null || !g.dwell || inside.dwellReported) return;
      final due = inside.since.add(Duration(seconds: g.dwellSeconds));
      if (next == null || due.isBefore(next!)) next = due;
    });
    final due = next;
    if (due == null) return;
    var wait = due.difference(_clock());
    if (wait.isNegative) wait = Duration.zero;
    _dwellTimer = Timer(wait + const Duration(milliseconds: 50),
        () => unawaited(checkDwell().then((_) => _scheduleDwellTimer())));
  }

  void _stopTimers() {
    _ticker?.cancel();
    _ticker = null;
    _dwellTimer?.cancel();
    _dwellTimer = null;
  }

  /// Runs [task] after the previous one, so crossings are handled in order.
  Future<void> _serial(Future<void> Function() task) {
    final next = _chain.then((_) => task()).catchError((Object e) {
      _log('Geofencing error: $e');
    });
    _chain = next;
    return next;
  }

  Future<void> _load() async {
    // A background isolate may have written since: read from disk.
    final storage = _storage;
    if (storage is ReloadableStorage) {
      try {
        await storage.reload();
      } catch (_) {}
    }
    final raw = await _storage.getString(geofenceStateKey);
    _state = _GeofenceState.parse(raw);
  }

  Future<void> _save() =>
      _storage.setString(geofenceStateKey, jsonEncode(_state.toJson()));
}

class _Inside {
  _Inside(this.since, [this.dwellReported = false]);
  final DateTime since;
  bool dwellReported;
}

class _GeofenceState {
  List<TappdGeofence> regions = [];
  TappdLatLng? fetchedAt;
  DateTime? fetchedTime;
  double? resyncAfterMeters;
  Map<String, _Inside> inside = {};

  TappdGeofence? region(String id) {
    for (final g in regions) {
      if (g.id == id) return g;
    }
    return null;
  }

  static _GeofenceState parse(String? raw) {
    final s = _GeofenceState();
    if (raw == null || raw.isEmpty) return s;
    try {
      final json = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final regions = json['regions'];
      if (regions is List) {
        s.regions = [
          for (final g in regions)
            if (g is Map) TappdGeofence.fromJson(Map<String, dynamic>.from(g)),
        ];
      }
      s.fetchedAt = TappdLatLng.fromJson(json['fetchedAt']);
      final ft = _num(json['fetchedTime']);
      if (ft != null) {
        s.fetchedTime = DateTime.fromMillisecondsSinceEpoch(ft.round());
      }
      s.resyncAfterMeters = _num(json['resyncAfterMeters']);
      final inside = json['inside'];
      if (inside is Map) {
        inside.forEach((id, v) {
          if (v is! Map) return;
          final since = _num(v['since']);
          if (since == null) return;
          s.inside[id.toString()] = _Inside(
              DateTime.fromMillisecondsSinceEpoch(since.round()),
              v['dwellReported'] == true);
        });
      }
    } catch (_) {
      // Damaged state: start over.
    }
    return s;
  }

  Map<String, dynamic> toJson() => {
        'regions': regions.map((g) => g.toJson()).toList(),
        if (fetchedAt != null) 'fetchedAt': fetchedAt!.toJson(),
        if (fetchedTime != null)
          'fetchedTime': fetchedTime!.millisecondsSinceEpoch,
        if (resyncAfterMeters != null) 'resyncAfterMeters': resyncAfterMeters,
        'inside': inside.map((id, i) => MapEntry(id, {
              'since': i.since.millisecondsSinceEpoch,
              if (i.dwellReported) 'dwellReported': true,
            })),
      };
}

double? _num(Object? v) {
  if (v is num) return v.isFinite ? v.toDouble() : null;
  if (v is String) return double.tryParse(v);
  return null;
}
