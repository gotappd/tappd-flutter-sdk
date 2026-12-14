import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tappd_flutter_sdk/src/api_client.dart';
import 'package:tappd_flutter_sdk/src/request_queue.dart';
import 'package:tappd_flutter_sdk/src/storage.dart';

import 'helpers.dart';

void main() {
  late MemoryStorage storage;
  late TestClock clock;
  late List<String> sent;
  late Object? Function(String path)? failWith;

  Future<Map<String, dynamic>> send(
      String path, Map<String, dynamic> body) async {
    final f = failWith?.call(path);
    if (f != null) throw f;
    sent.add(path);
    return {'success': true, 'path': path};
  }

  RequestQueue newQueue({int maxSize = 1000, List<String>? settled}) =>
      RequestQueue(
        storage: storage,
        send: send,
        clock: clock.call,
        autoRetry: false,
        maxSize: maxSize,
        onSettled: (r, res) => settled?.add('${r.path}:${res.status.name}'),
      );

  setUp(() {
    storage = MemoryStorage();
    clock = TestClock();
    sent = [];
    failWith = null;
  });

  test('sends requests in the order they were queued', () async {
    final q = newQueue();
    await q.load();
    final results = await Future.wait([
      q.enqueue('/identify', {'a': 1}),
      q.enqueue('/register-device', {'b': 2}),
      q.enqueue('/track', {'c': 3}),
    ]);
    expect(sent, ['/identify', '/register-device', '/track']);
    expect(results.every((r) => r.isDelivered), isTrue);
    expect(results.first.response?['path'], '/identify');
    expect(q.length, 0);
  });

  test('keeps requests while offline and sends them in order once back',
      () async {
    final q = newQueue();
    await q.load();
    failWith = (_) => http.ClientException('offline');

    final r1 = await q.enqueue('/identify', {});
    final r2 = await q.enqueue('/track', {'eventName': 'stamp.added'});
    expect(r1.status, DeliveryStatus.queued);
    expect(r2.status, DeliveryStatus.queued);
    expect(q.length, 2);
    expect(q.pending.first.attempts, 1);

    // Still in backoff: a normal flush waits.
    failWith = null;
    await q.flush();
    expect(sent, isEmpty);

    // After the backoff the queue drains in order.
    clock.advance(const Duration(seconds: 3));
    await q.flush();
    expect(sent, ['/identify', '/track']);
    expect(q.length, 0);
  });

  test('backoff doubles up to the maximum', () async {
    final q = newQueue();
    await q.load();
    failWith = (_) => http.ClientException('offline');
    await q.enqueue('/track', {});
    final delays = <int>[];
    for (var i = 0; i < 10; i++) {
      final due = q.pending.first.nextAttemptAt!;
      delays.add(due.difference(clock.now).inSeconds);
      clock.now = due;
      await q.flush();
    }
    expect(delays.take(5), [2, 4, 8, 16, 32]);
    expect(delays.last, 300);
    // Network errors never drop the request.
    expect(q.length, 1);
  });

  test('force flush ignores the backoff wait', () async {
    final q = newQueue();
    await q.load();
    failWith = (_) => http.ClientException('offline');
    await q.enqueue('/track', {});
    failWith = null;
    await q.flush(force: true);
    expect(sent, ['/track']);
  });

  test('drops a request the server refuses (4xx) and moves on', () async {
    final settled = <String>[];
    final q = newQueue(settled: settled);
    await q.load();
    failWith = (path) =>
        path == '/register-device' ? TappdHttpException(404, 'not found') : null;
    final register = await q.enqueue('/register-device', {});
    final track = await q.enqueue('/track', {});
    expect(register.status, DeliveryStatus.dropped);
    expect(register.statusCode, 404);
    expect(track.isDelivered, isTrue);
    expect(settled, ['/register-device:dropped', '/track:delivered']);
  });

  test('retries 429 and 5xx, then gives up after maxServerFailures', () async {
    final q = RequestQueue(
      storage: storage,
      send: send,
      clock: clock.call,
      autoRetry: false,
      maxServerFailures: 3,
    );
    await q.load();
    failWith = (_) => TappdHttpException(503, 'down');
    final first = await q.enqueue('/track', {});
    expect(first.status, DeliveryStatus.queued);
    await q.flush(force: true);
    expect(q.length, 1);
    await q.flush(force: true);
    expect(q.length, 0, reason: 'dropped on the third server failure');

    failWith = (_) => TappdHttpException(429, 'slow down');
    expect((await q.enqueue('/track', {})).status, DeliveryStatus.queued);
  });

  test('survives a restart: queued requests are read back from storage',
      () async {
    final q1 = newQueue();
    await q1.load();
    failWith = (_) => http.ClientException('offline');
    await q1.enqueue('/identify', {'external_id': 'm-1'});
    await q1.enqueue('/track', {'eventName': 'a'});
    await q1.settled();
    q1.dispose();

    final saved = jsonDecode(storage.values[StorageKeys.queue]!) as List;
    expect(saved.length, 2);

    failWith = null;
    final settled = <String>[];
    final q2 = newQueue(settled: settled);
    await q2.load();
    expect(q2.length, 2);
    await q2.flush(force: true);
    expect(sent, ['/identify', '/track']);
    expect(settled, ['/identify:delivered', '/track:delivered']);
    await q2.settled();
    expect(storage.values.containsKey(StorageKeys.queue), isFalse);
  });

  test('drops the oldest requests past maxSize', () async {
    final q = newQueue(maxSize: 3);
    await q.load();
    failWith = (_) => http.ClientException('offline');
    for (var i = 0; i < 5; i++) {
      await q.enqueue('/track', {'i': i});
    }
    expect(q.length, 3);
    expect(q.pending.map((r) => r.body['i']), [2, 3, 4]);
  });

  test('drops requests older than maxAge', () async {
    final q = newQueue();
    await q.load();
    failWith = (_) => http.ClientException('offline');
    await q.enqueue('/track', {});
    clock.advance(const Duration(days: 8));
    failWith = null;
    await q.flush(force: true);
    expect(sent, isEmpty);
    expect(q.length, 0);
  });

  test('a damaged stored queue is discarded, not fatal', () async {
    storage.values[StorageKeys.queue] = '{not json';
    final q = newQueue();
    await q.load();
    expect(q.length, 0);
    expect((await q.enqueue('/track', {})).isDelivered, isTrue);
  });

  test('null values are left out of the stored body', () async {
    final q = newQueue();
    await q.load();
    failWith = (_) => http.ClientException('offline');
    await q.enqueue('/track', {'a': 1, 'b': null, 'nested': {'c': null, 'd': 2}});
    expect(q.pending.first.body, {'a': 1, 'nested': {'d': 2}});
  });

  test('regression: back-to-back awaits never hang and are never left unsent',
      () async {
    final q = newQueue();
    await q.load();
    failWith = (_) => http.ClientException('offline');
    for (var i = 0; i < 5; i++) {
      final r = await q
          .enqueue('/track', {'i': i})
          .timeout(const Duration(seconds: 2));
      expect(r.status, DeliveryStatus.queued);
    }
    failWith = null;
    await q.flush(force: true);
    sent.clear();
    for (var i = 0; i < 5; i++) {
      final r = await q
          .enqueue('/track', {'i': i})
          .timeout(const Duration(seconds: 2));
      expect(r.status, DeliveryStatus.delivered,
          reason: 'request $i was added as the previous run ended');
    }
    expect(sent, hasLength(5));
  });
}
