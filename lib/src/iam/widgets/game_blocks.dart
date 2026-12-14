// In-app message game blocks: prize wheel, scratch card and gift boxes.
// Port of the React Native SDK's renderers/GameBlocks.tsx.
//
// The server draws the prize (IamGameController.requestPlay calls /play); the
// blocks only animate to it, then call finishReveal(). Widgets only: no
// material import, so the SDK works on Flutter versions before and after the
// material_ui split.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../iam_games.dart';
import '../iam_util.dart';

/// The wheel, scratch card or gift box widget for a block, or an empty box
/// for any other block type.
Widget buildIamGameBlock(Map<String, dynamic> block) {
  switch (block['type']) {
    case 'wheel':
      return IamWheelBlock(block: block);
    case 'scratch':
      return IamScratchBlock(block: block);
    case 'giftbox':
      return IamGiftBoxBlock(block: block);
    default:
      return const SizedBox.shrink();
  }
}

/// Copies a prize code to the clipboard. True when it was copied.
Future<bool> copyGameCode(String code) async {
  if (code.isEmpty) return false;
  try {
    await Clipboard.setData(ClipboardData(text: code));
    return true;
  } catch (_) {
    return false;
  }
}

// ---------------------------------------------------------------------------
// Shared bits
// ---------------------------------------------------------------------------

const Color _errorColor = Color(0xFFDC2626);
const Color _ink = Color(0xFF111827);
const Color _muted = Color(0xFF4B5563);

Map<String, dynamic> _blockConfig(Map<String, dynamic> block, String type) =>
    asMap(asMap(block['config'])[type]);

bool _hasNum(Object? v) {
  if (v == null || v == '') return false;
  if (v is num) return v.isFinite;
  return v is String && (double.tryParse(v)?.isFinite ?? false);
}

String _nonEmpty(Object? v) => v is String ? v.trim() : '';

List<String> _colorList(Object? v, [int max = 6]) =>
    asList(v).whereType<String>().where((c) => c.trim().isNotEmpty).take(max).toList();

/// First [n] characters (grapheme clusters approximated by runes).
String _chars(String s, int n) => String.fromCharCodes(s.runes.take(n));

Color _color(Object? v, Color fallback) => parseColor(v) ?? fallback;

Color _alpha(Color c, double a) => c.withAlpha((a.clamp(0.0, 1.0) * 255).round());

List<BoxShadow> _shadow(Object? shadow) {
  if (shadow == 'soft') {
    return [BoxShadow(color: _alpha(const Color(0xFF000000), 0.14), blurRadius: 8, offset: const Offset(0, 3))];
  }
  if (shadow == 'lifted') {
    return [BoxShadow(color: _alpha(const Color(0xFF000000), 0.24), blurRadius: 16, offset: const Offset(0, 8))];
  }
  return const [];
}

Alignment _alignFor(Object? a) {
  if (a == 'left') return Alignment.centerLeft;
  if (a == 'right') return Alignment.centerRight;
  return Alignment.center;
}

CrossAxisAlignment _crossFor(Object? a) {
  if (a == 'left') return CrossAxisAlignment.start;
  if (a == 'right') return CrossAxisAlignment.end;
  return CrossAxisAlignment.center;
}

bool _reduceMotion(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

bool _screenReader(BuildContext context) => MediaQuery.maybeAccessibleNavigationOf(context) ?? false;

/// Ease-out with overshoot, like RN's Easing.out(Easing.back(s)).
class _BackOut extends Curve {
  const _BackOut(this.s);
  final double s;
  @override
  double transformInternal(double t) {
    final u = t - 1;
    return 1 + (s + 1) * u * u * u + s * u * u;
  }
}

/// Only renders [builder] when the message has a game and this block is the
/// message's game block (a message plays one game).
class _GameGate extends StatelessWidget {
  const _GameGate({required this.block, required this.builder});
  final Map<String, dynamic> block;
  final Widget Function(IamGameController ctl) builder;

  @override
  Widget build(BuildContext context) {
    final ctl = IamGameScope.of(context);
    if (ctl == null || ctl.game == null || ctl.gameBlockId != '${block['id']}') {
      return const SizedBox.shrink();
    }
    return builder(ctl);
  }
}

class _GameError extends StatelessWidget {
  const _GameError(this.text);
  final String? text;

  @override
  Widget build(BuildContext context) {
    final t = text;
    if (t == null || t.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        liveRegion: true,
        child: Text(t, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, color: _errorColor)),
      ),
    );
  }
}

/// "Copied" for 2s after a tap.
mixin _CopyState<T extends StatefulWidget> on State<T> {
  bool copied = false;
  int _copyToken = 0;

  Future<void> copy(String? code) async {
    if (code == null || code.isEmpty) return;
    if (!await copyGameCode(code) || !mounted) return;
    final token = ++_copyToken;
    setState(() => copied = true);
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted && token == _copyToken) setState(() => copied = false);
  }
}

class _CodeChip extends StatefulWidget {
  const _CodeChip({required this.code, required this.color});
  final String code;
  final Color color;

  @override
  State<_CodeChip> createState() => _CodeChipState();
}

class _CodeChipState extends State<_CodeChip> with _CopyState {
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        button: true,
        label: copied ? 'Copied' : 'Code ${widget.code}. Copy',
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => copy(widget.code),
          child: CustomPaint(
            painter: _DashedBorderPainter(color: widget.color, radius: 999, width: 1),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
              child: Text(
                copied ? 'Copied' : widget.code,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, letterSpacing: 1, color: widget.color),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DashedBorderPainter extends CustomPainter {
  _DashedBorderPainter({required this.color, required this.radius, required this.width, this.dashed = true});
  final Color color;
  final double radius;
  final double width;
  final bool dashed;

  @override
  void paint(Canvas canvas, Size size) {
    if (width <= 0) return;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    final r = math.min(radius, math.min(size.width, size.height) / 2);
    final rect = (Offset.zero & size).deflate(width / 2);
    final path = Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(math.max(0, r - width / 2))));
    if (!dashed) {
      canvas.drawPath(path, paint);
      return;
    }
    final dash = math.max(3.0, width * 3);
    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, math.min(d + dash, metric.length)), paint);
        d += dash * 2;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter old) =>
      old.color != color || old.radius != radius || old.width != width || old.dashed != dashed;
}

// ---------------------------------------------------------------------------
// Confetti
// ---------------------------------------------------------------------------

const int _confettiPieces = 28;
const Duration _confettiDuration = Duration(milliseconds: 1400);

class _ConfettiPiece {
  _ConfettiPiece(this.color, this.vx, this.vy, this.spin, this.w, this.h, this.round);
  final Color color;
  final double vx;
  final double vy;
  final double spin;
  final double w;
  final double h;
  final bool round;
}

class _ConfettiBurst extends StatefulWidget {
  const _ConfettiBurst({super.key, required this.colors, required this.onDone});
  final List<String> colors;
  final VoidCallback onDone;

  @override
  State<_ConfettiBurst> createState() => _ConfettiBurstState();
}

class _ConfettiBurstState extends State<_ConfettiBurst> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: _confettiDuration);
  late final List<_ConfettiPiece> _pieces;

  @override
  void initState() {
    super.initState();
    final rnd = math.Random();
    final palette = widget.colors.isNotEmpty ? widget.colors : defaultConfettiColors;
    _pieces = List.generate(_confettiPieces, (i) {
      // Fan out upwards (-160°..-20°), then gravity pulls the pieces down.
      final angle = (-160 + rnd.nextDouble() * 140) * math.pi / 180;
      final speed = 70 + rnd.nextDouble() * 90;
      return _ConfettiPiece(
        _color(palette[i % palette.length], const Color(0xFFF43F5E)),
        math.cos(angle) * speed,
        math.sin(angle) * speed,
        (rnd.nextBool() ? -1 : 1) * (240 + rnd.nextDouble() * 480),
        5 + rnd.nextDouble() * 4,
        8 + rnd.nextDouble() * 5,
        rnd.nextDouble() < 0.3,
      );
    });
    _c.forward().whenComplete(() {
      if (mounted) widget.onDone();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, __) => CustomPaint(painter: _ConfettiPainter(_pieces, _c.value)),
      ),
    );
  }
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter(this.pieces, this.t);
  final List<_ConfettiPiece> pieces;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    const gravity = 220.0;
    final opacity = t < 0.7 ? 1.0 : (1 - (t - 0.7) / 0.3).clamp(0.0, 1.0);
    for (final p in pieces) {
      final x = p.vx * t * 1.6;
      final y = p.vy * t * 1.6 + gravity * t * t;
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(p.spin * t * math.pi / 180);
      final paint = Paint()..color = _alpha(p.color, opacity);
      if (p.round) {
        canvas.drawCircle(Offset.zero, p.w / 2, paint);
      } else {
        canvas.drawRRect(
            RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: p.w, height: p.h), const Radius.circular(1)),
            paint);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter old) => old.t != t;
}

/// Fires confetti once when a live play reaches `revealed` with a winning
/// prize and `confetti` is on. Never for a result that came with the message,
/// and never with reduce motion.
mixin _ConfettiState<T extends StatefulWidget> on State<T> {
  IamGamePhase? _prevPhase;
  int _burst = 0;

  void watchConfetti(IamGameController ctl, Map<String, dynamic> cfg, bool reduced) {
    final s = ctl.state;
    final was = _prevPhase;
    _prevPhase = s.phase;
    if (cfg['confetti'] != true || s.phase != IamGamePhase.revealed || was == null || was == IamGamePhase.revealed) {
      return;
    }
    if (s.fromServer || reduced || !ctl.isWin) return;
    _burst++;
  }

  /// Positioned layer for the game's Stack.
  Widget confettiLayer(Map<String, dynamic> cfg) {
    if (_burst == 0) return const SizedBox.shrink();
    return Positioned.fill(
      child: IgnorePointer(
        child: Align(
          alignment: const Alignment(0, -0.2),
          child: SizedBox.shrink(
            child: _ConfettiBurst(
              key: ValueKey(_burst),
              colors: _colorList(cfg['confettiColors']),
              onDone: () {
                if (mounted) setState(() => _burst = 0);
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Ends a half-finished reveal when the block goes away (e.g. a page change).
void _finishOnDispose(IamGameController ctl) {
  try {
    if (ctl.state.phase == IamGamePhase.revealing) ctl.finishReveal(advance: false);
  } catch (_) {}
}

// ---------------------------------------------------------------------------
// Wheel
// ---------------------------------------------------------------------------

const int _wheelLights = 16;

class IamWheelBlock extends StatelessWidget {
  const IamWheelBlock({super.key, required this.block});
  final Map<String, dynamic> block;

  @override
  Widget build(BuildContext context) =>
      _GameGate(block: block, builder: (ctl) => _WheelGame(block: block, ctl: ctl));
}

class _WheelGame extends StatefulWidget {
  const _WheelGame({required this.block, required this.ctl});
  final Map<String, dynamic> block;
  final IamGameController ctl;

  @override
  State<_WheelGame> createState() => _WheelGameState();
}

class _WheelGameState extends State<_WheelGame> with TickerProviderStateMixin, _ConfettiState {
  late final AnimationController _spin = AnimationController(vsync: this);
  late final AnimationController _chase =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 360));
  Animation<double>? _rotationAnim;
  double _rotation = 0;
  bool _spinning = false;
  VoidCallback? _unregister;

  Map<String, dynamic> get cfg => _blockConfig(widget.block, 'wheel');
  IamGameController get ctl => widget.ctl;
  int get n => ctl.game?.prizes.length ?? 0;

  @override
  void initState() {
    super.initState();
    final s = ctl.state;
    if (s.result != null && s.phase == IamGamePhase.revealed && n > 0) {
      _rotation = targetRotation(s.result!.prizeIndex, n, turns: 0);
    }
    _unregister = ctl.registerStarter(() => _spinNow());
  }

  @override
  void didUpdateWidget(_WheelGame old) {
    super.didUpdateWidget(old);
    if (!identical(old.ctl, widget.ctl)) {
      _unregister?.call();
      _unregister = widget.ctl.registerStarter(() => _spinNow());
    }
  }

  @override
  void dispose() {
    _unregister?.call();
    _finishOnDispose(ctl);
    _spin.dispose();
    _chase.dispose();
    super.dispose();
  }

  Future<void> _spinNow() async {
    if (ctl.state.phase != IamGamePhase.idle) return;
    final fast = _reduceMotion(context);
    final res = await ctl.requestPlay();
    if (res == null || !mounted) return;
    if (res.prizeIndex < 0 || res.prizeIndex >= n) {
      ctl.finishReveal();
      return;
    }
    final c = cfg;
    final lights = c['rimLights'] == true;
    final spinMs = _hasNum(c['spinSeconds'])
        ? (clampNumber(c['spinSeconds'], 2, 10, 4.5) * 1000).round()
        : wheelSpinMs;
    if (lights && !fast) {
      setState(() => _spinning = true);
      _chase.repeat();
    }
    final target = targetRotation(res.prizeIndex, n,
        turns: fast ? 1 : 6, jitter: math.Random().nextDouble() * 2 - 1);
    _spin.duration = Duration(milliseconds: fast ? wheelReducedSpinMs : spinMs);
    _rotationAnim = Tween<double>(begin: _rotation, end: target)
        .chain(CurveTween(curve: const Cubic(0.15, 0.85, 0.2, 1)))
        .animate(_spin);
    await _spin.forward(from: 0).orCancel.catchError((_) {});
    if (!mounted) return;
    _chase.stop();
    setState(() {
      _rotation = target;
      _rotationAnim = null;
      _spinning = false;
    });
    ctl.finishReveal();
  }

  @override
  Widget build(BuildContext context) {
    final c = cfg;
    final reduced = _reduceMotion(context);
    watchConfetti(ctl, c, reduced);
    final game = ctl.game!;
    final labels = game.prizes.map((p) => p.label).toList();
    if (labels.isEmpty) return const SizedBox.shrink();
    final slices = wheelSlices(labels, c);
    final pad = clampNumber(c['padding'], 0, 64, 8);
    final want = clampNumber(c['size'], 160, 480, 280);
    final state = ctl.state;
    final idle = state.phase == IamGamePhase.idle;
    final revealed = state.phase == IamGamePhase.revealed ? state.result : null;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: 4).add(EdgeInsets.all(pad)),
      child: LayoutBuilder(builder: (context, box) {
        final avail = box.maxWidth.isFinite ? box.maxWidth : want;
        final size = math.max(120.0, math.min(want, avail));
        final wheel = _buildWheel(c, slices, size, idle, revealed, labels);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            SizedBox(
              width: box.maxWidth.isFinite ? box.maxWidth : size,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: _crossFor(c['alignment']),
                children: [
                  wheel,
                  if (revealed != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Semantics(
                        liveRegion: true,
                        child: SizedBox(
                          width: size,
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text(revealed.label,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: _ink)),
                            if (revealed.message != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(revealed.message!,
                                    textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, color: _muted)),
                              ),
                          ]),
                        ),
                      ),
                    ),
                  _GameError(state.error),
                ],
              ),
            ),
            confettiLayer(c),
          ],
        );
      }),
    );
  }

  Widget _buildWheel(Map<String, dynamic> c, List<WheelSlice> slices, double size, bool idle,
      IamGameResult? revealed, List<String> labels) {
    final k = size / 200;
    final border = _color(c['borderColor'], const Color(0xFFFFFFFF));
    final pointer = _color(c['pointerColor'], _ink);
    final v2Rim = _hasNum(c['rimWidth']);
    final rimW = v2Rim ? clampNumber(c['rimWidth'], 2, 14, 3) : 3.0;
    final discR = v2Rim ? 100 - rimW : 100.0;
    final disc = discR * 2 * k;
    final discOff = (100 - discR) * k;
    final hubImage = _nonEmpty(c['hubImage']);
    final hubText = hubImage.isNotEmpty ? '' : _chars(_nonEmpty(c['hubText']), 6);
    final bigHub = hubImage.isNotEmpty || hubText.isNotEmpty;
    final hubR = bigHub ? 22.0 : 12.0;
    final hubFill = parseColor(c['hubColor']) ?? border;
    final hubTextColor = parseColor(c['hubTextColor']) ?? pointer;
    final labelStart = bigHub ? hubR + 4 : 12.0;
    final labelEnd = math.min(76.0, discR - 4);
    final shadow = _shadow(c['shadow']);
    final lights = c['rimLights'] == true;
    final lightColor = _color(c['lightColor'], const Color(0xFFFDE68A));
    final lightRing = v2Rim ? 100 - rimW / 2 : 98.5;
    final bulbR = v2Rim ? math.max(1.6, rimW * 0.3) : 1.4;
    final busy = ctl.state.phase == IamGamePhase.playing || ctl.state.phase == IamGamePhase.revealing;

    final discWidget = AnimatedBuilder(
      animation: _spin,
      builder: (_, child) => Transform.rotate(
        angle: (_rotationAnim?.value ?? _rotation) * math.pi / 180,
        child: child,
      ),
      child: CustomPaint(
        size: Size.square(disc),
        painter: _WheelDiscPainter(
          slices: slices,
          divider: border,
          k: k,
          labelStart: labelStart,
          labelEnd: labelEnd,
        ),
      ),
    );

    return Semantics(
      button: true,
      enabled: idle,
      label: revealed != null
          ? 'Prize wheel. You won ${revealed.label}'
          : 'Prize wheel: ${labels.join(', ')}. Spin the wheel',
      excludeSemantics: true,
      onTap: idle ? () => _spinNow() : null,
      child: GestureDetector(
        key: const ValueKey('tappd-wheel'),
        behavior: HitTestBehavior.opaque,
        onTap: idle && !busy ? () => _spinNow() : null,
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(clipBehavior: Clip.none, children: [
            if (v2Rim || shadow.isNotEmpty)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(shape: BoxShape.circle, color: border, boxShadow: shadow),
                ),
              ),
            Positioned(left: discOff, top: discOff, width: disc, height: disc, child: ClipOval(child: discWidget)),
            if (!v2Rim)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: border, width: 3 * k),
                    ),
                  ),
                ),
              ),
            if (lights)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _chase,
                    builder: (_, __) => CustomPaint(
                      painter: _WheelLightsPainter(
                        color: lightColor,
                        k: k,
                        ring: lightRing,
                        bulb: bulbR,
                        chase: _spinning ? _chase.value : null,
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              left: size / 2 - hubR * k,
              top: size / 2 - hubR * k,
              width: hubR * 2 * k,
              height: hubR * 2 * k,
              child: IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: hubFill,
                    border: Border.all(color: pointer, width: 2 * k),
                  ),
                  alignment: Alignment.center,
                  clipBehavior: Clip.antiAlias,
                  child: hubImage.isNotEmpty
                      ? ClipOval(
                          child: Image.network(
                            hubImage,
                            width: (hubR - 2) * 2 * k,
                            height: (hubR - 2) * 2 * k,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                          ),
                        )
                      : hubText.isNotEmpty
                          ? Text(
                              hubText,
                              maxLines: 1,
                              textScaler: TextScaler.noScaling,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: math.min(11, 34 / (0.62 * math.max(1, hubText.length))) * k,
                                fontWeight: FontWeight.w800,
                                color: hubTextColor,
                              ),
                            )
                          : null,
                ),
              ),
            ),
            Positioned(
              left: size / 2 - 10 * k,
              top: 0,
              width: 20 * k,
              height: 18 * k,
              child: IgnorePointer(child: CustomPaint(painter: _PointerPainter(pointer))),
            ),
          ]),
        ),
      ),
    );
  }
}

class _WheelDiscPainter extends CustomPainter {
  _WheelDiscPainter({
    required this.slices,
    required this.divider,
    required this.k,
    required this.labelStart,
    required this.labelEnd,
  });

  final List<WheelSlice> slices;
  final Color divider;
  final double k;
  final double labelStart;
  final double labelEnd;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    final center = Offset(r, r);
    final rect = Rect.fromCircle(center: center, radius: r);
    final n = slices.length;
    for (final s in slices) {
      final paint = Paint()..color = _color(s.fill, _ink);
      if (s.sweep >= 359.9) {
        canvas.drawCircle(center, r, paint);
      } else {
        canvas.drawArc(rect, (s.startAngle - 90) * math.pi / 180, s.sweep * math.pi / 180, true, paint);
      }
    }
    if (n > 1) {
      final line = Paint()
        ..color = divider
        ..strokeWidth = math.max(1, k);
      for (final s in slices) {
        final a = (s.startAngle - 90) * math.pi / 180;
        canvas.drawLine(center, center + Offset(math.cos(a), math.sin(a)) * r, line);
      }
    }
    final labelW = labelEnd - labelStart;
    final labelScale = math.min(1.0, labelW / 64);
    for (final s in slices) {
      final fitted = fitWheelLabel(s.label, n);
      final font = fitted.fontSize * k * labelScale;
      final tp = TextPainter(
        text: TextSpan(
          text: fitted.text,
          style: TextStyle(fontSize: font, fontWeight: FontWeight.w600, color: _color(s.textColor, _ink)),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: math.max(0, labelW * k));
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate((s.centerAngle - 90) * math.pi / 180);
      // Right-aligned inside [labelStart, labelEnd], vertically centred.
      tp.paint(canvas, Offset(labelEnd * k - tp.width, -tp.height / 2));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_WheelDiscPainter old) =>
      old.slices != slices || old.k != k || old.divider != divider || old.labelStart != labelStart;
}

class _WheelLightsPainter extends CustomPainter {
  _WheelLightsPainter({required this.color, required this.k, required this.ring, required this.bulb, this.chase});
  final Color color;
  final double k;
  final double ring;
  final double bulb;

  /// 0..1 while spinning; null when still.
  final double? chase;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < _wheelLights; i++) {
      final a = i * 2 * math.pi / _wheelLights;
      final c = Offset((100 + ring * math.sin(a)) * k, (100 - ring * math.cos(a)) * k);
      var opacity = 1.0;
      final t = chase;
      if (t != null) {
        // Even bulbs 1 → 0.25 → 1, odd bulbs the other way round.
        final wave = 1 - (1 - (2 * t - 1).abs()); // 1 at the ends, 0 in the middle
        opacity = i.isEven ? 0.25 + 0.75 * wave : 1 - 0.75 * wave;
      }
      final r = bulb * k;
      canvas.drawCircle(
          c, r * 1.8, Paint()..color = _alpha(color, 0.35 * opacity)..maskFilter = MaskFilter.blur(BlurStyle.normal, r));
      canvas.drawCircle(c, r, Paint()..color = _alpha(color, opacity));
    }
  }

  @override
  bool shouldRepaint(_WheelLightsPainter old) => old.chase != chase || old.k != k || old.color != color;
}

class _PointerPainter extends CustomPainter {
  _PointerPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_PointerPainter old) => old.color != color;
}

// ---------------------------------------------------------------------------
// Scratch card
// ---------------------------------------------------------------------------

const Map<String, double> _brushShare = {'small': 0.08, 'medium': 0.13, 'large': 0.2};

/// Accepts the drag as soon as the finger is down, so a parent scroll view
/// doesn't take the scratch over.
class _EagerPanRecognizer extends PanGestureRecognizer {
  _EagerPanRecognizer() : super() {
    dragStartBehavior = DragStartBehavior.down;
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

/// Cover color for one tile: flat, a diagonal gradient, or banded foil.
String _scratchTileColor(Map<String, dynamic> cfg, String base, String second, int c, int r) {
  final style = cfg['coverStyle'];
  if (style == 'gradient') {
    final t = (c / (scratchCols - 1) + r / (scratchRows - 1)) / 2;
    return mixHexColors(base, second, t);
  }
  if (style == 'foil') {
    final d = (c / (scratchCols - 1)) * 0.7 + (r / (scratchRows - 1)) * 0.3;
    final t = 0.5 - 0.5 * math.cos(d * math.pi * 3);
    final tone = mixHexColors(base, second, t);
    final glint = math.max(0.0, 1 - (d - 0.38).abs() / 0.12);
    return glint > 0 ? mixHexColors(tone, '#FFFFFF', glint * 0.35) : tone;
  }
  return base;
}

class IamScratchBlock extends StatelessWidget {
  const IamScratchBlock({super.key, required this.block});
  final Map<String, dynamic> block;

  @override
  Widget build(BuildContext context) =>
      _GameGate(block: block, builder: (ctl) => _ScratchGame(block: block, ctl: ctl));
}

class _ScratchGame extends StatefulWidget {
  const _ScratchGame({required this.block, required this.ctl});
  final Map<String, dynamic> block;
  final IamGameController ctl;

  @override
  State<_ScratchGame> createState() => _ScratchGameState();
}

class _ScratchGameState extends State<_ScratchGame> with TickerProviderStateMixin, _ConfettiState {
  late final AnimationController _coverFade = AnimationController(vsync: this, value: 1);
  late final AnimationController _textFade =
      AnimationController(vsync: this, value: 1, duration: const Duration(milliseconds: 200));
  late final AnimationController _hint = AnimationController(vsync: this);
  final Set<int> _cleared = {};
  int _clearedVersion = 0;
  bool _wantClear = false;
  bool _fading = false;
  bool _touched = false;
  Offset? _last;
  Size _dims = Size.zero;
  VoidCallback? _unregister;
  String? _hintRunning;

  Map<String, dynamic> get cfg => _blockConfig(widget.block, 'scratch');
  IamGameController get ctl => widget.ctl;

  @override
  void initState() {
    super.initState();
    _unregister = ctl.registerStarter(_clearAll);
  }

  @override
  void didUpdateWidget(_ScratchGame old) {
    super.didUpdateWidget(old);
    if (!identical(old.ctl, widget.ctl)) {
      _unregister?.call();
      _unregister = widget.ctl.registerStarter(_clearAll);
    }
  }

  @override
  void dispose() {
    _unregister?.call();
    _finishOnDispose(ctl);
    _coverFade.dispose();
    _textFade.dispose();
    _hint.dispose();
    super.dispose();
  }

  Set<int> _countable(Object? shape) {
    final out = <int>{};
    for (var i = 0; i < scratchCols * scratchRows; i++) {
      if (shape == 'circle') {
        final c = i % scratchCols;
        final r = i ~/ scratchCols;
        final dx = (c + 0.5) / scratchCols - 0.5;
        final dy = (r + 0.5) / scratchRows - 0.5;
        if (dx * dx + dy * dy > 0.25) continue;
      }
      out.add(i);
    }
    return out;
  }

  void _maybeFinish() {
    final s = ctl.state;
    if (!_wantClear || s.result == null || s.phase == IamGamePhase.revealed || _fading) return;
    _fading = true;
    final reduced = mounted && _reduceMotion(context);
    _coverFade.duration = Duration(milliseconds: reduced ? 120 : 350);
    _coverFade.reverse(from: 1).whenComplete(() {
      if (mounted) ctl.finishReveal();
    });
  }

  void _begin() {
    if (!_touched) setState(() => _touched = true);
    if (ctl.state.phase != IamGamePhase.idle) return;
    _textFade.reverse();
    ctl.requestPlay().then((res) {
      if (!mounted) return;
      if (res == null) {
        // Put the cover back so the customer can try again.
        setState(() {
          _cleared.clear();
          _clearedVersion++;
          _wantClear = false;
          _fading = false;
        });
        _coverFade.value = 1;
        _textFade.value = 1;
        return;
      }
      _maybeFinish();
    });
  }

  void _clearAll() {
    if (ctl.state.phase == IamGamePhase.revealed) return;
    _wantClear = true;
    _begin();
    _maybeFinish();
  }

  void _scratch(Offset p) {
    final c = cfg;
    final w = _dims.width;
    final h = _dims.height;
    if (w <= 0 || h <= 0) return;
    final from = _last ?? p;
    _last = p;
    final share = _brushShare[c['brushSize']];
    final brush = share != null
        ? math.min(w, h) * share
        : math.max(w / scratchCols, h / scratchRows) * 0.85;
    var changed = false;
    for (final t in tilesUnderStroke(from.dx, from.dy, p.dx, p.dy, w, h, brush)) {
      if (_cleared.add(t)) changed = true;
    }
    if (!changed) return;
    setState(() => _clearedVersion++);
    final countable = _countable(c['shape']);
    final counted = _cleared.where(countable.contains).length;
    final threshold = clampNumber(c['threshold'], 0.2, 0.9, 0.5);
    if (counted / countable.length >= threshold) {
      _wantClear = true;
      _maybeFinish();
    }
  }

  void _syncHint(String? hint, bool on) {
    final want = on ? hint : null;
    if (want == _hintRunning) return;
    _hintRunning = want;
    if (want == null) {
      _hint.stop();
      _hint.value = 0;
      return;
    }
    // Run + pause in one cycle: shine 1300 + 900 ms, swipe 1600 + 400 ms.
    _hint.duration = const Duration(milliseconds: 2200);
    if (want == 'swipe') _hint.duration = const Duration(milliseconds: 2000);
    _hint.repeat();
  }

  @override
  Widget build(BuildContext context) {
    final c = cfg;
    final state = ctl.state;
    final reduced = _reduceMotion(context);
    watchConfetti(ctl, c, reduced);
    final done = state.phase == IamGamePhase.revealed;
    final pad = clampNumber(c['padding'], 0, 64, 8);
    final baseW = clampNumber(c['width'], 160, 480, 300);
    final baseH = clampNumber(c['height'], 100, 320, 160);
    final shape = c['shape'];
    final hint = c['hint'] == 'shine' || c['hint'] == 'swipe' ? c['hint'] as String : null;
    final hintOn = hint != null && !_touched && state.phase == IamGamePhase.idle && !reduced;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncHint(hint, hintOn);
    });

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4).add(EdgeInsets.all(pad)),
      child: LayoutBuilder(builder: (context, box) {
        final room = box.maxWidth.isFinite ? box.maxWidth : baseW;
        final w = c['fullWidth'] == true && box.maxWidth.isFinite
            ? math.max(100.0, room)
            : math.max(100.0, math.min(baseW, room));
        final h = shape == 'circle' ? w : baseH * (w / baseW);
        _dims = Size(w, h);
        final baseRadius = clampNumber(c['borderRadius'], 0, 64, 12);
        // 'ticket' has no real notch: it uses the rounded corners, like RN.
        final radius = shape == 'rectangle'
            ? 0.0
            : shape == 'pill'
                ? h / 2
                : shape == 'circle'
                    ? w / 2
                    : baseRadius;
        final card = _buildCard(c, state, w, h, radius, done, hint, hintOn);
        return Stack(clipBehavior: Clip.none, children: [
          SizedBox(
            width: box.maxWidth.isFinite ? box.maxWidth : w,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: _crossFor(c['alignment']),
              children: [
                card,
                if (!done && _screenReader(context))
                  GestureDetector(
                    onTap: _clearAll,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 6, horizontal: 12),
                      child: Text('Reveal',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Color(0xFF2563EB))),
                    ),
                  ),
                _GameError(state.error),
              ],
            ),
          ),
          confettiLayer(c),
        ]);
      }),
    );
  }

  Widget _buildCard(Map<String, dynamic> c, IamGameState state, double w, double h, double radius, bool done,
      String? hint, bool hintOn) {
    final result = state.result;
    final revealText = fillGameTokens((c['revealText'] ?? '[[game.prize]]').toString(), result);
    final revealSubtext =
        c['revealSubtext'] != null ? fillGameTokens(c['revealSubtext'].toString(), result).trim() : '';
    final revealColor = _color(c['revealTextColor'], _ink);
    final revealBg = _color(c['revealBackground'], const Color(0xFFFFFFFF));
    final revealImage = _nonEmpty(c['revealImage']);
    final code = c['showCode'] == true ? result?.code : null;
    final coverColor = (c['coverColor'] ?? '#9CA3AF').toString();
    final coverColor2 = (c['coverColor2'] ?? mixHexColors(coverColor, '#000000', 0.25)).toString();
    final coverImage = _nonEmpty(c['coverImage']);
    final coverTextColor = _color(c['coverTextColor'], const Color(0xFFFFFFFF));
    final coverTextSize = _hasNum(c['coverTextSize']) ? clampNumber(c['coverTextSize'], 12, 40, 16) : null;
    final coverIcon = _chars(_nonEmpty(c['coverIcon']), 4);
    final coverSubtext = _nonEmpty(c['coverSubtext']);
    final borderW = _hasNum(c['borderWidth']) ? clampNumber(c['borderWidth'], 0, 8, 0) : 0.0;
    final shadow = _shadow(c['shadow']);
    final coverText = (c['coverText'] ?? 'Scratch here').toString();

    final reveal = Container(
      color: revealBg,
      child: Stack(fit: StackFit.expand, children: [
        if (revealImage.isNotEmpty)
          Image.network(revealImage, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox.shrink()),
        Semantics(
          liveRegion: done,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(revealText,
                  key: const ValueKey('tappd-scratch-reveal'),
                  maxLines: 3,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: _hasNum(c['revealTextSize']) ? clampNumber(c['revealTextSize'], 12, 48, 20) : 20,
                    fontWeight: FontWeight.w700,
                    color: revealColor,
                  )),
              if (revealSubtext.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(revealSubtext,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: _alpha(revealColor, 0.8))),
                ),
              if (code != null) _CodeChip(code: code, color: revealColor),
            ]),
          ),
        ),
      ]),
    );

    Widget? cover;
    if (!done) {
      final tileLayer = ClipPath(
        clipper: _TilesClipper(_cleared, _clearedVersion),
        child: Stack(fit: StackFit.expand, children: [
          CustomPaint(painter: _ScratchCoverPainter(cfg: c, base: coverColor, second: coverColor2, pattern: null)),
          if (coverImage.isNotEmpty)
            Image.network(coverImage, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox.shrink()),
          CustomPaint(
              painter: _ScratchCoverPainter(
                  cfg: c, base: coverColor, second: coverColor2, pattern: c['coverPattern']?.toString())),
        ]),
      );
      final text = FadeTransition(
        opacity: _textFade,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            if (coverIcon.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(coverIcon, style: TextStyle(fontSize: (coverTextSize ?? 16) * 1.5)),
              ),
            Text(coverText,
                maxLines: 2,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: coverTextSize ?? 16, fontWeight: FontWeight.w600, color: coverTextColor)),
            if (coverSubtext.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(coverSubtext,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: math.max(11, (coverTextSize ?? 16) * 0.7), color: _alpha(coverTextColor, 0.85))),
              ),
          ]),
        ),
      );
      cover = FadeTransition(
        opacity: _coverFade,
        child: Semantics(
          button: true,
          label: '$coverText. Scratch card',
          hint: 'Double tap to reveal your prize',
          onTap: _clearAll,
          child: RawGestureDetector(
            key: const ValueKey('tappd-scratch-cover'),
            behavior: HitTestBehavior.opaque,
            gestures: {
              _EagerPanRecognizer: GestureRecognizerFactoryWithHandlers<_EagerPanRecognizer>(
                _EagerPanRecognizer.new,
                (r) {
                  r.onStart = (d) {
                    if (ctl.state.phase == IamGamePhase.revealed) return;
                    _last = null;
                    _begin();
                    _scratch(d.localPosition);
                  };
                  r.onUpdate = (d) => _scratch(d.localPosition);
                  r.onEnd = (_) => _last = null;
                  r.onCancel = () => _last = null;
                },
              ),
            },
            child: IgnorePointer(
              child: Stack(fit: StackFit.expand, clipBehavior: Clip.hardEdge, children: [
                tileLayer,
                if (hintOn) _hintLayer(hint!, w, h),
                text,
              ]),
            ),
          ),
        ),
      );
    }

    return Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        color: shadow.isNotEmpty ? revealBg : null,
        boxShadow: shadow,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Stack(fit: StackFit.expand, children: [
          reveal,
          if (cover != null) cover,
          if (borderW > 0)
            IgnorePointer(
              child: CustomPaint(
                painter: _DashedBorderPainter(
                  color: _color(c['borderColor'], const Color(0xFFFFFFFF)),
                  radius: radius,
                  width: borderW,
                  dashed: c['borderStyle'] == 'dashed',
                ),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _hintLayer(String hint, double w, double h) {
    return AnimatedBuilder(
      animation: _hint,
      builder: (_, __) {
        final ms = _hint.value * (_hint.duration?.inMilliseconds ?? 2000);
        if (hint == 'shine') {
          // 1300 ms easeInOut sweep, then 900 ms pause.
          final t = Curves.easeInOutQuad.transform((ms / 1300).clamp(0.0, 1.0));
          if (ms > 1300) return const SizedBox.shrink();
          final x = -w * 0.3 + (w * 1.4) * t;
          return Positioned(
            left: x,
            top: -h * 0.5,
            width: math.max(24, w * 0.18),
            height: h * 2,
            child: Transform.rotate(
              angle: 20 * math.pi / 180,
              child: ColoredBox(color: _alpha(const Color(0xFFFFFFFF), 0.32)),
            ),
          );
        }
        // swipe: 1600 ms, then 400 ms pause.
        if (ms > 1600) return const SizedBox.shrink();
        final t = Curves.easeInOutQuad.transform(ms / 1600);
        double lerp3(double a, double b, double c) => t < 0.5 ? a + (b - a) * (t / 0.5) : b + (c - b) * ((t - 0.5) / 0.5);
        final dx = lerp3(-w * 0.22, w * 0.22, -w * 0.12);
        final bob = -6 * (math.sin(t * math.pi * 2).abs());
        final opacity = t < 0.15 ? t / 0.15 : (t > 0.85 ? (1 - t) / 0.15 : 1.0);
        return Positioned(
          left: w / 2 - 14 + dx,
          top: h * 0.62 + bob,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: const Text('\u{1F446}', textScaler: TextScaler.noScaling, style: TextStyle(fontSize: 26)),
          ),
        );
      },
    );
  }
}

/// Clip that keeps only the tiles not yet scratched away.
class _TilesClipper extends CustomClipper<Path> {
  _TilesClipper(this.cleared, this.version);
  final Set<int> cleared;
  final int version;

  @override
  Path getClip(Size size) {
    final tw = size.width / scratchCols;
    final th = size.height / scratchRows;
    final path = Path();
    for (var i = 0; i < scratchCols * scratchRows; i++) {
      if (cleared.contains(i)) continue;
      final c = i % scratchCols;
      final r = i ~/ scratchCols;
      // Slight overlap hides hairline seams between tiles.
      path.addRect(Rect.fromLTWH(c * tw, r * th, tw + 0.6, th + 0.6));
    }
    return path;
  }

  @override
  bool shouldReclip(_TilesClipper old) => old.version != version || !identical(old.cleared, cleared);
}

/// Cover colors (pattern == null) or the pattern layer over them.
class _ScratchCoverPainter extends CustomPainter {
  _ScratchCoverPainter({required this.cfg, required this.base, required this.second, required this.pattern});
  final Map<String, dynamic> cfg;
  final String base;
  final String second;
  final String? pattern;

  @override
  void paint(Canvas canvas, Size size) {
    final tw = size.width / scratchCols;
    final th = size.height / scratchRows;
    final short = math.min(tw, th);
    final white = const Color(0xFFFFFFFF);
    for (var i = 0; i < scratchCols * scratchRows; i++) {
      final c = i % scratchCols;
      final r = i ~/ scratchCols;
      final left = c * tw;
      final top = r * th;
      if (pattern == null) {
        canvas.drawRect(Rect.fromLTWH(left, top, tw + 0.6, th + 0.6),
            Paint()..color = _color(_scratchTileColor(cfg, base, second, c, r), const Color(0xFF9CA3AF)));
        continue;
      }
      if (pattern == 'dots') {
        canvas.drawCircle(Offset(left + tw / 2, top + th / 2), short * 0.1, Paint()..color = _alpha(white, 0.3));
      } else if (pattern == 'stripes') {
        canvas.drawRect(Rect.fromLTWH(left, top + th * 0.3, tw + 0.6, th * 0.25), Paint()..color = _alpha(white, 0.16));
      } else if (pattern == 'sparkle' && (i * 37 + 11) % 6 == 0) {
        final tp = TextPainter(
          text: TextSpan(text: '✦', style: TextStyle(fontSize: short * 0.55, color: _alpha(white, 0.75))),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(left + ((i * 13) % 5) * (tw / 8), top + ((i * 7) % 3) * (th / 6)));
      }
    }
  }

  @override
  bool shouldRepaint(_ScratchCoverPainter old) =>
      old.base != base || old.second != second || old.pattern != pattern || old.cfg != cfg;
}

// ---------------------------------------------------------------------------
// Gift boxes
// ---------------------------------------------------------------------------

class IamGiftBoxBlock extends StatelessWidget {
  const IamGiftBoxBlock({super.key, required this.block, this.textColor});
  final Map<String, dynamic> block;

  /// Default label color, e.g. the message's text color.
  final Color? textColor;

  @override
  Widget build(BuildContext context) =>
      _GameGate(block: block, builder: (ctl) => _GiftBoxGame(block: block, ctl: ctl, textColor: textColor));
}

class _GiftBoxGame extends StatefulWidget {
  const _GiftBoxGame({required this.block, required this.ctl, this.textColor});
  final Map<String, dynamic> block;
  final IamGameController ctl;
  final Color? textColor;

  @override
  State<_GiftBoxGame> createState() => _GiftBoxGameState();
}

class _GiftBoxGameState extends State<_GiftBoxGame> with TickerProviderStateMixin, _ConfettiState {
  late final List<AnimationController> _open =
      List.generate(6, (_) => AnimationController(vsync: this));
  late final AnimationController _idle = AnimationController(vsync: this);
  String? _idleRunning;
  VoidCallback? _unregister;

  Map<String, dynamic> get cfg => _blockConfig(widget.block, 'giftbox');
  IamGameController get ctl => widget.ctl;
  int get count => clampNumber(cfg['count'], 2, 6, 3).round();

  int? _openedIndex(IamGameState s) =>
      s.openedIndex ?? (s.result != null && s.phase == IamGamePhase.revealed ? (count - 1) ~/ 2 : null);

  @override
  void initState() {
    super.initState();
    final s = ctl.state;
    final opened = _openedIndex(s);
    if (opened != null && s.phase == IamGamePhase.revealed && opened < 6) _open[opened].value = 1;
    _unregister = ctl.registerStarter(_starter);
  }

  void _starter() => _openBox(math.Random().nextInt(count));

  @override
  void didUpdateWidget(_GiftBoxGame old) {
    super.didUpdateWidget(old);
    if (!identical(old.ctl, widget.ctl)) {
      _unregister?.call();
      _unregister = widget.ctl.registerStarter(_starter);
    }
  }

  @override
  void dispose() {
    _unregister?.call();
    _finishOnDispose(ctl);
    for (final c in _open) {
      c.dispose();
    }
    _idle.dispose();
    super.dispose();
  }

  Future<void> _openBox(int i) async {
    if (ctl.state.phase != IamGamePhase.idle) return;
    final reduced = _reduceMotion(context);
    ctl.setOpenedIndex(i);
    final res = await ctl.requestPlay();
    if (res == null || !mounted) return; // the store clears openedIndex and records the error
    final a = _open[i];
    a.duration = Duration(milliseconds: reduced ? 200 : 550);
    await a.forward(from: 0).orCancel.catchError((_) {});
    if (mounted) ctl.finishReveal();
  }

  ({int up, int pause}) _idleTiming(String anim) {
    if (anim == 'wiggle') return (up: 700, pause: 1400);
    if (anim == 'float') return (up: 900, pause: 0);
    return (up: 500, pause: 700);
  }

  void _syncIdle(String? anim, bool on) {
    final want = on ? anim : null;
    if (want == _idleRunning) return;
    _idleRunning = want;
    if (want == null) {
      _idle.stop();
      _idle.value = 0;
      return;
    }
    final t = _idleTiming(want);
    final cycle = want == 'wiggle' ? t.up + t.pause : t.up * 2 + t.pause;
    _idle.duration = Duration(milliseconds: cycle);
    _idle.repeat();
  }

  /// 0..1 idle value of box [i]: staggered 180 ms per box.
  double _idleValue(String anim, int i) {
    final t = _idleTiming(anim);
    final cycle = anim == 'wiggle' ? t.up + t.pause : t.up * 2 + t.pause;
    var ms = _idle.value * cycle - i * 180;
    ms = ((ms % cycle) + cycle) % cycle;
    if (anim == 'wiggle') return ms < t.up ? ms / t.up : 0;
    if (ms < t.up) return Curves.easeInOutQuad.transform(ms / t.up);
    if (ms < t.up * 2) return Curves.easeInOutQuad.transform(1 - (ms - t.up) / t.up);
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final c = cfg;
    final state = ctl.state;
    final reduced = _reduceMotion(context);
    watchConfetti(ctl, c, reduced);
    final n = count;
    final pad = clampNumber(c['padding'], 0, 64, 8);
    final gap = _hasNum(c['gap']) ? clampNumber(c['gap'], 4, 40, 12) : 12.0;
    final want = clampNumber(c['size'], 56, 140, 84);
    final idleAnim = const ['wiggle', 'float', 'pulse'].contains(c['idleAnimation']) ? c['idleAnimation'] as String : null;
    final idleOn = idleAnim != null && state.phase == IamGamePhase.idle && !reduced;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncIdle(idleAnim, idleOn);
    });
    final badge = c['revealStyle'] == 'badge';
    final revealed = state.phase == IamGamePhase.revealed ? state.result : null;
    final labelColor = parseColor(c['revealTextColor']) ?? widget.textColor ?? _ink;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4).add(EdgeInsets.all(pad)),
      child: LayoutBuilder(builder: (context, box) {
        // Shrink boxes so the row fits on one line when it can.
        final fit = box.maxWidth.isFinite ? box.maxWidth / n - gap : want;
        final size = math.max(44.0, math.min(want, fit));
        return Stack(clipBehavior: Clip.none, children: [
          SizedBox(
            width: box.maxWidth.isFinite ? box.maxWidth : null,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: _crossFor(c['alignment']),
              children: [
                Align(
                  alignment: _alignFor(c['alignment']),
                  widthFactor: box.maxWidth.isFinite ? null : 1,
                  child: Wrap(
                    runSpacing: gap,
                    alignment: WrapAlignment.center,
                    children: [for (var i = 0; i < n; i++) _box(c, i, size, gap, idleAnim, idleOn, revealed)],
                  ),
                ),
                if (revealed?.message != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      revealed!.message!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: badge
                            ? (parseColor(c['revealTextColor']) ?? widget.textColor ?? _muted)
                            : labelColor,
                      ),
                    ),
                  ),
                _GameError(state.error),
              ],
            ),
          ),
          confettiLayer(c),
        ]);
      }),
    );
  }

  Widget _box(Map<String, dynamic> c, int i, double size, double gap, String? idleAnim, bool idleOn,
      IamGameResult? revealed) {
    final state = ctl.state;
    final idle = state.phase == IamGamePhase.idle;
    final opened = _openedIndex(state);
    final isOpen = opened == i;
    final dim = c['dimOthers'] != false && opened != null && !isOpen;
    final boxColors = _colorList(c['boxColors']);
    final color = _color(boxColors.isNotEmpty ? boxColors[i % boxColors.length] : c['boxColor'], _errorColor);
    final ribbon = _color(c['ribbonColor'], const Color(0xFFFBBF24));
    final mark = c['boxMark'] == 'question' || c['boxMark'] == 'number' ? c['boxMark'] : null;
    final markColor = _color(c['markColor'], const Color(0xFFFFFFFF));
    final shadow = _shadow(c['shadow']);
    final badge = c['revealStyle'] == 'badge';
    final labelColor = parseColor(c['revealTextColor']) ?? widget.textColor ?? _ink;
    final bodyW = size * 0.86;
    final bodyH = size * 0.62;
    final lidW = size;
    final lidH = size * 0.2;
    final band = size * 0.14;
    final headroom = size * 0.55;
    final a = _open[i];
    final openCurve = CurvedAnimation(parent: a, curve: const _BackOut(1.4));

    final body = Container(
      width: bodyW,
      height: bodyH,
      decoration: BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.only(bottomLeft: Radius.circular(4), bottomRight: Radius.circular(4)),
        boxShadow: shadow,
      ),
      child: Stack(alignment: Alignment.center, children: [
        Container(width: band, height: bodyH, color: ribbon),
        if (mark != null)
          Text(
            mark == 'question' ? '?' : '${i + 1}',
            maxLines: 1,
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontSize: bodyH * 0.5,
              fontWeight: FontWeight.w800,
              color: markColor,
              shadows: [Shadow(color: _alpha(const Color(0xFF000000), 0.25), offset: const Offset(0, 1), blurRadius: 2)],
            ),
          ),
      ]),
    );

    final lid = AnimatedBuilder(
      animation: openCurve,
      builder: (_, child) => Transform.translate(
        offset: Offset(0, -headroom * openCurve.value),
        child: Transform.rotate(angle: -16 * math.pi / 180 * openCurve.value, child: child),
      ),
      child: SizedBox(
        width: lidW,
        height: lidH,
        child: Stack(clipBehavior: Clip.none, alignment: Alignment.topCenter, children: [
          Positioned(
            top: -size * 0.1,
            child: Container(
              width: size * 0.3,
              height: size * 0.13,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(size * 0.07),
                border: Border.all(color: ribbon, width: math.max(2, size * 0.04)),
              ),
            ),
          ),
          Container(
            width: lidW,
            height: lidH,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(3),
              border: Border(bottom: BorderSide(color: _alpha(const Color(0xFF000000), 0.18))),
              boxShadow: shadow,
            ),
            alignment: Alignment.center,
            child: Container(width: band, height: lidH, color: ribbon),
          ),
        ]),
      ),
    );

    Widget boxWidget = SizedBox(
      width: size,
      height: headroom + lidH + bodyH,
      child: Stack(clipBehavior: Clip.none, alignment: Alignment.bottomCenter, children: [
        Positioned(bottom: 0, child: body),
        Positioned(bottom: bodyH - 1, child: lid),
      ]),
    );

    if (idleOn && idleAnim != null) {
      final inner = boxWidget;
      boxWidget = AnimatedBuilder(
        animation: _idle,
        builder: (_, child) {
          final v = _idleValue(idleAnim, i);
          if (idleAnim == 'wiggle') {
            // 0 → -6° → 0 → 6° → 0
            final deg = v < 0.25
                ? -6 * (v / 0.25)
                : v < 0.5
                    ? -6 * (1 - (v - 0.25) / 0.25)
                    : v < 0.75
                        ? 6 * ((v - 0.5) / 0.25)
                        : 6 * (1 - (v - 0.75) / 0.25);
            return Transform.rotate(angle: deg * math.pi / 180, child: child);
          }
          if (idleAnim == 'float') {
            return Transform.translate(offset: Offset(0, -math.max(3, size * 0.06) * v), child: child);
          }
          return Transform.scale(scale: 1 + 0.06 * v, child: child);
        },
        child: inner,
      );
    }

    final labelOpacity = CurvedAnimation(parent: a, curve: const Interval(0.6, 1));

    return Opacity(
      opacity: dim ? 0.4 : 1,
      child: SizedBox(
        // Each column carries half the gap on both sides, so the prize label
        // can be wider than the box.
        width: size + gap,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Semantics(
            button: true,
            enabled: idle,
            selected: isOpen,
            label: isOpen && revealed != null
                ? 'Gift box ${i + 1}: ${revealed.label}'
                : 'Gift box ${i + 1} of $count. Open',
            excludeSemantics: true,
            onTap: idle ? () => _openBox(i) : null,
            child: GestureDetector(
              key: ValueKey('tappd-giftbox-$i'),
              behavior: HitTestBehavior.opaque,
              onTap: idle ? () => _openBox(i) : null,
              child: boxWidget,
            ),
          ),
          if (isOpen && revealed != null)
            FadeTransition(
                opacity: labelOpacity,
                child: badge
                    ? _GiftBadge(
                        label: revealed.label,
                        code: c['showCode'] == true ? revealed.code : null,
                        background: _color(c['revealBackground'], _ink),
                        color: _color(c['revealTextColor'], const Color(0xFFFFFFFF)),
                        width: size + gap,
                      )
                    : Semantics(
                        liveRegion: true,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: SizedBox(
                            width: size + gap,
                            child: Text(
                              revealed.label,
                              maxLines: 2,
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: labelColor),
                            ),
                          ),
                        ),
                      ),
            ),
        ]),
      ),
    );
  }
}

class _GiftBadge extends StatefulWidget {
  const _GiftBadge({
    required this.label,
    required this.code,
    required this.background,
    required this.color,
    required this.width,
  });
  final String label;
  final String? code;
  final Color background;
  final Color color;
  final double width;

  @override
  State<_GiftBadge> createState() => _GiftBadgeState();
}

class _GiftBadgeState extends State<_GiftBadge> with _CopyState {
  @override
  Widget build(BuildContext context) {
    final code = widget.code;
    return Semantics(
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.only(top: 6),
        constraints: BoxConstraints(maxWidth: widget.width),
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 10),
        decoration: BoxDecoration(color: widget.background, borderRadius: BorderRadius.circular(10)),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(widget.label,
              maxLines: 2,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: widget.color)),
          if (code != null)
            Semantics(
              button: true,
              label: copied ? 'Copied' : 'Code $code. Copy',
              excludeSemantics: true,
              child: GestureDetector(
                onTap: () => copy(code),
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(copied ? 'Copied' : code,
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 1, color: widget.color)),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}
