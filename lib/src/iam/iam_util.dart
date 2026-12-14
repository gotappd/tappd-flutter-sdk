// Shared in-app message helpers with no widgets in them. Ports of the React
// Native SDK's iamDisplayPriority, resolveIamCanvasLayout,
// mergeIamPageSurfaceSettings, iamImageShape and iamCountdown modules.
// Keep the numbers in sync with packages/shared and the other SDKs.

import 'dart:math' as math;
import 'dart:ui' show Color;

// ---------------------------------------------------------------------------
// JSON access
// ---------------------------------------------------------------------------

/// The value as a string-keyed map, or an empty map.
Map<String, dynamic> asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.map((k, v) => MapEntry(k.toString(), v));
  return <String, dynamic>{};
}

/// The value as a list, or an empty list.
List<dynamic> asList(Object? value) => value is List ? value : const [];

String? asString(Object? value) {
  if (value == null) return null;
  final s = value.toString();
  return s.isEmpty ? null : s;
}

bool isTrue(Object? v) => v == true || v == 'true' || v == 1 || v == '1';

/// Numbers sent as numbers or strings such as "16" or "16px".
double? spacingPx(Object? v) {
  if (v == null || v == '') return null;
  if (v is num) return v.isNaN ? null : v.toDouble();
  if (v is String) {
    return double.tryParse(v.replaceAll(RegExp('px', caseSensitive: false), '').trim());
  }
  return null;
}

// ---------------------------------------------------------------------------
// Colors
// ---------------------------------------------------------------------------

const Map<String, int> _named = {
  'white': 0xFFFFFFFF,
  'black': 0xFF000000,
  'transparent': 0x00000000,
  'red': 0xFFFF0000,
  'green': 0xFF008000,
  'blue': 0xFF0000FF,
  'gray': 0xFF808080,
  'grey': 0xFF808080,
};

/// Parses #rgb, #rrggbb, #rrggbbaa, rgb() and rgba() (CSS order: alpha last).
Color? parseColor(Object? value) {
  if (value == null) return null;
  final s = value.toString().trim().toLowerCase();
  if (s.isEmpty) return null;
  final named = _named[s];
  if (named != null) return Color(named);
  if (s.startsWith('#')) {
    var hex = s.substring(1);
    if (hex.length == 3 || hex.length == 4) {
      hex = hex.split('').map((c) => '$c$c').join();
    }
    if (hex.length == 6) {
      final v = int.tryParse(hex, radix: 16);
      return v == null ? null : Color(0xFF000000 | v);
    }
    if (hex.length == 8) {
      final v = int.tryParse(hex, radix: 16);
      if (v == null) return null;
      // CSS #rrggbbaa -> ARGB
      return Color(((v & 0xFF) << 24) | (v >> 8));
    }
    return null;
  }
  final m = RegExp(r'rgba?\(([^)]+)\)').firstMatch(s);
  if (m != null) {
    final parts = m.group(1)!.split(',').map((p) => p.trim()).toList();
    if (parts.length < 3) return null;
    int ch(String p) => (double.tryParse(p) ?? 0).round().clamp(0, 255);
    final a = parts.length > 3 ? (double.tryParse(parts[3]) ?? 1) : 1.0;
    return Color.fromARGB((a.clamp(0, 1) * 255).round(), ch(parts[0]), ch(parts[1]), ch(parts[2]));
  }
  return null;
}

/// A container background with `backgroundOpacity` (0..100) applied.
Color? surfaceColor(Map<String, dynamic> surface) {
  final c = parseColor(surface['backgroundColor']);
  if (c == null) return null;
  final opacity = spacingPx(surface['backgroundOpacity']);
  if (opacity != null && opacity < 100) {
    return c.withValues(alpha: (opacity / 100).clamp(0, 1));
  }
  return c;
}

/// Black or white, whichever reads better on [hex].
Color contrastText(Object? hex) {
  final c = parseColor(hex);
  if (c == null) return const Color(0xFF111827);
  final l = (0.299 * c.r + 0.587 * c.g + 0.114 * c.b);
  return l > 0.6 ? const Color(0xFF111827) : const Color(0xFFFFFFFF);
}

// ---------------------------------------------------------------------------
// Sizes
// ---------------------------------------------------------------------------

/// A CSS width such as `200px`, `50%` or `auto` against [available].
/// Null for `auto` or unset.
double? cssLength(Object? value, double available) {
  if (value == null) return null;
  final raw = value.toString().trim();
  if (raw.isEmpty || raw.toLowerCase() == 'auto') return null;
  if (raw.endsWith('%')) {
    final p = double.tryParse(raw.substring(0, raw.length - 1));
    if (p == null || !available.isFinite) return null;
    return available * p / 100;
  }
  return double.tryParse(raw.replaceAll(RegExp('px', caseSensitive: false), '').trim());
}

double parseFontSize(Object? fontSize) {
  const sizeMap = {'sm': 12.0, 'base': 14.0, 'lg': 16.0, 'xl': 18.0, '2xl': 20.0, '3xl': 24.0};
  if (fontSize == null) return 14;
  final s = fontSize.toString();
  return sizeMap[s] ?? spacingPx(s) ?? 14;
}

// ---------------------------------------------------------------------------
// Messages
// ---------------------------------------------------------------------------

/// Higher shows first when several messages are eligible.
const Map<String, int> iamDisplayPriorities = {'low': 0, 'normal': 10, 'high': 20, 'critical': 30};

int iamDisplayPriorityRank(Object? raw) {
  final s = raw?.toString().toLowerCase().trim() ?? '';
  return iamDisplayPriorities[s] ?? iamDisplayPriorities['normal']!;
}

DateTime? parseDate(Object? v) {
  if (v == null) return null;
  if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
  return DateTime.tryParse(v.toString());
}

/// Highest priority first; older first within a priority.
List<Map<String, dynamic>> sortInAppMessagesByPriority(List<Map<String, dynamic>> messages) {
  final out = List<Map<String, dynamic>>.of(messages);
  out.sort((a, b) {
    final r = iamDisplayPriorityRank(b['displayPriority']) - iamDisplayPriorityRank(a['displayPriority']);
    if (r != 0) return r;
    final at = parseDate(a['createdAt'])?.millisecondsSinceEpoch ?? 0;
    final bt = parseDate(b['createdAt'])?.millisecondsSinceEpoch ?? 0;
    return at.compareTo(bt);
  });
  return out;
}

/// `containerSettings.displayType` wins over the root `messageType`.
String effectiveMessageType(Map<String, dynamic> config) {
  final raw = (asMap(config['containerSettings'])['displayType'] ?? config['messageType'] ?? 'modal')
      .toString()
      .toLowerCase();
  if (raw == 'fullscreen' || raw == 'full_screen') return 'full_screen';
  return raw;
}

/// Blocks of a page: page blocks, else the legacy root blocks.
List<Map<String, dynamic>> blocksForPage(Map<String, dynamic> config, int pageIndex) {
  final pages = asList(config['pages']);
  List<Map<String, dynamic>> toBlocks(Object? l) => asList(l).map(asMap).toList();
  if (pages.isNotEmpty) {
    final page = asMap(pageIndex < pages.length ? pages[pageIndex] : pages.first);
    final pageBlocks = toBlocks(page['blocks']);
    if (pageBlocks.isNotEmpty) return pageBlocks;
    return toBlocks(config['blocks']);
  }
  return toBlocks(config['blocks']);
}

int pageCount(Map<String, dynamic> config) => asList(config['pages']).length;

/// Page `settings` override the container's background fields when set.
Map<String, dynamic> mergePageSurfaceSettings(Map<String, dynamic> config, int pageIndex) {
  final out = Map<String, dynamic>.of(asMap(config['containerSettings']));
  final pages = asList(config['pages']);
  if (pageIndex >= pages.length) return out;
  final settings = asMap(asMap(pages[pageIndex])['settings']);
  for (final key in const ['backgroundColor', 'backgroundOpacity', 'backgroundImage', 'backgroundImageEnabled']) {
    if (settings.containsKey(key) && settings[key] != null) out[key] = settings[key];
  }
  return out;
}

String? surfaceBackgroundImage(Map<String, dynamic> surface) {
  final img = asString(surface['backgroundImage'])?.trim();
  if (img == null || img.isEmpty || surface['backgroundImageEnabled'] == false) return null;
  return img;
}

const double iamBannerOuterPadding = 12;
const double iamDefaultViewportPadding = 20;
const double iamDefaultOverlayOpacity = 0.5;
const Duration iamEnterDuration = Duration(milliseconds: 300);
const double iamModalScaleEnterStart = 0.9;
const double iamNotificationViewportPadding = 12;
const double iamNotificationCardPadding = 16;
const double iamModalShellMaxWidthPercent = 90;
const double iamModalDefaultBorderRadius = 8;
const double iamCloseButtonInset = 8;

double overlayOpacity(Map<String, dynamic> config) =>
    (spacingPx(config['overlayOpacity']) ?? iamDefaultOverlayOpacity).clamp(0, 1).toDouble();

double viewportPadding(Map<String, dynamic> config) =>
    spacingPx(asMap(config['containerSettings'])['viewportPadding']) ?? iamDefaultViewportPadding;

bool showCloseButton(Map<String, dynamic> config) {
  if (config['showCloseButton'] == false || config['closeButton'] == false) return false;
  if (asMap(config['containerSettings'])['showCloseButton'] == false) return false;
  return true;
}

class CloseButtonStyle {
  const CloseButtonStyle(this.size, this.color, this.position);
  final double size;
  final Color color;
  final String position;
}

CloseButtonStyle closeButtonStyle(Map<String, dynamic> config) {
  final cs = asMap(config['containerSettings']);
  final raw = asMap(cs['closeButtonStyle']);
  final size = (spacingPx(raw['size']) ?? 28).clamp(20, 64).toDouble();
  final position = (cs['closeButtonPosition'] ?? config['closeButtonPosition'] ?? 'top-right').toString();
  return CloseButtonStyle(size, parseColor(raw['color']) ?? const Color(0xFF111111), position);
}

/// Modal / popup card width for a screen of [screenWidth].
class CardSize {
  const CardSize(this.width, this.maxWidth);
  final double? width;
  final double maxWidth;
}

CardSize modalCardSize(Map<String, dynamic> config, double availableWidth, double screenWidth) {
  final cs = asMap(config['containerSettings']);
  final widthMode = (cs['widthMode'] ?? 'custom').toString();
  double? width;
  var maxWidth = availableWidth;
  if (widthMode == 'full') {
    width = availableWidth;
  } else if (cs['customWidth'] != null) {
    width = cssLength(cs['customWidth'], availableWidth);
  } else {
    width = availableWidth * iamModalShellMaxWidthPercent / 100;
    maxWidth = screenWidth * iamModalShellMaxWidthPercent / 100;
  }
  if (cs['maxWidth'] != null && cs['maxWidthUnit'] != null && widthMode != 'full') {
    final unit = cs['maxWidthUnit'].toString();
    final v = spacingPx(cs['maxWidth']);
    if (v != null) {
      maxWidth = unit == '%' ? availableWidth * v / 100 : v;
    }
  }
  if (width != null) width = math.min(width, maxWidth);
  return CardSize(width, math.min(maxWidth, availableWidth));
}

// ---------------------------------------------------------------------------
// Image shapes
// ---------------------------------------------------------------------------

class ImageCorners {
  const ImageCorners(this.topLeft, this.topRight, this.bottomRight, this.bottomLeft);
  final double topLeft;
  final double topRight;
  final double bottomRight;
  final double bottomLeft;
}

const double _full = 9999;
const Map<String, ImageCorners> _shapeCorners = {
  'square': ImageCorners(0, 0, 0, 0),
  'rounded': ImageCorners(12, 12, 12, 12),
  'soft': ImageCorners(28, 28, 28, 28),
  'pill': ImageCorners(_full, _full, _full, _full),
  'circle': ImageCorners(_full, _full, _full, _full),
  'arch': ImageCorners(_full, _full, 0, 0),
  'leaf': ImageCorners(48, 0, 48, 0),
};

ImageCorners? imageShapeCorners(Object? shape) => shape is String ? _shapeCorners[shape] : null;

bool imageShapeIsSquareCrop(Object? shape) => shape == 'circle';

/// Radii scaled down to fit a [width] x [height] image, the way CSS does.
ImageCorners fitImageCorners(ImageCorners c, double width, double height) {
  if (!(width > 0) || !(height > 0)) return c;
  final scale = [
    1.0,
    width / math.max(c.topLeft + c.topRight, 1),
    width / math.max(c.bottomLeft + c.bottomRight, 1),
    height / math.max(c.topLeft + c.bottomLeft, 1),
    height / math.max(c.topRight + c.bottomRight, 1),
  ].reduce(math.min);
  return ImageCorners(c.topLeft * scale, c.topRight * scale, c.bottomRight * scale, c.bottomLeft * scale);
}

// ---------------------------------------------------------------------------
// Countdown
// ---------------------------------------------------------------------------

class CountdownPart {
  const CountdownPart(this.unit, this.label, this.value);
  final String unit;
  final String label;
  final String value;
}

const _unitMs = {'days': 86400000, 'hours': 3600000, 'minutes': 60000, 'seconds': 1000};
const _unitLabels = {'days': 'Days', 'hours': 'Hours', 'minutes': 'Min', 'seconds': 'Sec'};
const _unitOrder = ['days', 'hours', 'minutes', 'seconds'];

List<String> _shownUnits(Map<String, dynamic> s) {
  final units = _unitOrder.where((u) {
    final key = 'show${u[0].toUpperCase()}${u.substring(1)}';
    return s[key] != false;
  }).toList();
  return units.isEmpty ? _unitOrder : units;
}

/// End time in ms since epoch, or null for anything unusable.
int? parseCountdownEnd(Object? value) {
  final text = (value ?? '').toString().trim();
  if (text.isEmpty) return null;
  if (RegExp(r'^\d+$').hasMatch(text)) {
    final n = int.parse(text);
    return n < 100000000000 ? n * 1000 : n;
  }
  return DateTime.tryParse(text)?.millisecondsSinceEpoch;
}

final Map<String, int> _durationStarts = {};

/// When the countdown ends. A `duration` timer keeps running across page
/// changes and restarts once it has finished.
int? resolveCountdownEnd(Map<String, dynamic> settings, String blockId, int now) {
  if (settings['mode'] != 'duration') return parseCountdownEnd(settings['endAt']);
  final seconds = spacingPx(settings['durationSeconds']);
  if (seconds == null || !(seconds > 0)) return null;
  final durationMs = (seconds * 1000).round();
  final started = _durationStarts[blockId];
  if (started != null && now < started + durationMs) return started + durationMs;
  _durationStarts[blockId] = now;
  return now + durationMs;
}

/// Remaining time in the shown units. Hidden units roll into the next one
/// down, and the smallest rounds up so it never reads zero early.
List<CountdownPart> countdownParts(int remainingMs, Map<String, dynamic> settings) {
  final units = _shownUnits(settings);
  final smallest = _unitMs[units.last]!;
  var left = ((math.max(0, remainingMs) + smallest - 1) ~/ smallest) * smallest;
  return units.map((u) {
    final amount = left ~/ _unitMs[u]!;
    left -= amount * _unitMs[u]!;
    return CountdownPart(u, _unitLabels[u]!, amount < 10 ? '0$amount' : '$amount');
  }).toList();
}

String countdownSpokenText(List<CountdownPart> parts) {
  final words = parts.map((p) {
    final n = int.parse(p.value);
    return '$n ${n == 1 ? p.unit.substring(0, p.unit.length - 1) : p.unit}';
  });
  return '${words.join(', ')} remaining';
}

// ---------------------------------------------------------------------------
// HTML
// ---------------------------------------------------------------------------

bool isFullHtmlDocument(String? content) =>
    RegExp(r'<!doctype\s+html|<html[\s>]', caseSensitive: false).hasMatch(content ?? '');

bool isSoleFullHtmlDocumentBlock(List<Map<String, dynamic>> blocks) {
  if (blocks.length != 1) return false;
  final b = blocks.first;
  if (b['type'] != 'html') return false;
  return isFullHtmlDocument(asMap(asMap(b['config'])['html'])['content']?.toString());
}

/// Wraps a fragment in a minimal responsive document (same as the dashboard
/// preview); full documents pass through.
String buildHtmlDocument(String content) {
  if (isFullHtmlDocument(content)) return content;
  return '''<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<base target="_blank">
<style>
  html, body { margin: 0; padding: 0; }
  body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; line-height: 1.6; color: #1f2937; }
  img { max-width: 100%; height: auto; }
</style>
</head>
<body>$content</body>
</html>''';
}

/// Plain text from HTML, for places that can't run a web view.
String htmlToPlainText(String html) => html
    .replaceAll(RegExp(r'<(script|style)[^>]*>[\s\S]*?</\1>', caseSensitive: false), '')
    .replaceAll(RegExp(r'<br\s*/?>|</p>|</div>|</h\d>|</li>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll(RegExp(r'\n{3,}'), '\n\n')
    .trim();

/// Splits blocks into pinned-top rows, the scrolling flow and pinned-bottom rows.
class PartitionedBlocks {
  PartitionedBlocks(this.flow, this.pinnedTop, this.pinnedBottom);
  final List<Map<String, dynamic>> flow;
  final List<Map<String, dynamic>> pinnedTop;
  final List<Map<String, dynamic>> pinnedBottom;
}

PartitionedBlocks partitionBlocksByRowPin(List<Map<String, dynamic>> blocks) {
  final sorted = List<Map<String, dynamic>>.of(blocks)
    ..sort((a, b) => (spacingPx(a['order']) ?? 0).compareTo(spacingPx(b['order']) ?? 0));
  final flow = <Map<String, dynamic>>[];
  final top = <Map<String, dynamic>>[];
  final bottom = <Map<String, dynamic>>[];
  for (final b in sorted) {
    final pin = b['type'] == 'row' ? (asMap(asMap(b['config'])['row'])['pin'] ?? 'none') : 'none';
    if (pin == 'top') {
      top.add(b);
    } else if (pin == 'bottom') {
      bottom.add(b);
    } else {
      flow.add(b);
    }
  }
  return PartitionedBlocks(flow, top, bottom);
}
