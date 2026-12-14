import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../tappd_sdk.dart';
import '../iam_games.dart';
import '../iam_manager.dart';
import 'html_block.dart';
import 'message_view.dart';

/// Shows Tappd in-app messages above your app. Add it once, around the
/// navigator:
///
/// ```dart
/// MaterialApp(
///   builder: (context, child) => TappdInAppMessageHost(child: child!),
/// );
/// ```
///
/// Messages show one at a time. The Android back button closes a dismissible
/// message before it reaches your navigator.
class TappdInAppMessageHost extends StatefulWidget {
  const TappdInAppMessageHost({
    super.key,
    required this.child,
    this.sdk,
    this.onOpenLink,
    this.htmlBuilder,
    this.textStyle,
  });

  final Widget child;

  /// Defaults to [TappdSDK.instance].
  final TappdSDK? sdk;

  /// Opens links from buttons, images and HTML. Return true when your app
  /// handled the link (for example a deep link with go_router); otherwise the
  /// SDK opens it with url_launcher.
  final TappdLinkHandler? onOpenLink;

  /// Replaces the web view for HTML blocks.
  final IamHtmlBuilder? htmlBuilder;

  /// Base text style for messages, for example to use your app's font family.
  /// Blocks still set their own size, weight and color.
  final TextStyle? textStyle;

  @override
  State<TappdInAppMessageHost> createState() => _TappdInAppMessageHostState();
}

class _TappdInAppMessageHostState extends State<TappdInAppMessageHost> with WidgetsBindingObserver {
  TappdSDK? _sdk;
  TappdInAppMessage? _current;
  int _page = 0;
  IamGameController? _game;

  TappdInAppMessages? get _messages => _sdk?.inAppMessages;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _attach();
  }

  void _attach() {
    if (_sdk != null) return;
    final sdk = widget.sdk ?? (TappdSDK.isInitialized ? TappdSDK.instance : null);
    if (sdk == null) {
      // Started before TappdSDK.initialize(): try again next frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _attach();
      });
      return;
    }
    _sdk = sdk;
    final m = sdk.inAppMessages;
    m.setMessageRenderCallback(_show);
    m.setDismissCurrentHandler(_hide);
    m.linkHandler = _openLink;
  }

  void _detach() {
    final m = _messages;
    if (m != null) {
      m.setMessageRenderCallback(null);
      m.setDismissCurrentHandler(null);
      m.linkHandler = null;
    }
    _sdk = null;
  }

  @override
  void didUpdateWidget(TappdInAppMessageHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sdk != oldWidget.sdk) {
      _detach();
      _current = null;
      _game?.dispose();
      _game = null;
      _attach();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _detach();
    _game?.dispose();
    super.dispose();
  }

  void _show(TappdInAppMessage message) {
    if (!mounted) return;
    _game?.dispose();
    final sdk = _sdk!;
    setState(() {
      _current = message;
      _page = 0;
      _game = IamGameController(
        message: message.raw,
        play: (id, type) => sdk.inAppMessages.playInAppGame(id, type),
        track: (id, type, meta) => unawaited(sdk.inAppMessages.trackMessageEvent(id, type, meta)),
        navigatePage: _navigate,
        currentPage: () => _page,
      );
    });
  }

  void _hide() {
    if (!mounted || _current == null) return;
    setState(() {
      _current = null;
      _game?.dispose();
      _game = null;
    });
  }

  void _navigate(int page) {
    if (!mounted || _current == null) return;
    setState(() => _page = page);
  }

  void _dismiss(String closeSource) {
    final current = _current;
    if (current == null) return;
    _hide();
    unawaited(_messages?.dismissMessage(current.id, closeSource: closeSource));
  }

  Future<bool> _openLink(Uri uri) async {
    final custom = widget.onOpenLink;
    if (custom != null && await custom(uri)) return true;
    try {
      final web = uri.scheme == 'http' || uri.scheme == 'https';
      return await launchUrl(uri, mode: web ? LaunchMode.externalApplication : LaunchMode.platformDefault);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> didPopRoute() async {
    final current = _current;
    if (current == null) return false;
    if (current.config['dismissible'] != false) _dismiss('back_button');
    return true;
  }

  @override
  Widget build(BuildContext context) {
    if (_sdk == null) _attach();
    final current = _current;
    // A modal or full-screen message hides the app from screen readers.
    final type = current?.displayType;
    final covers = current != null && type != 'banner' && type != 'notification';
    return Stack(
      fit: StackFit.passthrough,
      children: [
        ExcludeSemantics(excluding: covers, child: widget.child),
        if (current != null)
          Positioned.fill(
            child: IamMessageView(
              key: ValueKey(current.id),
              message: current.raw,
              pageIndex: _page,
              game: _game,
              htmlBuilder: widget.htmlBuilder,
              textStyle: widget.textStyle,
              onDismiss: _dismiss,
              onNavigatePage: _navigate,
              onButtonClick: (link, text, action) async {
                final close = await _messages?.processInAppButtonInteraction(current.id, link, text, action) ?? false;
                if (close) _dismiss('button_action');
              },
              onFormSubmit: (data, submitAction) {
                unawaited(_messages?.submitInAppForm(current.id, data, submitAction));
              },
              onOpenLink: (link) {
                final uri = Uri.tryParse(link);
                if (uri != null) unawaited(_openLink(uri));
              },
            ),
          ),
      ],
    );
  }
}
