import 'dart:convert';

/// A push notification, independent of any push library.
///
/// Build one from Firebase with `TappdFirebaseMessaging.toTappdMessage` or
/// from a plain map with [TappdPushMessage.fromMap].
class TappdPushMessage {
  const TappdPushMessage({
    this.messageId,
    this.data = const {},
    this.title,
    this.body,
  });

  /// Accepts the shapes push libraries hand you: a `data` map at the top level
  /// or nested under `data`, with `messageId`/`message_id` and an optional
  /// `notification: {title, body}`. A `data` value sent as a JSON string is
  /// decoded.
  factory TappdPushMessage.fromMap(Map<String, dynamic> map) {
    final nested = map['data'];
    Map<String, dynamic> data;
    if (nested is Map) {
      data = Map<String, dynamic>.from(nested);
    } else if (nested is String) {
      try {
        final decoded = jsonDecode(nested);
        data = decoded is Map ? Map<String, dynamic>.from(decoded) : {};
      } catch (_) {
        data = {};
      }
    } else {
      data = Map<String, dynamic>.from(map);
    }
    final notification = map['notification'];
    return TappdPushMessage(
      messageId: (map['messageId'] ??
              map['message_id'] ??
              data['messageId'] ??
              data['message_id'])
          ?.toString(),
      data: data,
      title: notification is Map ? notification['title']?.toString() : null,
      body: notification is Map ? notification['body']?.toString() : null,
    );
  }

  final String? messageId;
  final Map<String, dynamic> data;
  final String? title;
  final String? body;

  String? _str(String key) {
    final v = data[key];
    if (v == null) return null;
    final s = v.toString();
    return s.isEmpty ? null : s;
  }

  /// True when Tappd sent this push. Use it to keep your own handling for
  /// pushes you send yourself.
  bool get isFromTappd => data.keys.any((k) => k.startsWith('tappd_'));

  String? get deliveryLogId => _str('tappd_delivery_log_id');
  String? get journeyId => _str('tappd_journey_id');
  String? get enrollmentId => _str('tappd_enrollment_id');
  String? get stepId => _str('tappd_step_id');
  String? get customerId => _str('tappd_customer_id');
  String? get workspaceId => _str('tappd_workspace_id');
  String get messageType => _str('tappd_message_type') ?? 'push';

  /// Link to open when the notification is tapped, if the campaign set one.
  String? get url => _str('click_action') ?? _str('url');

  /// Action buttons, from `tappd_actions`
  /// (`[{"id":"action_1","title":"Order now","action":"open_url","url":"…"}]`).
  List<TappdPushAction> get actions {
    final raw = data['tappd_actions'];
    Object? decoded = raw;
    if (raw is String) {
      try {
        decoded = jsonDecode(raw);
      } catch (_) {
        return const [];
      }
    }
    if (decoded is! List) return const [];
    return decoded
        .whereType<Map>()
        .map((m) => TappdPushAction.fromMap(Map<String, dynamic>.from(m)))
        .where((a) => a.id.isNotEmpty)
        .toList();
  }

  /// Properties recorded with `push_notification.*` events. Same keys as the
  /// React Native SDK's `trackPushOpen`.
  Map<String, dynamic> toEventProperties({required String platform}) => {
        'notificationId': messageId,
        'title': title,
        'body': body,
        'deliveryLogId': deliveryLogId,
        'journeyId': journeyId,
        'enrollmentId': enrollmentId,
        'stepId': stepId,
        'customerId': customerId,
        'tappd_workspace_id': workspaceId,
        'tappd_journey_id': journeyId,
        'tappd_enrollment_id': enrollmentId,
        'tappd_step_id': stepId,
        'tappd_customer_id': customerId,
        'tappd_delivery_log_id': deliveryLogId,
        'tappd_message_type': messageType,
        'platform': platform,
      };
}

/// A button on a Tappd push.
class TappdPushAction {
  const TappdPushAction({
    required this.id,
    this.title,
    this.action,
    this.url,
  });

  factory TappdPushAction.fromMap(Map<String, dynamic> map) => TappdPushAction(
        id: (map['id'] ?? '').toString(),
        title: map['title']?.toString(),
        action: map['action']?.toString(),
        url: map['url']?.toString(),
      );

  final String id;
  final String? title;

  /// `open_url`, `deeplink` or `dismiss`.
  final String? action;
  final String? url;
}
