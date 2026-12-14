// HTML blocks in a real web view, so authored CSS and JavaScript run as they
// do in the dashboard preview. Port of HtmlBlock in BlockRenderer.tsx.

import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../iam_games.dart';
import '../iam_util.dart';
import 'block_view.dart';

/// Builds an HTML block yourself: [document] is a full HTML document.
typedef IamHtmlBuilder = Widget Function(BuildContext context, String document, bool fillViewport);

const String _autoHeightJs = '''
(function () {
  function post() {
    var h = Math.max(
      document.documentElement ? document.documentElement.scrollHeight : 0,
      document.body ? document.body.scrollHeight : 0
    );
    if (window.TappdHeight && h > 0) { TappdHeight.postMessage(String(h)); }
  }
  post();
  window.addEventListener('load', post);
  if (typeof ResizeObserver !== 'undefined' && document.body) {
    new ResizeObserver(post).observe(document.body);
  } else {
    setTimeout(post, 300);
    setTimeout(post, 1000);
  }
})();
''';

class IamHtmlBlock extends StatefulWidget {
  const IamHtmlBlock({super.key, required this.cfg, this.fillViewport = false});

  final Map<String, dynamic> cfg;

  /// A full document fills the space (or screen) instead of sizing to content.
  final bool fillViewport;

  @override
  State<IamHtmlBlock> createState() => _IamHtmlBlockState();
}

class _IamHtmlBlockState extends State<IamHtmlBlock> {
  WebViewController? _controller;
  String? _loaded;
  double _height = 40;

  bool get _webViewAvailable => WebViewPlatform.instance != null;

  void _load(String document, bool fill) {
    if (_loaded == document) return;
    _loaded = document;
    final c = _controller ??= _create(fill);
    c.loadHtmlString(document);
  }

  WebViewController _create(bool fill) {
    final c = WebViewController();
    c.setJavaScriptMode(JavaScriptMode.unrestricted);
    c.setBackgroundColor(const Color(0x00000000));
    c.addJavaScriptChannel('TappdHeight', onMessageReceived: (m) {
      if (fill) return;
      final h = double.tryParse(m.message);
      if (h != null && h > 0 && (h - _height).abs() > 1 && mounted) setState(() => _height = h);
    });
    c.setNavigationDelegate(NavigationDelegate(
      onPageFinished: (_) {
        if (!fill) c.runJavaScript(_autoHeightJs).catchError((_) {});
      },
      onNavigationRequest: (request) {
        final url = request.url;
        if (url.startsWith('about:') || url.startsWith('data:')) return NavigationDecision.navigate;
        // Links leave the message: open them outside, like target=_blank.
        if (mounted) IamBlockActions.of(context)?.onOpenLink(url);
        return NavigationDecision.prevent;
      },
    ));
    return c;
  }

  @override
  Widget build(BuildContext context) {
    final raw = asString(widget.cfg['content']);
    if (raw == null) return const SizedBox.shrink();
    final game = IamGameScope.of(context);
    final content = game != null ? game.fill(raw, html: true) : raw;
    final fill = widget.fillViewport || isFullHtmlDocument(content);
    final document = buildHtmlDocument(content);
    final screen = MediaQuery.sizeOf(context);

    Widget body;
    final custom = IamBlockActions.of(context)?.htmlBuilder;
    if (custom != null) {
      body = custom(context, document, fill);
    } else if (!_webViewAvailable) {
      // No web view (tests, unsupported platform): show the text.
      body = Text(htmlToPlainText(content), style: const TextStyle(fontSize: 14, color: Color(0xFF1F2937)));
    } else {
      _load(document, fill);
      body = WebViewWidget(controller: _controller!);
      body = fill
          ? SizedBox(width: double.infinity, height: screen.height, child: body)
          : SizedBox(width: double.infinity, height: _height, child: body);
    }

    if (fill) return SizedBox(width: double.infinity, child: body);
    return Padding(
      padding: marginOf(widget.cfg).add(const EdgeInsets.symmetric(vertical: 4)),
      child: Padding(padding: paddingOf(widget.cfg), child: body),
    );
  }
}
