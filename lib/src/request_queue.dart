import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'api_client.dart';
import 'ids.dart';
import 'storage.dart';

/// A request waiting to be sent. Kept on disk so it survives an app restart.
class QueuedRequest {
  QueuedRequest({
    required this.id,
    required this.path,
    required this.body,
    required this.createdAt,
    this.attempts = 0,
    this.serverFailures = 0,
    this.nextAttemptAt,
  });

  factory QueuedRequest.fromJson(Map<String, dynamic> json) => QueuedRequest(
        id: json['id'] as String,
        path: json['path'] as String,
        body: Map<String, dynamic>.from(json['body'] as Map),
        createdAt: DateTime.parse(json['createdAt'] as String),
        attempts: (json['attempts'] as num?)?.toInt() ?? 0,
        serverFailures: (json['serverFailures'] as num?)?.toInt() ?? 0,
        nextAttemptAt: json['nextAttemptAt'] != null
            ? DateTime.parse(json['nextAttemptAt'] as String)
            : null,
      );

  final String id;
  final String path;
  final Map<String, dynamic> body;
  final DateTime createdAt;
  int attempts;

  /// Retryable answers from the server (5xx, 429…). Network errors don't count:
  /// a phone can be offline for days without losing events.
  int serverFailures;
  DateTime? nextAttemptAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'path': path,
        'body': body,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'attempts': attempts,
        'serverFailures': serverFailures,
        if (nextAttemptAt != null)
          'nextAttemptAt': nextAttemptAt!.toUtc().toIso8601String(),
      };
}

enum DeliveryStatus {
  /// The server accepted it.
  delivered,

  /// Sending failed for a reason that may pass (offline, timeout, 5xx, 429).
  /// It stays in the queue and is retried.
  queued,

  /// The server refused it (4xx) or it expired. It was removed from the queue.
  dropped,
}

class DeliveryResult {
  const DeliveryResult(this.status, {this.response, this.error});

  final DeliveryStatus status;
  final Map<String, dynamic>? response;
  final Object? error;

  bool get isDelivered => status == DeliveryStatus.delivered;

  int? get statusCode {
    final e = error;
    return e is TappdHttpException ? e.statusCode : null;
  }

  @override
  String toString() => 'DeliveryResult($status${error != null ? ', $error' : ''})';
}

typedef RequestSender = Future<Map<String, dynamic>> Function(
    String path, Map<String, dynamic> body);

/// Called once per request when it leaves the queue (delivered or dropped),
/// including requests sent after an app restart.
typedef SettledCallback = void Function(
    QueuedRequest request, DeliveryResult result);

/// Persistent first-in, first-out queue for SDK requests.
///
/// * Requests are sent one at a time, in order, so `identify` always reaches
///   the server before a `register-device` queued after it.
/// * A failure that may pass (no network, timeout, 408, 425, 429, 5xx) keeps
///   the request at the head and retries with exponential backoff
///   (2 s, 4 s, 8 s … up to [maxBackoff]). Network errors are retried until
///   the request expires; server errors up to [maxServerFailures] times.
/// * A 4xx answer drops the request: sending it again would fail the same way.
/// * Requests older than [maxAge] are dropped, and the queue keeps at most
///   [maxSize] requests (oldest dropped first).
class RequestQueue {
  RequestQueue({
    required TappdStorage storage,
    required RequestSender send,
    this.maxSize = 1000,
    this.maxAge = const Duration(days: 7),
    this.maxBackoff = const Duration(minutes: 5),
    this.maxServerFailures = 10,
    this.autoRetry = true,
    this.storageKey = StorageKeys.queue,
    this.onSettled,
    void Function(String message)? log,
    DateTime Function()? clock,
  })  : _storage = storage,
        _send = send,
        _log = log ?? ((_) {}),
        _clock = clock ?? DateTime.now;

  final TappdStorage _storage;
  final RequestSender _send;
  final int maxSize;
  final Duration maxAge;
  final Duration maxBackoff;

  /// A request the server keeps failing (5xx) is dropped after this many
  /// tries, so one bad request can't hold up the queue for days.
  final int maxServerFailures;

  /// Schedule retries with a timer. Off in tests, which call [flush] directly.
  final bool autoRetry;

  /// Where the queue is saved.
  final String storageKey;
  SettledCallback? onSettled;
  final void Function(String message) _log;
  final DateTime Function() _clock;

  final List<QueuedRequest> _items = [];
  final Map<String, Completer<DeliveryResult>> _waiters = {};
  Future<void>? _flushing;
  bool _running = false;
  bool _flushAgain = false;
  Timer? _retryTimer;
  Future<void> _persistChain = Future.value();
  bool _loaded = false;
  bool _disposed = false;

  int get length => _items.length;
  List<QueuedRequest> get pending => List.unmodifiable(_items);

  /// Reads requests left over from the last run. Call once before use.
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final raw = await _storage.getString(storageKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        for (final entry in list) {
          if (entry is Map) {
            try {
              _items.add(
                  QueuedRequest.fromJson(Map<String, dynamic>.from(entry)));
            } catch (_) {
              // Skip a damaged entry rather than lose the whole queue.
            }
          }
        }
      }
    } catch (_) {
      await _storage.remove(storageKey);
    }
  }

  /// Adds a request and starts sending. The returned future completes after
  /// the first attempt: [DeliveryStatus.delivered] with the response,
  /// [DeliveryStatus.queued] if it will be retried, or
  /// [DeliveryStatus.dropped] if the server refused it.
  Future<DeliveryResult> enqueue(String path, Map<String, dynamic> body) {
    final request = QueuedRequest(
      id: generateId('req'),
      path: path,
      body: withoutNulls(body),
      createdAt: _clock(),
    );
    _items.add(request);
    while (_items.length > maxSize) {
      final dropped = _items.removeAt(0);
      _settle(dropped,
          const DeliveryResult(DeliveryStatus.dropped, error: 'queue_full'));
    }
    final completer = Completer<DeliveryResult>();
    _waiters[request.id] = completer;
    _persist();
    flush();
    return completer.future;
  }

  /// Sends what is due. With [force], ignores the backoff wait (use it when
  /// the app returns to the foreground or the network comes back).
  Future<void> flush({bool force = false}) {
    if (force) {
      for (final r in _items) {
        r.nextAttemptAt = null;
      }
    }
    // Only one run at a time. _drain clears _running in the same synchronous
    // step that releases waiters, so a caller woken by its waiter that adds a
    // request always starts (or joins) a live run.
    if (_running) {
      _flushAgain = true;
      return _flushing ?? Future.value();
    }
    _running = true;
    final run = _drain();
    _flushing = run;
    return run.whenComplete(() {
      if (identical(_flushing, run)) _flushing = null;
    });
  }

  Future<void> _drain() async {
    try {
      await _drainLoop();
    } finally {
      // Cleared before any waiter is released below, in the same synchronous
      // step: a caller woken by its waiter then finds no run in progress.
      _running = false;
    }

    // A request added while this run was finishing: send it in a new run.
    if (_flushAgain && _items.isNotEmpty && !_isWaiting() && !_disposed) {
      _flushAgain = false;
      unawaited(flush());
      return;
    }
    _flushAgain = false;

    // Anything still here is waiting for a retry: tell callers it's queued.
    for (final r in _items) {
      final w = _waiters.remove(r.id);
      if (w != null && !w.isCompleted) {
        w.complete(const DeliveryResult(DeliveryStatus.queued));
      }
    }
  }

  Future<void> _drainLoop() async {
    do {
      _flushAgain = false;
      while (_items.isNotEmpty && !_disposed) {
        final head = _items.first;
        final now = _clock();

        if (now.difference(head.createdAt) > maxAge) {
          _items.removeAt(0);
          _persist();
          _settle(head,
              const DeliveryResult(DeliveryStatus.dropped, error: 'expired'));
          continue;
        }

        final due = head.nextAttemptAt;
        if (due != null && due.isAfter(now)) {
          _scheduleRetry(due.difference(now));
          break;
        }

        try {
          final response = await _send(head.path, head.body);
          _items.remove(head);
          _persist();
          _settle(head,
              DeliveryResult(DeliveryStatus.delivered, response: response));
        } on TappdHttpException catch (e) {
          if (e.isRetryable) {
            head.serverFailures += 1;
            if (head.serverFailures < maxServerFailures) {
              _backoff(head, e);
              break;
            }
          }
          _log('Dropped ${head.path} (${e.statusCode}): ${e.serverMessage ?? e.body}');
          _items.remove(head);
          _persist();
          _settle(head, DeliveryResult(DeliveryStatus.dropped, error: e));
        } catch (e) {
          // Network error, timeout or similar: keep it and try later.
          _backoff(head, e);
          break;
        }
      }
    } while (_flushAgain && _items.isNotEmpty && !_isWaiting());
  }

  bool _isWaiting() {
    final due = _items.isEmpty ? null : _items.first.nextAttemptAt;
    return due != null && due.isAfter(_clock());
  }

  void _backoff(QueuedRequest head, Object error) {
    head.attempts += 1;
    final seconds = min(pow(2, head.attempts).toInt(), maxBackoff.inSeconds);
    final delay = Duration(seconds: seconds);
    head.nextAttemptAt = _clock().add(delay);
    _persist();
    _log('Will retry ${head.path} in ${delay.inSeconds}s (attempt ${head.attempts}): $error');
    final w = _waiters.remove(head.id);
    if (w != null && !w.isCompleted) {
      w.complete(DeliveryResult(DeliveryStatus.queued, error: error));
    }
    _scheduleRetry(delay);
  }

  void _scheduleRetry(Duration delay) {
    if (!autoRetry || _disposed) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () => flush());
  }

  void _settle(QueuedRequest request, DeliveryResult result) {
    final w = _waiters.remove(request.id);
    if (w != null && !w.isCompleted) w.complete(result);
    try {
      onSettled?.call(request, result);
    } catch (e) {
      _log('onSettled error: $e');
    }
  }

  void _persist() {
    final snapshot = jsonEncode(_items.map((r) => r.toJson()).toList());
    _persistChain = _persistChain.then((_) async {
      try {
        if (snapshot == '[]') {
          await _storage.remove(storageKey);
        } else {
          await _storage.setString(storageKey, snapshot);
        }
      } catch (e) {
        _log('Could not save the queue: $e');
      }
    });
  }

  /// Waits until pending writes to storage are done (used by tests and reset).
  Future<void> settled() async {
    await (_flushing ?? Future.value());
    await _persistChain;
  }

  /// Removes every queued request (used by reset when asked to).
  Future<void> clear() async {
    for (final r in List.of(_items)) {
      _settle(
          r, const DeliveryResult(DeliveryStatus.dropped, error: 'cleared'));
    }
    _items.clear();
    _persist();
    await _persistChain;
  }

  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
  }
}
