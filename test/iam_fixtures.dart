// Example in-app messages shaped like the API's GET /in-app-messages output.

Map<String, dynamic> textBlock(String id, String content, {Map<String, dynamic> extra = const {}}) => {
      'id': id,
      'type': 'text',
      'order': 0,
      'config': {
        'text': {'content': content, ...extra}
      },
    };

Map<String, dynamic> buttonBlock(String id, String text,
        {Map<String, dynamic>? action, String? link, int order = 1}) =>
    {
      'id': id,
      'type': 'button',
      'order': order,
      'config': {
        'button': {
          'text': text,
          if (link != null) 'link': link,
          if (action != null) 'action': action,
          'backgroundColor': '#5a822b',
        }
      },
    };

Map<String, dynamic> iamMessage(
  String id, {
  String type = 'modal',
  List<Map<String, dynamic>>? blocks,
  List<List<Map<String, dynamic>>>? pages,
  Map<String, dynamic> trigger = const {'type': 'immediate'},
  String? priority,
  String? expiresAt,
  bool recurring = false,
  Map<String, dynamic> config = const {},
  String createdAt = '2026-12-14T08:00:00.000Z',
}) {
  final pageList = pages ?? [blocks ?? [textBlock('t-$id', 'Hello from $id')]];
  return {
    '_id': id,
    'workspaceId': 'w1',
    'journeyId': 'j1',
    'enrollmentId': 'e1',
    'stepId': 's1',
    'customerId': 'c1',
    'status': 'pending',
    'triggerConfig': trigger,
    if (priority != null) 'displayPriority': priority,
    if (expiresAt != null) 'expiresAt': expiresAt,
    'journeyRecurring': recurring,
    'createdAt': createdAt,
    'config': {
      'messageType': type,
      'pages': [
        for (var i = 0; i < pageList.length; i++) {'id': 'p$i', 'name': 'Page ${i + 1}', 'blocks': pageList[i]}
      ],
      ...config,
    },
  };
}
