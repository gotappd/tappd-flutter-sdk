import 'dart:convert';

import 'storage.dart';

/// Local record of messages the person engaged with, sent with conversions so
/// Tappd can credit the push that led to a purchase. Port of the React Native
/// SDK's attributionStore: last 100 touches, 30 days.
class AttributionStore {
  AttributionStore(this._storage, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final TappdStorage _storage;
  final DateTime Function() _clock;

  static const int maxTouches = 100;
  static const Duration maxAge = Duration(days: 30);

  Future<List<Map<String, dynamic>>> load() async {
    final raw = await _storage.getString(StorageKeys.attributionTouches);
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return [];
      return _prune(list
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList());
    } catch (_) {
      return [];
    }
  }

  List<Map<String, dynamic>> _prune(List<Map<String, dynamic>> touches) {
    final cutoff = _clock().subtract(maxAge);
    final kept = touches.where((t) {
      final ts = DateTime.tryParse(t['timestamp']?.toString() ?? '');
      return ts != null && ts.isAfter(cutoff);
    }).toList()
      ..sort((a, b) =>
          (b['timestamp'] as String).compareTo(a['timestamp'] as String));
    return kept.take(maxTouches).toList();
  }

  /// Records a touch and returns it.
  Future<Map<String, dynamic>> record({
    required String channel,
    required String touchType,
    String? messageId,
    String? deliveryLogId,
    String? journeyId,
    String? enrollmentId,
    String? stepId,
    String? source,
    String? sessionId,
    bool isTest = false,
  }) async {
    final timestamp = _clock().toUtc().toIso8601String();
    final touch = <String, dynamic>{
      'clientTouchId':
          '$channel:${messageId ?? deliveryLogId ?? 'unknown'}:$touchType:$timestamp',
      'channel': channel,
      'touchType': touchType,
      'timestamp': timestamp,
      if (messageId != null) 'messageId': messageId,
      if (deliveryLogId != null) 'deliveryLogId': deliveryLogId,
      if (journeyId != null) 'journeyId': journeyId,
      if (enrollmentId != null) 'enrollmentId': enrollmentId,
      if (stepId != null) 'stepId': stepId,
      if (source != null) 'source': source,
      if (sessionId != null) 'sessionId': sessionId,
      'isTest': isTest,
    };
    final existing = await load();
    existing.removeWhere((t) => t['clientTouchId'] == touch['clientTouchId']);
    existing.insert(0, touch);
    await _storage.setString(
        StorageKeys.attributionTouches, jsonEncode(_prune(existing)));
    return touch;
  }

  Future<void> clear() => _storage.remove(StorageKeys.attributionTouches);
}
