// In-app message games (wheel, scratch card, gift box): state and helpers with
// no drawing in them. Port of the React Native SDK's iamGames.ts and the
// IamGameProvider in GameBlocks.tsx.
//
// The server draws the prize (POST /in-app-messages/:id/play); the device only
// animates to it. Game state is kept per message id so it survives page changes
// and rebuilds.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'iam_util.dart';

const List<String> iamGameBlockTypes = ['wheel', 'scratch', 'giftbox'];

const String iamGameErrorText = "Couldn't play right now. Please try again.";

class IamGameResult {
  const IamGameResult({
    required this.prizeIndex,
    required this.label,
    this.code,
    this.message,
    this.alreadyPlayed = false,
  });

  final int prizeIndex;
  final String label;
  final String? code;
  final String? message;
  final bool alreadyPlayed;

  static IamGameResult? fromJson(Object? raw) {
    final m = asMap(raw);
    if (m.isEmpty) return null;
    final idx = m['prizeIndex'];
    final prizeIndex = idx is num ? idx.toInt() : int.tryParse('$idx');
    if (prizeIndex == null || prizeIndex < 0 || (idx is num && idx != prizeIndex)) return null;
    String? opt(Object? v) => v == null || v == '' ? null : v.toString();
    return IamGameResult(
      prizeIndex: prizeIndex,
      label: m['label']?.toString() ?? '',
      code: opt(m['code']),
      message: opt(m['message']),
      alreadyPlayed: m['alreadyPlayed'] == true,
    );
  }

  Map<String, dynamic> toJson() =>
      {'prizeIndex': prizeIndex, 'label': label, 'code': code, 'message': message};
}

class IamGamePrize {
  const IamGamePrize(this.label, {this.message, this.win});
  final String label;
  final String? message;

  /// Counts as a win. Unset: a win when the result has a code.
  final bool? win;
}

/// `config.game` as delivered (odds and discount ids stay on the server).
class IamDeliveredGame {
  const IamDeliveredGame({
    required this.prizes,
    this.revealPageIndex,
    this.autoAdvanceMs,
    this.result,
  });

  final List<IamGamePrize> prizes;
  final int? revealPageIndex;
  final int? autoAdvanceMs;
  final IamGameResult? result;

  /// Null when the message has no usable game.
  static IamDeliveredGame? read(Map<String, dynamic> config) {
    final g = asMap(config['game']);
    final prizes = asList(g['prizes'])
        .whereType<Map>()
        .map(asMap)
        .map((p) => IamGamePrize(
              p['label']?.toString() ?? '',
              message: p['message']?.toString(),
              win: p['win'] is bool ? p['win'] as bool : null,
            ))
        .toList();
    if (prizes.isEmpty) return null;
    final rpi = g['revealPageIndex'];
    final ms = g['autoAdvanceMs'];
    return IamDeliveredGame(
      prizes: prizes,
      revealPageIndex: rpi is num && rpi >= 0 && rpi == rpi.toInt() ? rpi.toInt() : null,
      autoAdvanceMs: ms is num && ms >= 0 ? ms.toInt() : null,
      result: IamGameResult.fromJson(g['result']),
    );
  }
}

/// Parses the /play response. Throws when it isn't a success.
IamGameResult parsePlayResponse(Map<String, dynamic> json) {
  if (json['success'] == false) {
    throw StateError((json['message'] ?? json['error'] ?? 'Play failed').toString());
  }
  final result = IamGameResult.fromJson(json['data'] ?? json);
  if (result == null) throw StateError('Play response had no prize');
  return result;
}

class IamGameBlockRef {
  const IamGameBlockRef(this.id, this.type);
  final String id;
  final String type;
}

/// First game block in the message (pages in order, then root blocks; rows searched).
IamGameBlockRef? findFirstGameBlock(Map<String, dynamic> config) {
  IamGameBlockRef? walk(Object? blocks) {
    final sorted = asList(blocks).map(asMap).toList()
      ..sort((a, b) => (spacingPx(a['order']) ?? 0).compareTo(spacingPx(b['order']) ?? 0));
    for (final b in sorted) {
      final type = b['type'];
      if (iamGameBlockTypes.contains(type)) return IamGameBlockRef('${b['id']}', type as String);
      if (type == 'row') {
        for (final cell in asList(asMap(asMap(b['config'])['row'])['cells'])) {
          final hit = walk(cell);
          if (hit != null) return hit;
        }
      }
    }
    return null;
  }

  for (final page in asList(config['pages'])) {
    final hit = walk(asMap(page)['blocks']);
    if (hit != null) return hit;
  }
  return walk(config['blocks']);
}

/// Confetti only celebrates a win.
bool isIamGameWin(IamDeliveredGame? game, IamGameResult? result) {
  if (result == null) return false;
  final prizes = game?.prizes ?? const [];
  final win = result.prizeIndex < prizes.length ? prizes[result.prizeIndex].win : null;
  if (win != null) return win;
  return result.code != null;
}

const List<String> defaultConfettiColors = ['#F43F5E', '#F59E0B', '#10B981', '#3B82F6', '#A855F7'];

/// Linear mix of two hex colors; falls back to [a].
String mixHexColors(String a, String b, double t) {
  final ca = parseColor(a);
  final cb = parseColor(b);
  if (ca == null || cb == null || !a.trim().startsWith('#') || !b.trim().startsWith('#')) return a;
  final k = t.clamp(0.0, 1.0);
  String ch(double x, double y) => ((x + (y - x) * k) * 255).round().toRadixString(16).padLeft(2, '0');
  return '#${ch(ca.r, cb.r)}${ch(ca.g, cb.g)}${ch(ca.b, cb.b)}';
}

final RegExp _tokenRe = RegExp(r'\[\[\s*game\.(prize|code|message)\s*\]\]');

String _escapeHtml(String s) =>
    s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

/// Replaces `[[game.prize]]`, `[[game.code]]` and `[[game.message]]`; blank
/// until there is a result.
String fillGameTokens(String text, IamGameResult? result, {bool html = false}) {
  if (!text.contains('[[')) return text;
  final values = {
    'prize': result?.label ?? '',
    'code': result?.code ?? '',
    'message': result?.message ?? '',
  };
  return text.replaceAllMapped(_tokenRe, (m) {
    final v = values[m.group(1)]!;
    return html ? _escapeHtml(v) : v;
  });
}

// ---------------------------------------------------------------------------
// Wheel geometry. Angles are degrees clockwise from 12 o'clock (the pointer).
// ---------------------------------------------------------------------------

const List<String> defaultWheelColors = ['#111827', '#F3F4F6'];
const int wheelSpinMs = 4500;
const int wheelReducedSpinMs = 600;

class WheelSlice {
  const WheelSlice(this.label, this.fill, this.textColor, this.startAngle, this.sweep);
  final String label;
  final String fill;
  final String textColor;
  final double startAngle;
  final double sweep;
  double get centerAngle => startAngle + sweep / 2;
}

/// Black or white text for a fill, by WCAG luminance (same as the web SDK).
String wheelContrastText(String hex) {
  final m = RegExp(r'^#?([0-9a-f]{6}|[0-9a-f]{3})$', caseSensitive: false).firstMatch(hex.trim());
  if (m == null) return '#111827';
  var h = m.group(1)!;
  if (h.length == 3) h = h.split('').map((c) => '$c$c').join();
  double lin(int i) {
    final c = int.parse(h.substring(i, i + 2), radix: 16) / 255;
    return c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  }

  final lum = 0.2126 * lin(0) + 0.7152 * lin(2) + 0.0722 * lin(4);
  return lum > 0.4 ? '#111827' : '#FFFFFF';
}

List<WheelSlice> wheelSlices(List<String> labels, Map<String, dynamic> cfg) {
  final n = labels.length;
  if (n == 0) return const [];
  final configured = asList(cfg['colors']).map((c) => c?.toString() ?? '').where((c) => c.isNotEmpty).toList();
  final palette = configured.isNotEmpty ? configured : defaultWheelColors;
  final seg = 360 / n;
  final textColor = cfg['textColor']?.toString();
  final auto = textColor == null || textColor.isEmpty || textColor == 'auto';
  return List.generate(n, (i) {
    var fill = palette[i % palette.length];
    if (i == n - 1 && n > 1 && palette.length > 2 && n % palette.length == 1) fill = palette[1];
    return WheelSlice(labels[i], fill, auto ? wheelContrastText(fill) : textColor, i * seg, seg);
  });
}

/// Clockwise rotation that stops slice [index] under the pointer after [turns].
double targetRotation(int index, int count, {int turns = 6, double jitter = 0}) {
  final seg = 360 / count;
  final centre = (index + 0.5) * seg;
  final offset = jitter.clamp(-1.0, 1.0) * seg * 0.35;
  return turns * 360 + (360 - centre) + offset;
}

/// Label text and font size in a 200-unit wheel.
({String text, double fontSize}) fitWheelLabel(String label, int count) {
  final base = count > 8 ? 8.0 : count > 5 ? 9.5 : 11.0;
  const room = 60.0;
  const perChar = 0.6;
  var text = label.trim();
  var fontSize = math.min(base, room / (perChar * math.max(1, text.length)));
  if (fontSize < 6) {
    fontSize = 6;
    final max = (room / (perChar * 6)).floor();
    text = '${text.substring(0, math.min(text.length, max - 1))}…';
  }
  return (text: text, fontSize: (fontSize * 10).round() / 10);
}

// ---------------------------------------------------------------------------
// Scratch grid
// ---------------------------------------------------------------------------

const int scratchCols = 12;
const int scratchRows = 8;

/// Tiles (row * cols + col) whose centre is within [radius] of the segment.
List<int> tilesUnderStroke(double x0, double y0, double x1, double y1, double width, double height,
    double radius, {int cols = scratchCols, int rows = scratchRows}) {
  final tw = width / cols;
  final th = height / rows;
  final out = <int>[];
  final dx = x1 - x0;
  final dy = y1 - y0;
  final len2 = dx * dx + dy * dy;
  final r2 = radius * radius;
  for (var r = 0; r < rows; r++) {
    for (var c = 0; c < cols; c++) {
      final cx = (c + 0.5) * tw;
      final cy = (r + 0.5) * th;
      var t = len2 > 0 ? ((cx - x0) * dx + (cy - y0) * dy) / len2 : 0.0;
      t = t.clamp(0.0, 1.0);
      final px = x0 + t * dx - cx;
      final py = y0 + t * dy - cy;
      if (px * px + py * py <= r2) out.add(r * cols + c);
    }
  }
  return out;
}

double clampNumber(Object? v, double min, double max, double fallback) {
  final n = v is num ? v.toDouble() : (v is String && v.isNotEmpty ? double.tryParse(v) : null);
  if (n == null || !n.isFinite) return fallback;
  return n.clamp(min, max).toDouble();
}

// ---------------------------------------------------------------------------
// State store, keyed by message id
// ---------------------------------------------------------------------------

enum IamGamePhase {
  /// Not played yet.
  idle,

  /// /play request in flight.
  playing,

  /// Prize known, animation still running. Tokens stay blank.
  revealing,

  /// Prize shown. Tokens are filled.
  revealed,
}

@immutable
class IamGameState {
  const IamGameState({
    this.phase = IamGamePhase.idle,
    this.result,
    this.error,
    this.openedIndex,
    this.fromServer = false,
  });

  final IamGamePhase phase;
  final IamGameResult? result;
  final String? error;

  /// Gift box the customer picked.
  final int? openedIndex;

  /// The result came with the message (played before): no animation.
  final bool fromServer;

  IamGameState copyWith({
    IamGamePhase? phase,
    Object? result = _keep,
    Object? error = _keep,
    Object? openedIndex = _keep,
    bool? fromServer,
  }) =>
      IamGameState(
        phase: phase ?? this.phase,
        result: identical(result, _keep) ? this.result : result as IamGameResult?,
        error: identical(error, _keep) ? this.error : error as String?,
        openedIndex: identical(openedIndex, _keep) ? this.openedIndex : openedIndex as int?,
        fromServer: fromServer ?? this.fromServer,
      );

  static IamGameState initial(IamDeliveredGame? game) {
    final r = game?.result;
    return IamGameState(
        phase: r != null ? IamGamePhase.revealed : IamGamePhase.idle, result: r, fromServer: r != null);
  }
}

const Object _keep = Object();

class _GameStore {
  final Map<String, ValueNotifier<IamGameState>> states = {};
  final Map<String, Future<IamGameResult?>> inflight = {};
  final Map<String, VoidCallback> starters = {};
}

final _GameStore _store = _GameStore();

ValueNotifier<IamGameState> _stateFor(String messageId, IamDeliveredGame? game) {
  final existing = _store.states[messageId];
  if (existing == null) {
    return _store.states[messageId] = ValueNotifier(IamGameState.initial(game));
  }
  if (existing.value.phase == IamGamePhase.idle && game?.result != null) {
    // A refreshed message says it was played (e.g. on another device).
    existing.value = IamGameState.initial(game);
  }
  return existing;
}

/// Forget all game state. Tests only.
@visibleForTesting
void resetIamGameStore() {
  _store.states.clear();
  _store.inflight.clear();
  _store.starters.clear();
}

typedef IamPlayGame = Future<IamGameResult> Function(String messageId, String? gameType);
typedef IamGameTrack = void Function(String messageId, String eventType, Map<String, dynamic> metadata);

/// The game for one message. Game blocks and buttons read it with
/// [IamGameScope.of].
class IamGameController extends ChangeNotifier {
  IamGameController({
    required Map<String, dynamic> message,
    required IamPlayGame play,
    required IamGameTrack track,
    required void Function(int pageIndex) navigatePage,
    required int Function() currentPage,
  })  : messageId = '${message['_id']}',
        config = asMap(message['config']),
        _play = play,
        _track = track,
        _navigatePage = navigatePage,
        _currentPage = currentPage {
    game = IamDeliveredGame.read(config);
    final block = game != null ? findFirstGameBlock(config) : null;
    gameBlockId = block?.id;
    gameType = block?.type;
    _notifier = _stateFor(messageId, game);
    _notifier.addListener(notifyListeners);
  }

  final String messageId;
  final Map<String, dynamic> config;
  late final IamDeliveredGame? game;
  late final String? gameBlockId;
  late final String? gameType;
  final IamPlayGame _play;
  final IamGameTrack _track;
  final void Function(int pageIndex) _navigatePage;
  final int Function() _currentPage;
  late final ValueNotifier<IamGameState> _notifier;
  Timer? _advanceTimer;

  IamGameState get state => _notifier.value;

  void _set(IamGameState s) => _notifier.value = s;

  /// Calls /play once (double taps share the request). Null on failure, with
  /// `state.error` set.
  Future<IamGameResult?> requestPlay() {
    final current = state;
    if (current.result != null) return Future.value(current.result);
    final pending = _store.inflight[messageId];
    if (pending != null) return pending;
    _set(current.copyWith(phase: IamGamePhase.playing, error: null));
    final f = () async {
      try {
        final result = await _play(messageId, gameType);
        _set(state.copyWith(phase: IamGamePhase.revealing, result: result, error: null));
        return result;
      } catch (_) {
        _set(state.copyWith(phase: IamGamePhase.idle, result: null, error: iamGameErrorText, openedIndex: null));
        return null;
      } finally {
        unawaited(_store.inflight.remove(messageId));
      }
    }();
    _store.inflight[messageId] = f;
    return f;
  }

  /// The animation finished: fill tokens and, for a live play, move to the
  /// reveal page.
  void finishReveal({bool advance = true}) {
    final s = state;
    if (s.phase == IamGamePhase.revealed || s.result == null) return;
    _set(s.copyWith(phase: IamGamePhase.revealed));
    if (!advance) return;
    final pages = pageCount(config);
    final page = _currentPage();
    var target = game?.revealPageIndex;
    target ??= page + 1 < pages ? page + 1 : null;
    if (target == null || target < 0 || target >= pages || target == page) return;
    _advanceTimer?.cancel();
    final to = target;
    _advanceTimer = Timer(Duration(milliseconds: game?.autoAdvanceMs ?? 1500), () => _navigatePage(to));
  }

  /// The `play_game` button.
  void start() {
    if (state.phase != IamGamePhase.idle) return;
    final starter = _store.starters[messageId];
    if (starter != null) {
      starter();
      return;
    }
    // The game block isn't on screen: draw the prize and reveal it.
    unawaited(requestPlay().then((r) {
      if (r != null) finishReveal();
    }));
  }

  /// The mounted game block registers how `play_game` starts it.
  VoidCallback registerStarter(VoidCallback start) {
    _store.starters[messageId] = start;
    return () {
      if (identical(_store.starters[messageId], start)) _store.starters.remove(messageId);
    };
  }

  void setOpenedIndex(int index) => _set(state.copyWith(openedIndex: index));

  /// Replaces game tokens; blank until the prize is revealed.
  String fill(String text, {bool html = false}) =>
      fillGameTokens(text, state.phase == IamGamePhase.revealed ? state.result : null, html: html);

  void track(String eventType, Map<String, dynamic> metadata) {
    try {
      _track(messageId, eventType, metadata);
    } catch (_) {}
  }

  bool get isWin => isIamGameWin(game, state.result);

  @override
  void dispose() {
    _advanceTimer?.cancel();
    _notifier.removeListener(notifyListeners);
    super.dispose();
  }
}

/// Makes the message's [IamGameController] available to blocks below it.
class IamGameScope extends InheritedNotifier<IamGameController> {
  const IamGameScope({super.key, required IamGameController controller, required super.child})
      : super(notifier: controller);

  static IamGameController? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<IamGameScope>()?.notifier;
}
