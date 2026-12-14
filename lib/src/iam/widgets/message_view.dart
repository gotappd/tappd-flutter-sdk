// In-app message layouts: modal / popup, full screen, banner and
// notification toast. Port of the React Native SDK's MessageRenderer.tsx.

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../iam_games.dart';
import '../iam_util.dart';
import 'block_view.dart';
import 'html_block.dart';

/// How a message was closed, recorded as `closeSource`.
typedef IamDismiss = void Function(String closeSource);

/// Draws one in-app message. [TappdInAppMessageHost] uses it; you can too,
/// with your own callbacks.
class IamMessageView extends StatelessWidget {
  const IamMessageView({
    super.key,
    required this.message,
    required this.pageIndex,
    required this.onDismiss,
    required this.onNavigatePage,
    required this.onButtonClick,
    required this.onFormSubmit,
    required this.onOpenLink,
    this.game,
    this.htmlBuilder,
    this.textStyle,
  });

  final Map<String, dynamic> message;
  final int pageIndex;
  final IamDismiss onDismiss;
  final ValueChanged<int> onNavigatePage;
  final void Function(String link, String text, Map<String, dynamic>? action) onButtonClick;
  final void Function(Map<String, dynamic> data, Object? submitAction) onFormSubmit;
  final void Function(String link) onOpenLink;
  final IamGameController? game;
  final IamHtmlBuilder? htmlBuilder;

  /// Base text style (font family, color). Blocks set their own size and color.
  final TextStyle? textStyle;

  Map<String, dynamic> get config => asMap(message['config']);

  @override
  Widget build(BuildContext context) {
    final type = effectiveMessageType(config);
    final args = _LayoutArgs(
      config: config,
      pageIndex: pageIndex,
      onDismiss: onDismiss,
      onNavigatePage: onNavigatePage,
    );
    Widget layout;
    switch (type) {
      case 'banner':
        layout = _BannerLayout(args: args);
        break;
      case 'full_screen':
        layout = _FullScreenLayout(args: args);
        break;
      case 'notification':
        layout = _NotificationLayout(args: args);
        break;
      default:
        layout = _ModalLayout(args: args);
    }
    layout = IamBlockActions(
      onButtonClick: onButtonClick,
      onFormSubmit: onFormSubmit,
      onOpenLink: onOpenLink,
      htmlBuilder: htmlBuilder,
      child: layout,
    );
    final g = game;
    if (g != null) layout = IamGameScope(controller: g, child: layout);
    // The host sits above the app's navigator, where there's no Material text
    // style: without this, text falls back to Flutter's debug style.
    // Its own accessibility node; modal layouts are announced as a screen.
    final modal = type != 'banner' && type != 'notification';
    layout = Semantics(
      container: true,
      explicitChildNodes: true,
      scopesRoute: modal,
      namesRoute: modal,
      label: modal ? 'Message' : null,
      child: layout,
    );
    return DefaultTextStyle(
      style: textStyle ??
          const TextStyle(
            fontSize: 14,
            color: Color(0xFF333333),
            fontWeight: FontWeight.normal,
            decoration: TextDecoration.none,
          ),
      child: layout,
    );
  }
}

class _LayoutArgs {
  const _LayoutArgs({
    required this.config,
    required this.pageIndex,
    required this.onDismiss,
    required this.onNavigatePage,
  });
  final Map<String, dynamic> config;
  final int pageIndex;
  final IamDismiss onDismiss;
  final ValueChanged<int> onNavigatePage;

  List<Map<String, dynamic>> get blocks => blocksForPage(config, pageIndex);
  int get pages => pageCount(config);
  bool get dismissible => config['dismissible'] != false;
  bool get showNav => pages > 1 && config['showNavigationButtons'] != false;
  Map<String, dynamic> get surface => mergePageSurfaceSettings(config, pageIndex);
  Map<String, dynamic> get container => asMap(config['containerSettings']);
}

// ---------------------------------------------------------------------------
// Shared pieces
// ---------------------------------------------------------------------------

class _CloseButton extends StatelessWidget {
  const _CloseButton({required this.config, required this.onTap});
  final Map<String, dynamic> config;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final style = closeButtonStyle(config);
    final p = style.position;
    final fontSize = (style.size * 0.85).floorToDouble();
    return Positioned(
      top: p.contains('top') ? iamCloseButtonInset : null,
      bottom: p.contains('bottom') ? iamCloseButtonInset : null,
      left: p.contains('left') ? iamCloseButtonInset : null,
      right: p.contains('right') ? iamCloseButtonInset : null,
      child: IamPressable(
        onTap: onTap,
        semanticsLabel: 'Close',
        child: SizedBox(
          width: style.size,
          height: style.size,
          child: Center(
            child: Text('×', style: TextStyle(fontSize: fontSize, height: 1, color: style.color)),
          ),
        ),
      ),
    );
  }
}

/// Swipe left/right to change page.
class _Swipe extends StatelessWidget {
  const _Swipe({required this.args, required this.child});
  final _LayoutArgs args;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (args.pages <= 1) return child;
    double dx = 0;
    return GestureDetector(
      onHorizontalDragStart: (_) => dx = 0,
      onHorizontalDragUpdate: (d) => dx += d.delta.dx,
      onHorizontalDragEnd: (_) {
        if (dx.abs() < 48) return;
        if (dx < 0 && args.pageIndex < args.pages - 1) args.onNavigatePage(args.pageIndex + 1);
        if (dx > 0 && args.pageIndex > 0) args.onNavigatePage(args.pageIndex - 1);
      },
      child: child,
    );
  }
}

class _PageNav extends StatelessWidget {
  const _PageNav({required this.args, this.divider = true});
  final _LayoutArgs args;
  final bool divider;

  Widget _button(String label, bool enabled, VoidCallback onTap) => IamPressable(
        enabled: enabled,
        onTap: enabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: enabled ? const Color(0xFF007AFF) : const Color(0xFFCCCCCC),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: enabled ? const Color(0xFFFFFFFF) : const Color(0xFF666666))),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final i = args.pageIndex;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: divider
          ? const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFE0E0E0))))
          : null,
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        _button('← Previous', i > 0, () => args.onNavigatePage(i - 1)),
        const SizedBox(width: 10),
        _button('Next →', i < args.pages - 1, () => args.onNavigatePage(i + 1)),
      ]),
    );
  }
}

EdgeInsets _pinnedInsets(List<Map<String, dynamic>> rows, bool top) {
  if (rows.isEmpty) return EdgeInsets.zero;
  final configs = rows.map((b) => asMap(asMap(b['config'])['row'])).toList();
  final mar = spacingPx(configs.first['margin']) ?? 0;
  final left = spacingPx(configs.first['marginLeft']) ?? mar;
  final right = spacingPx(configs.first['marginRight']) ?? mar;
  final edge = configs.map((r) => spacingPx(r[top ? 'marginTop' : 'marginBottom']) ?? mar).reduce(math.max);
  return EdgeInsets.fromLTRB(left, top ? edge : 0, right, top ? 0 : edge);
}

/// Pinned-top rows, the scrolling blocks, pinned-bottom rows.
class _Body extends StatelessWidget {
  const _Body({required this.blocks, this.maxHeight, this.expand = false});
  final List<Map<String, dynamic>> blocks;
  final double? maxHeight;

  /// Fill the height (full screen) instead of sizing to the content.
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final parts = partitionBlocksByRowPin(blocks);
    if (parts.pinnedTop.isEmpty && parts.pinnedBottom.isEmpty && isSoleFullHtmlDocumentBlock(parts.flow)) {
      return IamBlockView(block: parts.flow.first, htmlFillViewport: true);
    }
    Widget scroll = SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [for (final b in parts.flow) IamBlockView(block: b)],
      ),
    );
    scroll = expand ? Expanded(child: scroll) : Flexible(child: scroll);
    final column = Column(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (parts.pinnedTop.isNotEmpty)
          Padding(
            padding: _pinnedInsets(parts.pinnedTop, true),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final b in parts.pinnedTop) IamBlockView(block: b, inPinnedStack: true),
            ]),
          ),
        scroll,
        if (parts.pinnedBottom.isNotEmpty)
          Padding(
            padding: _pinnedInsets(parts.pinnedBottom, false),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final b in parts.pinnedBottom) IamBlockView(block: b, inPinnedStack: true),
            ]),
          ),
      ],
    );
    if (maxHeight == null) return column;
    return ConstrainedBox(constraints: BoxConstraints(maxHeight: maxHeight!), child: column);
  }
}

BoxDecoration _surfaceDecoration(_LayoutArgs args, {double radius = 0, bool border = true, Color fallback = const Color(0xFFFFFFFF)}) {
  final surface = args.surface;
  final image = surfaceBackgroundImage(surface);
  final cs = args.container;
  final bw = spacingPx(cs['borderWidth']);
  return BoxDecoration(
    color: surfaceColor(surface) ?? parseColor(args.config['backgroundColor']) ?? fallback,
    image: image == null ? null : DecorationImage(image: NetworkImage(image), fit: BoxFit.cover),
    borderRadius: BorderRadius.circular(radius),
    border: border && bw != null && cs['borderStyle'] != 'none'
        ? Border.all(width: bw, color: parseColor(cs['borderColor']) ?? const Color(0xFF000000))
        : null,
  );
}

const List<BoxShadow> _cardShadow = [BoxShadow(color: Color(0x1A000000), blurRadius: 8, offset: Offset(0, 2))];

/// Fade + scale in (modal) or slide in (notification), re-run per page.
class _Enter extends StatefulWidget {
  const _Enter({required this.child, required this.pageIndex, this.slideFrom, this.scale = true});
  final Widget child;
  final int pageIndex;
  final Offset? slideFrom;
  final bool scale;

  @override
  State<_Enter> createState() => _EnterState();
}

class _EnterState extends State<_Enter> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: iamEnterDuration)..forward();

  @override
  void didUpdateWidget(_Enter old) {
    super.didUpdateWidget(old);
    if (old.pageIndex != widget.pageIndex) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) == true) return widget.child;
    final slide = widget.slideFrom;
    if (slide != null) {
      final anim = CurvedAnimation(parent: _c, curve: Curves.easeOutBack);
      return SlideTransition(
        position: Tween<Offset>(begin: slide, end: Offset.zero).animate(anim),
        child: widget.child,
      );
    }
    final fade = CurvedAnimation(parent: _c, curve: Curves.easeOut);
    return FadeTransition(
      opacity: fade,
      child: widget.scale
          ? ScaleTransition(
              scale: Tween<double>(begin: iamModalScaleEnterStart, end: 1)
                  .animate(CurvedAnimation(parent: _c, curve: Curves.easeOutBack)),
              child: widget.child,
            )
          : widget.child,
    );
  }
}

// ---------------------------------------------------------------------------
// Modal and popup
// ---------------------------------------------------------------------------

class _ModalLayout extends StatelessWidget {
  const _ModalLayout({required this.args});
  final _LayoutArgs args;

  @override
  Widget build(BuildContext context) {
    final config = args.config;
    final blocks = args.blocks;
    final soleHtml = isSoleFullHtmlDocumentBlock(blocks);
    final mq = MediaQuery.of(context);
    final screen = mq.size;
    final pad = soleHtml ? 0.0 : viewportPadding(config);
    final overlay = config['overlay'] != false;
    final cs = args.container;
    final radius = soleHtml ? 0.0 : (spacingPx(cs['borderRadius']) ?? iamModalDefaultBorderRadius);
    final available = screen.width - pad * 2;
    final size = modalCardSize(config, available, screen.width);
    final cardPadding = soleHtml ? EdgeInsets.zero : EdgeInsets.all(spacingPx(cs['padding']) ?? 0);

    Widget card = Container(
      width: soleHtml ? screen.width : size.width,
      height: soleHtml ? screen.height : null,
      constraints: BoxConstraints(
        maxWidth: soleHtml ? screen.width : size.maxWidth,
        maxHeight: soleHtml ? screen.height : screen.height * 0.9,
      ),
      padding: cardPadding,
      clipBehavior: Clip.antiAlias,
      decoration: _surfaceDecoration(args, radius: radius, border: !soleHtml),
      child: Stack(children: [
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Flexible(child: _Body(blocks: blocks, maxHeight: soleHtml ? null : screen.height * 0.72, expand: soleHtml)),
          if (!soleHtml && args.showNav) _PageNav(args: args),
        ]),
        if (showCloseButton(config)) _CloseButton(config: config, onTap: () => args.onDismiss('close_button')),
      ]),
    );
    card = _Enter(pageIndex: args.pageIndex, child: _Swipe(args: args, child: card));

    return Stack(fit: StackFit.expand, children: [
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: args.dismissible ? () => args.onDismiss('overlay') : null,
        child: ColoredBox(
          color: overlay
              ? Color.fromRGBO(0, 0, 0, overlayOpacity(config))
              : const Color(0x00000000),
        ),
      ),
      Padding(
        padding: EdgeInsets.all(pad).add(EdgeInsets.only(bottom: mq.viewInsets.bottom)),
        child: Center(child: GestureDetector(excludeFromSemantics: true, onTap: () {}, child: card)),
      ),
    ]);
  }
}

// ---------------------------------------------------------------------------
// Full screen
// ---------------------------------------------------------------------------

class _FullScreenLayout extends StatelessWidget {
  const _FullScreenLayout({required this.args});
  final _LayoutArgs args;

  @override
  Widget build(BuildContext context) {
    final config = args.config;
    final blocks = args.blocks;
    final soleHtml = isSoleFullHtmlDocumentBlock(blocks);
    final cs = args.container;
    return _Enter(
      pageIndex: args.pageIndex,
      scale: false,
      child: _Swipe(
        args: args,
        child: Container(
          decoration: _surfaceDecoration(args, border: false),
          child: SafeArea(
            child: Stack(children: [
              Padding(
                padding: soleHtml ? EdgeInsets.zero : EdgeInsets.all(spacingPx(cs['padding']) ?? 0),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(child: _Body(blocks: blocks, expand: true)),
                  if (!soleHtml && args.showNav) _PageNav(args: args, divider: false),
                ]),
              ),
              if (showCloseButton(config)) _CloseButton(config: config, onTap: () => args.onDismiss('close_button')),
            ]),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Banner
// ---------------------------------------------------------------------------

class _BannerLayout extends StatelessWidget {
  const _BannerLayout({required this.args});
  final _LayoutArgs args;

  @override
  Widget build(BuildContext context) {
    final config = args.config;
    final position = (config['position'] ?? 'top').toString();
    final parts = partitionBlocksByRowPin(args.blocks);
    final edge = const BorderSide(color: Color(0xFFE0E0E0));
    final deco = _surfaceDecoration(args);
    final banner = Container(
      width: double.infinity,
      padding: const EdgeInsets.all(iamBannerOuterPadding),
      decoration: deco.copyWith(
        border: deco.border ??
            Border(top: position == 'bottom' ? edge : BorderSide.none, bottom: position == 'top' ? edge : BorderSide.none),
        boxShadow: _cardShadow,
      ),
      child: SafeArea(
        top: position == 'top',
        bottom: position == 'bottom',
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final b in parts.pinnedTop) IamBlockView(block: b, inPinnedStack: true),
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Expanded(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final b in parts.flow) IamBlockView(block: b),
              ]),
            ),
            if (args.dismissible)
              IamPressable(
                onTap: () => args.onDismiss('close_button'),
                semanticsLabel: 'Close',
                child: const Padding(
                  padding: EdgeInsets.only(left: 8, right: 4, top: 4, bottom: 4),
                  child: Text('×', style: TextStyle(fontSize: 24, height: 1, color: Color(0xFF666666))),
                ),
              ),
          ]),
          for (final b in parts.pinnedBottom) IamBlockView(block: b, inPinnedStack: true),
          if (args.showNav) _PageNav(args: args, divider: false),
        ]),
      ),
    );
    final positioned = _Enter(pageIndex: args.pageIndex, scale: false, child: _Swipe(args: args, child: banner));
    return Stack(children: [
      if (position == 'bottom')
        Positioned(left: 0, right: 0, bottom: 0, child: positioned)
      else if (position == 'center')
        Positioned.fill(child: Center(child: positioned))
      else
        Positioned(left: 0, right: 0, top: 0, child: positioned),
    ]);
  }
}

// ---------------------------------------------------------------------------
// Notification toast
// ---------------------------------------------------------------------------

class _NotificationLayout extends StatelessWidget {
  const _NotificationLayout({required this.args});
  final _LayoutArgs args;

  @override
  Widget build(BuildContext context) {
    final config = args.config;
    final cs = args.container;
    final position = (cs['notificationPosition'] ?? config['notificationPosition'] ?? 'top').toString();
    final direction = (cs['notificationAnimation'] ?? config['notificationAnimation'] ?? 'down').toString();
    final screen = MediaQuery.sizeOf(context);
    final horizontal = position == 'left' || position == 'right';
    final available = screen.width - iamNotificationViewportPadding * 2;
    final size = modalCardSize(config, available, screen.width);
    final radius = spacingPx(cs['borderRadius']) ?? iamModalDefaultBorderRadius;
    final pad = spacingPx(cs['padding']) ?? iamNotificationCardPadding;

    final card = Container(
      width: horizontal ? screen.width * 0.8 : size.width,
      constraints: BoxConstraints(maxWidth: screen.width * 0.92, maxHeight: screen.height * 0.72),
      padding: EdgeInsets.all(pad),
      clipBehavior: Clip.antiAlias,
      decoration: _surfaceDecoration(args, radius: radius).copyWith(boxShadow: _cardShadow),
      child: Stack(children: [
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Flexible(child: _Body(blocks: args.blocks, maxHeight: screen.height * 0.72 - pad * 2)),
          if (args.showNav) _PageNav(args: args),
        ]),
        if (showCloseButton(config)) _CloseButton(config: config, onTap: () => args.onDismiss('close_button')),
      ]),
    );
    final from = switch (direction) {
      'up' => const Offset(0, 1.5),
      'left' => const Offset(1.5, 0),
      'right' => const Offset(-1.5, 0),
      _ => const Offset(0, -1.5),
    };
    final alignment = switch (position) {
      'bottom' => Alignment.bottomCenter,
      'left' => Alignment.centerLeft,
      'right' => Alignment.centerRight,
      _ => Alignment.topCenter,
    };
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(iamNotificationViewportPadding),
        child: Align(
          alignment: alignment,
          child: _Enter(pageIndex: args.pageIndex, slideFrom: from, child: _Swipe(args: args, child: card)),
        ),
      ),
    );
  }
}
