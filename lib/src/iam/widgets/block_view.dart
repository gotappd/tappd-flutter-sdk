// In-app message blocks. Port of the React Native SDK's BlockRenderer.tsx.
// Uses package:flutter/widgets.dart only, so it works with or without
// Material in the host app.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../iam_games.dart';
import '../iam_util.dart';
import 'game_blocks.dart';
import 'html_block.dart';

const Color _rnBlue = Color(0xFF007AFF);
const Color _textDefault = Color(0xFF333333);
const Color _borderDefault = Color(0xFFCCCCCC);

/// Callbacks blocks use, provided once per message.
class IamBlockActions extends InheritedWidget {
  const IamBlockActions({
    super.key,
    required this.onButtonClick,
    required this.onFormSubmit,
    required this.onOpenLink,
    this.htmlBuilder,
    required super.child,
  });

  /// A button tap: link, label and its `action` config.
  final void Function(String link, String text, Map<String, dynamic>? action) onButtonClick;

  /// A form submit: answers and the form's `submitAction`.
  final void Function(Map<String, dynamic> data, Object? submitAction) onFormSubmit;

  /// An image link (opens without counting as a message click).
  final void Function(String link) onOpenLink;

  /// Replaces the HTML block renderer (tests, or apps without a web view).
  final IamHtmlBuilder? htmlBuilder;

  static IamBlockActions? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<IamBlockActions>();

  @override
  bool updateShouldNotify(IamBlockActions oldWidget) => false;
}

EdgeInsets _edge(Map<String, dynamic> c, String prefix) {
  final all = spacingPx(c[prefix]) ?? 0;
  double side(String s) => spacingPx(c['$prefix$s']) ?? all;
  return EdgeInsets.fromLTRB(side('Left'), side('Top'), side('Right'), side('Bottom'));
}

EdgeInsets paddingOf(Map<String, dynamic> c) => _edge(c, 'padding');
EdgeInsets marginOf(Map<String, dynamic> c) => _edge(c, 'margin');

CrossAxisAlignment crossFor(Object? alignment) {
  switch (alignment) {
    case 'center':
      return CrossAxisAlignment.center;
    case 'right':
      return CrossAxisAlignment.end;
    case 'full':
      return CrossAxisAlignment.stretch;
    default:
      return CrossAxisAlignment.start;
  }
}

TextAlign textAlignFor(Object? alignment) {
  switch (alignment) {
    case 'center':
      return TextAlign.center;
    case 'right':
      return TextAlign.right;
    case 'justify':
      return TextAlign.justify;
    default:
      return TextAlign.left;
  }
}

/// RN `blockContainer` (marginVertical 4) plus the block's own spacing.
Widget _spaced(Map<String, dynamic> cfg, Widget child, {CrossAxisAlignment? cross}) {
  final margin = marginOf(cfg);
  return Padding(
    padding: EdgeInsets.fromLTRB(margin.left, margin.top + 4, margin.right, margin.bottom + 4),
    child: Padding(
      padding: paddingOf(cfg),
      child: cross == null
          ? child
          : Column(crossAxisAlignment: cross, mainAxisSize: MainAxisSize.min, children: [child]),
    ),
  );
}

/// Renders one block of an in-app message.
class IamBlockView extends StatelessWidget {
  const IamBlockView({super.key, required this.block, this.inPinnedStack = false, this.htmlFillViewport = false});

  final Map<String, dynamic> block;

  /// Pinned rows drop their own margins (the stack handles the offset).
  final bool inPinnedStack;

  /// A sole full HTML document fills the screen.
  final bool htmlFillViewport;

  @override
  Widget build(BuildContext context) {
    final type = block['type'];
    final config = asMap(block['config']);
    final cfg = asMap(config[type]);
    switch (type) {
      case 'image':
        return _ImageBlock(cfg: cfg);
      case 'text':
        return _TextBlock(cfg: cfg);
      case 'button':
        return _ButtonBlock(cfg: cfg);
      case 'html':
        return IamHtmlBlock(cfg: cfg, fillViewport: htmlFillViewport);
      case 'row':
        return _RowBlock(row: cfg, inPinnedStack: inPinnedStack);
      case 'form':
        return _FormBlock(cfg: cfg);
      case 'input':
        return _InputBlock(field: cfg);
      case 'spacer':
        return _SpacerBlock(cfg: cfg);
      case 'countdown':
        return _CountdownBlock(cfg: cfg, blockId: '${block['id']}');
      case 'wheel':
      case 'scratch':
      case 'giftbox':
        return buildIamGameBlock(block);
      default:
        return const SizedBox.shrink();
    }
  }
}

// ---------------------------------------------------------------------------
// Image
// ---------------------------------------------------------------------------

class _ImageBlock extends StatelessWidget {
  const _ImageBlock({required this.cfg});
  final Map<String, dynamic> cfg;

  @override
  Widget build(BuildContext context) {
    final url = asString(cfg['url'])?.trim();
    if (url == null || url.isEmpty) return const SizedBox.shrink();
    final alignment = cfg['alignment'] ?? 'left';
    final isFull = alignment == 'full';
    final shape = cfg['shape'];
    final squareCrop = imageShapeIsSquareCrop(shape);
    final corners = imageShapeCorners(shape);
    final borderWidth = spacingPx(cfg['borderWidth']) ?? 0;
    final link = asString(cfg['link'])?.trim() ?? '';

    return _spaced(
      cfg,
      LayoutBuilder(builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        final width = isFull && cssLength(cfg['width'], maxW) == null ? maxW : cssLength(cfg['width'], maxW);
        final height = cssLength(cfg['height'], double.infinity);
        Widget image = Image.network(
          url,
          width: width,
          height: height ?? (squareCrop && width != null ? width : null),
          fit: isFull || squareCrop ? BoxFit.cover : BoxFit.contain,
          semanticLabel: asString(cfg['alt']),
          errorBuilder: (_, __, ___) => Container(
            width: double.infinity,
            constraints: const BoxConstraints(minHeight: 80),
            alignment: Alignment.center,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFF3F4F6),
              border: Border.all(color: const Color(0xFFE5E7EB)),
              borderRadius: BorderRadius.circular(4),
            ),
            child: const Text('Image unavailable', style: TextStyle(fontSize: 12, color: Color(0xFF6B7280))),
          ),
        );
        if (squareCrop && width == null) image = AspectRatio(aspectRatio: 1, child: image);
        if (corners != null || borderWidth > 0) {
          // Capture the image now: `image` is reassigned to this builder below.
          final inner = image;
          image = LayoutBuilder(builder: (context, c) {
            final w = width ?? c.maxWidth;
            final h = height ?? (squareCrop ? w : w);
            final fitted = corners == null ? null : fitImageCorners(corners, w, h);
            final radius = fitted == null
                ? BorderRadius.zero
                : BorderRadius.only(
                    topLeft: Radius.circular(fitted.topLeft),
                    topRight: Radius.circular(fitted.topRight),
                    bottomRight: Radius.circular(fitted.bottomRight),
                    bottomLeft: Radius.circular(fitted.bottomLeft),
                  );
            return Container(
              foregroundDecoration: borderWidth > 0
                  ? BoxDecoration(
                      borderRadius: radius,
                      border: Border.all(width: borderWidth, color: parseColor(cfg['borderColor']) ?? const Color(0xFFE5E7EB)),
                    )
                  : null,
              child: ClipRRect(borderRadius: radius, child: inner),
            );
          });
        }
        if (RegExp(r'^https?://', caseSensitive: false).hasMatch(link)) {
          image = GestureDetector(
            onTap: () => IamBlockActions.of(context)?.onOpenLink(link),
            child: Semantics(link: true, child: image),
          );
        }
        return Column(
          crossAxisAlignment: crossFor(alignment),
          mainAxisSize: MainAxisSize.min,
          children: [ConstrainedBox(constraints: BoxConstraints(maxWidth: maxW), child: image)],
        );
      }),
    );
  }
}

// ---------------------------------------------------------------------------
// Text
// ---------------------------------------------------------------------------

class _TextBlock extends StatelessWidget {
  const _TextBlock({required this.cfg});
  final Map<String, dynamic> cfg;

  @override
  Widget build(BuildContext context) {
    final raw = asString(cfg['content']);
    if (raw == null) return const SizedBox.shrink();
    final game = IamGameScope.of(context);
    final content = game != null ? game.fill(raw) : raw;
    if (content.isEmpty) return const SizedBox.shrink();
    final alignment = cfg['alignment'] ?? 'left';
    return _spaced(
      cfg,
      SizedBox(
        width: double.infinity,
        child: Text(
          content,
          textAlign: textAlignFor(alignment),
          style: TextStyle(
            fontSize: parseFontSize(cfg['fontSize']),
            fontWeight: cfg['fontWeight'] == 'bold' ? FontWeight.bold : FontWeight.normal,
            color: parseColor(cfg['color']) ?? _textDefault,
            height: 1.3,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Button
// ---------------------------------------------------------------------------

/// A tappable box with RN TouchableOpacity feedback.
class IamPressable extends StatefulWidget {
  const IamPressable({super.key, required this.child, this.onTap, this.enabled = true, this.semanticsLabel});
  final Widget child;
  final VoidCallback? onTap;
  final bool enabled;
  final String? semanticsLabel;

  @override
  State<IamPressable> createState() => _IamPressableState();
}

class _IamPressableState extends State<IamPressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && widget.onTap != null;
    return Semantics(
      button: true,
      enabled: active,
      label: widget.semanticsLabel,
      excludeSemantics: widget.semanticsLabel != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: active ? (_) => setState(() => _down = true) : null,
        onTapCancel: active ? () => setState(() => _down = false) : null,
        onTapUp: active ? (_) => setState(() => _down = false) : null,
        onTap: active ? widget.onTap : null,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 100),
          opacity: !widget.enabled ? 0.6 : (_down ? 0.8 : 1),
          child: widget.child,
        ),
      ),
    );
  }
}

class _ButtonBlock extends StatefulWidget {
  const _ButtonBlock({required this.cfg});
  final Map<String, dynamic> cfg;

  @override
  State<_ButtonBlock> createState() => _ButtonBlockState();
}

class _ButtonBlockState extends State<_ButtonBlock> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.cfg;
    final text = asString(cfg['text']);
    if (text == null) return const SizedBox.shrink();
    final game = IamGameScope.of(context);
    final action = cfg['action'] is Map ? asMap(cfg['action']) : null;
    final actionType = action?['type'];
    final isGameAction = actionType == 'play_game' || actionType == 'copy_code';
    final label = _copied ? 'Copied' : (game != null ? game.fill(text) : text);
    final revealedCode =
        game != null && game.state.phase == IamGamePhase.revealed ? (game.state.result?.code ?? '') : '';
    final disabled = game != null &&
        ((actionType == 'play_game' && (game.state.phase != IamGamePhase.idle || game.game == null)) ||
            (actionType == 'copy_code' && revealedCode.isEmpty));
    final alignment = cfg['alignment'] ?? 'left';

    void onTap() {
      final link = asString(cfg['link']) ?? '#';
      if (isGameAction) {
        if (game == null) return;
        game.track('clicked', {'buttonText': label, 'buttonLink': link, 'actionType': actionType});
        if (actionType == 'play_game') {
          game.start();
        } else if (revealedCode.isNotEmpty) {
          copyGameCode(revealedCode).then((ok) {
            if (!ok || !mounted) return;
            setState(() => _copied = true);
            _timer?.cancel();
            _timer = Timer(const Duration(seconds: 2), () {
              if (mounted) setState(() => _copied = false);
            });
          });
        }
        return;
      }
      IamBlockActions.of(context)?.onButtonClick(link, text, action);
    }

    return _spaced(
      cfg,
      LayoutBuilder(builder: (context, c) {
        final width = alignment == 'full' ? c.maxWidth : cssLength(cfg['width'], c.maxWidth);
        return Column(
          crossAxisAlignment: crossFor(alignment),
          mainAxisSize: MainAxisSize.min,
          children: [
            IamPressable(
              enabled: !disabled,
              onTap: onTap,
              semanticsLabel: label,
              child: Container(
                width: width,
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 20),
                decoration: BoxDecoration(
                  color: parseColor(cfg['backgroundColor']) ?? _rnBlue,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: parseColor(cfg['textColor']) ?? const Color(0xFFFFFFFF),
                  ),
                ),
              ),
            ),
          ],
        );
      }),
    );
  }
}

// ---------------------------------------------------------------------------
// Row
// ---------------------------------------------------------------------------

class _RowBlock extends StatelessWidget {
  const _RowBlock({required this.row, required this.inPinnedStack});
  final Map<String, dynamic> row;
  final bool inPinnedStack;

  @override
  Widget build(BuildContext context) {
    final cells = asList(row['cells']);
    if (cells.isEmpty) return const SizedBox.shrink();
    final gap = spacingPx(row['gap']) ?? 8;
    final margin = inPinnedStack ? EdgeInsets.zero : marginOf(row);
    final bw = spacingPx(row['borderWidth']);
    final border = bw != null && bw > 0 && row['borderStyle'] != 'none'
        ? Border.all(width: bw, color: parseColor(row['borderColor']) ?? _borderDefault)
        : null;
    final children = <Widget>[];
    for (var i = 0; i < cells.length; i++) {
      if (i > 0) children.add(SizedBox(width: gap));
      final blocks = asList(cells[i]).map(asMap).toList()
        ..sort((a, b) => (spacingPx(a['order']) ?? 0).compareTo(spacingPx(b['order']) ?? 0));
      children.add(Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [for (final b in blocks) IamBlockView(block: b)],
        ),
      ));
    }
    return Padding(
      padding: margin,
      child: Container(
        padding: paddingOf(row),
        decoration: BoxDecoration(
          color: parseColor(row['backgroundColor']),
          border: border,
          borderRadius: BorderRadius.circular(spacingPx(row['borderRadius']) ?? 0),
        ),
        child: IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: children),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Spacer
// ---------------------------------------------------------------------------

class _SpacerBlock extends StatelessWidget {
  const _SpacerBlock({required this.cfg});
  final Map<String, dynamic> cfg;

  @override
  Widget build(BuildContext context) {
    final h = spacingPx(cfg['height']) ?? 16;
    final divider = isTrue(cfg['showDivider']);
    return Padding(
      padding: marginOf(cfg),
      child: Container(
        width: double.infinity,
        padding: paddingOf(cfg),
        constraints: BoxConstraints(minHeight: divider ? math.max(h, 8) : h),
        color: parseColor(cfg['backgroundColor']),
        alignment: Alignment.center,
        child: divider ? Container(height: 0.5, color: const Color(0x1F000000)) : null,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Countdown
// ---------------------------------------------------------------------------

class _CountdownBlock extends StatefulWidget {
  const _CountdownBlock({required this.cfg, required this.blockId});
  final Map<String, dynamic> cfg;
  final String blockId;

  @override
  State<_CountdownBlock> createState() => _CountdownBlockState();
}

class _CountdownBlockState extends State<_CountdownBlock> {
  late final int? _endsAt = resolveCountdownEnd(widget.cfg, widget.blockId, DateTime.now().millisecondsSinceEpoch);
  Timer? _timer;
  int _now = DateTime.now().millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    final end = _endsAt;
    if (end != null && _now < end) {
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        final current = DateTime.now().millisecondsSinceEpoch;
        setState(() => _now = current);
        if (current >= end) t.cancel();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static const _sizes = {
    'sm': (digit: 18.0, label: 9.0, pad: 6.0, min: 38.0, gap: 4.0),
    'md': (digit: 26.0, label: 10.0, pad: 8.0, min: 52.0, gap: 6.0),
    'lg': (digit: 36.0, label: 11.0, pad: 10.0, min: 68.0, gap: 8.0),
  };

  @override
  Widget build(BuildContext context) {
    final cfg = widget.cfg;
    final end = _endsAt;
    if (end == null) return const SizedBox.shrink();
    final remaining = end - _now;
    final behavior = cfg['expiredBehavior'] ?? 'text';
    final align = cfg['alignment'] == 'left'
        ? CrossAxisAlignment.start
        : cfg['alignment'] == 'right'
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.center;
    final digitColor = parseColor(cfg['digitColor']) ?? const Color(0xFF111827);
    if (remaining <= 0 && behavior == 'hide') return const SizedBox.shrink();
    Widget body;
    if (remaining <= 0 && behavior != 'zero') {
      body = Text(asString(cfg['expiredText']) ?? 'This offer has ended',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: digitColor));
    } else {
      final size = _sizes[cfg['size']] ?? _sizes['md']!;
      final plain = cfg['variant'] == 'plain';
      final parts = countdownParts(remaining, cfg);
      final digitStyle = TextStyle(
        fontSize: size.digit,
        height: 1.15,
        color: digitColor,
        fontWeight: FontWeight.w700,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      final items = <Widget>[];
      for (var i = 0; i < parts.length; i++) {
        if (plain && i > 0) items.add(Text(':', style: digitStyle));
        items.add(Container(
          constraints: plain ? null : BoxConstraints(minWidth: size.min),
          padding: plain ? null : EdgeInsets.all(size.pad),
          decoration: plain
              ? null
              : BoxDecoration(
                  color: parseColor(cfg['boxColor']) ?? const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(10)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(parts[i].value, style: digitStyle),
            if (cfg['showLabels'] != false)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(parts[i].label,
                    style: TextStyle(fontSize: size.label, color: parseColor(cfg['labelColor']) ?? const Color(0xFF6B7280))),
              ),
          ]),
        ));
      }
      body = Semantics(
        label: countdownSpokenText(parts),
        excludeSemantics: true,
        child: Wrap(spacing: size.gap, runSpacing: size.gap, alignment: WrapAlignment.center, children: items),
      );
    }
    return Padding(
      padding: marginOf(cfg),
      child: Padding(
        padding: paddingOf(cfg),
        child: SizedBox(
          width: double.infinity,
          child: Column(crossAxisAlignment: align, mainAxisSize: MainAxisSize.min, children: [body]),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Forms
// ---------------------------------------------------------------------------

bool _fieldIsPii(Map<String, dynamic> f) => isTrue(f['pii']) || f['type'] == 'email' || f['type'] == 'tel';

class _FormBlock extends StatefulWidget {
  const _FormBlock({required this.cfg});
  final Map<String, dynamic> cfg;

  @override
  State<_FormBlock> createState() => _FormBlockState();
}

class _FormBlockState extends State<_FormBlock> {
  late final Map<String, String> _values = {
    for (final f in asList(widget.cfg['fields']).map(asMap)) '${f['name']}': f['defaultValue']?.toString() ?? '',
  };
  bool _submitted = false;
  String? _error;

  List<Map<String, dynamic>> get _fields => asList(widget.cfg['fields']).map(asMap).toList();

  void _submit() {
    final cfg = widget.cfg;
    final consentId = asString(cfg['consentFieldId']);
    if (consentId != null && _fields.any(_fieldIsPii)) {
      final consent = _fields.where((f) => '${f['id']}' == consentId).firstOrNull;
      if (consent != null && consent['type'] == 'checkbox' && _values['${consent['name']}'] != 'true') {
        setState(() => _error = 'Tick the box to continue.');
        return;
      }
    }
    for (final f in _fields) {
      if (isTrue(f['required']) && (_values['${f['name']}'] ?? '').trim().isEmpty) {
        setState(() => _error = 'Fill in ${f['label'] ?? 'the required fields'}.');
        return;
      }
    }
    setState(() {
      _error = null;
      _submitted = true;
    });
    IamBlockActions.of(context)?.onFormSubmit(Map<String, dynamic>.of(_values), cfg['submitAction']);
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.cfg;
    if (_fields.isEmpty) return const SizedBox.shrink();
    final submitAlign = cfg['submitButtonAlignment'] ?? cfg['alignment'] ?? 'left';
    final inner = paddingOf(cfg);
    return Padding(
      padding: marginOf(cfg),
      child: Padding(
        padding: inner == EdgeInsets.zero ? const EdgeInsets.all(8) : inner,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (asString(cfg['privacyNoticeHtml']) != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(htmlToPlainText(cfg['privacyNoticeHtml'].toString()),
                    style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280))),
              ),
            for (final f in _fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                  if (f['type'] != 'checkbox')
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('${f['label'] ?? ''}', style: const TextStyle(fontSize: 14, color: _textDefault)),
                    ),
                  IamFieldEditor(
                    field: f,
                    value: _values['${f['name']}'] ?? '',
                    onChanged: (v) => setState(() => _values['${f['name']}'] = v),
                  ),
                ]),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_error!, style: const TextStyle(fontSize: 13, color: Color(0xFFB91C1C))),
              ),
            LayoutBuilder(builder: (context, c) {
              final width = submitAlign == 'full' ? c.maxWidth : cssLength(cfg['submitButtonWidth'], c.maxWidth);
              return Column(
                crossAxisAlignment: crossFor(submitAlign),
                mainAxisSize: MainAxisSize.min,
                children: [
                  IamPressable(
                    onTap: _submitted ? null : _submit,
                    enabled: !_submitted,
                    child: Container(
                      width: width,
                      margin: const EdgeInsets.only(top: 8),
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 20),
                      decoration: BoxDecoration(
                        color: parseColor(cfg['submitButtonBackgroundColor']) ?? _rnBlue,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        asString(cfg['submitButtonText']) ?? 'Submit',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: parseColor(cfg['submitButtonTextColor']) ?? const Color(0xFFFFFFFF)),
                      ),
                    ),
                  ),
                ],
              );
            }),
          ],
        ),
      ),
    );
  }
}

class _InputBlock extends StatefulWidget {
  const _InputBlock({required this.field});
  final Map<String, dynamic> field;

  @override
  State<_InputBlock> createState() => _InputBlockState();
}

class _InputBlockState extends State<_InputBlock> {
  late String _value = widget.field['defaultValue']?.toString() ?? '';

  @override
  Widget build(BuildContext context) {
    final f = widget.field;
    if (f.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: marginOf(f).add(paddingOf(f)).add(const EdgeInsets.only(bottom: 12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        if (f['type'] != 'checkbox')
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text('${f['label'] ?? ''}', style: const TextStyle(fontSize: 14, color: _textDefault)),
          ),
        IamFieldEditor(field: f, value: _value, onChanged: (v) => setState(() => _value = v)),
      ]),
    );
  }
}

/// One form field: text, email, tel, number, date, textarea, select, radio,
/// checkbox, checkbox_group or multiselect.
class IamFieldEditor extends StatelessWidget {
  const IamFieldEditor({super.key, required this.field, required this.value, required this.onChanged});
  final Map<String, dynamic> field;
  final String value;
  final ValueChanged<String> onChanged;

  static const int _selectChipMax = 8;

  List<String> get _options => asList(field['options']).map((o) => '$o').toList();

  @override
  Widget build(BuildContext context) {
    final type = field['type'];
    final options = _options;
    if (type == 'checkbox') {
      final checked = value == 'true';
      return _CheckRow(label: '${field['label'] ?? ''}', checked: checked, onTap: () => onChanged(checked ? 'false' : 'true'));
    }
    if (type == 'radio' && options.isNotEmpty) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final o in options) _CheckRow(label: o, checked: value == o, round: true, onTap: () => onChanged(o)),
      ]);
    }
    if ((type == 'checkbox_group' || type == 'multiselect') && options.isNotEmpty) {
      final selected = value.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toSet();
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final o in options)
          _CheckRow(
            label: o,
            checked: selected.contains(o),
            onTap: () {
              final next = {...selected};
              if (!next.remove(o)) next.add(o);
              onChanged(next.join(','));
            },
          ),
      ]);
    }
    if (type == 'select' && options.isNotEmpty) {
      if (options.length <= _selectChipMax) {
        return Wrap(spacing: 8, runSpacing: 8, children: [
          for (final o in options)
            IamPressable(
              onTap: () => onChanged(o),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: value == o ? _rnBlue : null,
                  border: Border.all(color: value == o ? _rnBlue : _borderDefault),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(o, style: TextStyle(color: value == o ? const Color(0xFFFFFFFF) : _textDefault)),
              ),
            ),
        ]);
      }
      return _SelectField(field: field, value: value, onChanged: onChanged, options: options);
    }
    if (type == 'date') {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        IamTextInput(
          value: value,
          placeholder: asString(field['placeholder']) ?? 'YYYY-MM-DD',
          keyboardType: TextInputType.datetime,
          onChanged: onChanged,
        ),
        IamPressable(
          onTap: () => onChanged(DateTime.now().toIso8601String().substring(0, 10)),
          child: const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Use today', style: TextStyle(fontSize: 13, color: _rnBlue)),
          ),
        ),
      ]);
    }
    return IamTextInput(
      value: value,
      placeholder: asString(field['placeholder']),
      multiline: type == 'textarea',
      keyboardType: type == 'email'
          ? TextInputType.emailAddress
          : type == 'number'
              ? TextInputType.number
              : type == 'tel'
                  ? TextInputType.phone
                  : type == 'textarea'
                      ? TextInputType.multiline
                      : TextInputType.text,
      onChanged: onChanged,
    );
  }
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({required this.label, required this.checked, required this.onTap, this.round = false});
  final String label;
  final bool checked;
  final bool round;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      checked: checked,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(children: [
            Container(
              width: 20,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: !round && checked ? _rnBlue : null,
                border: Border.all(width: 2, color: checked ? _rnBlue : const Color(0xFF999999)),
                borderRadius: BorderRadius.circular(round ? 10 : 4),
              ),
              child: round && checked
                  ? Container(width: 10, height: 10, decoration: const BoxDecoration(color: _rnBlue, shape: BoxShape.circle))
                  : null,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(label, style: const TextStyle(fontSize: 14, color: _textDefault))),
          ]),
        ),
      ),
    );
  }
}

class _SelectField extends StatefulWidget {
  const _SelectField({required this.field, required this.value, required this.onChanged, required this.options});
  final Map<String, dynamic> field;
  final String value;
  final ValueChanged<String> onChanged;
  final List<String> options;

  @override
  State<_SelectField> createState() => _SelectFieldState();
}

class _SelectFieldState extends State<_SelectField> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final trigger = IamPressable(
      onTap: () => setState(() => _open = !_open),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFFFF),
          border: Border.all(color: _borderDefault),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          widget.value.isNotEmpty ? widget.value : (asString(widget.field['placeholder']) ?? 'Choose…'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14, color: _textDefault),
        ),
      ),
    );
    if (!_open) return trigger;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      trigger,
      Container(
        margin: const EdgeInsets.only(top: 4),
        constraints: const BoxConstraints(maxHeight: 240),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFFFF),
          border: Border.all(color: const Color(0xFFE5E5E5)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
          for (final o in widget.options)
            IamPressable(
              onTap: () {
                widget.onChanged(o);
                setState(() => _open = false);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                child: Text(o,
                    style: TextStyle(
                      fontSize: 16,
                      color: o == widget.value ? _rnBlue : _textDefault,
                      fontWeight: o == widget.value ? FontWeight.w600 : FontWeight.normal,
                    )),
              ),
            ),
        ]),
      ),
    ]);
  }
}

/// A bordered text input built on EditableText (no Material needed).
class IamTextInput extends StatefulWidget {
  const IamTextInput({
    super.key,
    required this.value,
    required this.onChanged,
    this.placeholder,
    this.multiline = false,
    this.keyboardType = TextInputType.text,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final String? placeholder;
  final bool multiline;
  final TextInputType keyboardType;

  @override
  State<IamTextInput> createState() => _IamTextInputState();
}

class _IamTextInputState extends State<IamTextInput> {
  late final TextEditingController _controller = TextEditingController(text: widget.value);
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      if (_controller.text != widget.value) widget.onChanged(_controller.text);
      setState(() {});
    });
    _focus.addListener(() => setState(() {}));
  }

  @override
  void didUpdateWidget(IamTextInput old) {
    super.didUpdateWidget(old);
    if (widget.value != _controller.text) _controller.text = widget.value;
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(fontSize: 14, color: Color(0xFF111111));
    return GestureDetector(
      onTap: () => _focus.requestFocus(),
      child: Container(
        padding: const EdgeInsets.all(10),
        constraints: BoxConstraints(minHeight: widget.multiline ? 80 : 0),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFFFF),
          border: Border.all(color: _focus.hasFocus ? _rnBlue : _borderDefault),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Stack(children: [
          if (_controller.text.isEmpty && widget.placeholder != null)
            IgnorePointer(child: Text(widget.placeholder!, style: style.copyWith(color: const Color(0xFF9CA3AF)))),
          EditableText(
            controller: _controller,
            focusNode: _focus,
            style: style,
            cursorColor: _rnBlue,
            backgroundCursorColor: const Color(0xFF9CA3AF),
            keyboardType: widget.keyboardType,
            maxLines: widget.multiline ? null : 1,
            minLines: widget.multiline ? 3 : null,
            textInputAction: widget.multiline ? TextInputAction.newline : TextInputAction.done,
            inputFormatters: widget.keyboardType == TextInputType.number
                ? [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,-]'))]
                : null,
          ),
        ]),
      ),
    );
  }
}
