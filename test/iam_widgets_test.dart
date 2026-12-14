import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tappd_flutter_sdk/src/iam/iam_games.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

import 'helpers.dart';
import 'iam_fixtures.dart';

const manual = TappdInAppMessageSettings(autoDisplay: false, polling: false);

void main() {
  late FakeTappdServer server;
  late List<Map<String, dynamic>> inbox;
  late List<Uri> opened;

  setUp(() {
    server = FakeTappdServer();
    inbox = [];
    opened = [];
    resetIamGameStore();
    server.responders['/in-app-messages'] = (_) => FakeTappdServer.ok({'messages': inbox});
  });

  /// Pumps an app with the host and shows the first pending message.
  Future<TappdSDK> show(WidgetTester tester, Map<String, dynamic> message) async {
    inbox = [message];
    late TappdSDK sdk;
    await tester.runAsync(() async {
      sdk = await createSdk(server, inAppMessages: manual);
    });
    await tester.pumpWidget(WidgetsApp(
      color: const Color(0xFF5A822B),
      builder: (context, child) => TappdInAppMessageHost(
        sdk: sdk,
        onOpenLink: (uri) async {
          opened.add(uri);
          return true;
        },
        child: child!,
      ),
      home: const Center(child: Text('App home')),
      pageRouteBuilder: <T>(RouteSettings s, WidgetBuilder b) =>
          PageRouteBuilder<T>(settings: s, pageBuilder: (c, _, __) => b(c)),
    ));
    await tester.runAsync(() => sdk.inAppMessages.displayPendingMessages(forceRefresh: true));
    await tester.pumpAndSettle();
    return sdk;
  }

  /// Lets requests started by taps finish. They run in the test's fake
  /// zone, so pumping (not real waiting) moves them along.
  Future<void> settle(WidgetTester tester, TappdSDK sdk) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('modal: shows blocks over the app; the close button dismisses', (tester) async {
    final sdk = await show(tester, iamMessage('m1', blocks: [
      textBlock('t1', 'Your 10th coffee is on us', extra: {'fontSize': 'xl', 'fontWeight': 'bold'}),
      buttonBlock('b1', 'Show my reward', link: 'loyalmate://rewards'),
    ]));
    expect(find.text('App home'), findsOneWidget);
    expect(find.text('Your 10th coffee is on us'), findsOneWidget);
    expect(find.text('Show my reward'), findsOneWidget);
    expect(sdk.inAppMessages.activeMessageId, 'm1');
    // Regression: above the navigator there is no Material text style.
    final style = tester.widget<RichText>(
        find.descendant(of: find.text('Show my reward'), matching: find.byType(RichText))).text.style;
    expect(style?.decoration, isNot(TextDecoration.underline));
    expect(style?.fontFamily, isNot('monospace'));

    await tester.tap(find.text('×'));
    await settle(tester, sdk);
    expect(find.text('Your 10th coffee is on us'), findsNothing);
    expect(server.events('message.dismissed').single.body['properties']['closeSource'], 'close_button');
    expect(server.to('/in-app-messages/m1/dismiss'), hasLength(1));
    expect(sdk.inAppMessages.activeMessageId, isNull);
  });

  /// Labels in the live semantics tree (what TalkBack and VoiceOver get).
  List<String> semanticsLabels(WidgetTester tester) {
    final out = <String>[];
    void visit(SemanticsNode n) {
      final label = n.label.trim();
      if (label.isNotEmpty) out.add(label);
      n.visitChildren((c) {
        visit(c);
        return true;
      });
    }

    visit(tester.renderObject(find.byType(WidgetsApp)).owner!.semanticsOwner!.rootSemanticsNode!);
    return out;
  }

  testWidgets('accessibility: a modal is its own screen and hides the app; a banner does not', (tester) async {
    final handle = tester.ensureSemantics();
    await show(tester, iamMessage('m1', blocks: [buttonBlock('b1', 'Show my reward')]));
    var labels = semanticsLabels(tester);
    expect(labels, contains('Show my reward'));
    expect(labels, contains('Close'));
    expect(labels.any((l) => l.contains('App home')), isFalse);

    resetIamGameStore();
    await show(tester, iamMessage('b1', type: 'banner', blocks: [textBlock('t', 'Double stamps today')]));
    labels = semanticsLabels(tester);
    expect(labels.any((l) => l.contains('Double stamps today')), isTrue);
    expect(labels.any((l) => l.contains('App home')), isTrue);
    handle.dispose();
  });

  testWidgets('a link button records the click and opens the link; the message stays', (tester) async {
    final sdk = await show(tester, iamMessage('m1', blocks: [
      buttonBlock('b1', 'Show my reward', link: 'loyalmate://rewards'),
    ]));
    await tester.tap(find.text('Show my reward'));
    await settle(tester, sdk);
    expect(opened.map((u) => '$u'), ['loyalmate://rewards']);
    expect(server.events('message.clicked'), hasLength(1));
    expect(find.text('Show my reward'), findsOneWidget);
  });

  testWidgets('a close action button closes the message', (tester) async {
    final sdk = await show(tester, iamMessage('m1', blocks: [
      buttonBlock('b1', 'No thanks', action: {'type': 'close'}),
    ]));
    await tester.tap(find.text('No thanks'));
    await settle(tester, sdk);
    expect(find.text('No thanks'), findsNothing);
    expect(server.events('message.dismissed').single.body['properties']['closeSource'], 'button_action');
  });

  testWidgets('tapping outside closes a dismissible modal, not a locked one', (tester) async {
    var sdk = await show(tester, iamMessage('m1'));
    await tester.tapAt(const Offset(5, 5));
    await settle(tester, sdk);
    expect(find.text('Hello from m1'), findsNothing);

    resetIamGameStore();
    sdk = await show(tester, iamMessage('m2', config: {'dismissible': false}));
    await tester.tapAt(const Offset(5, 5));
    await settle(tester, sdk);
    expect(find.text('Hello from m2'), findsOneWidget);
  });

  testWidgets('the back button closes the message before the app sees it', (tester) async {
    final sdk = await show(tester, iamMessage('m1'));
    final handled = await tester.binding.handlePopRoute();
    await settle(tester, sdk);
    expect(handled, isTrue);
    expect(find.text('Hello from m1'), findsNothing);
    expect(server.events('message.dismissed').single.body['properties']['closeSource'], 'back_button');
  });

  testWidgets('pages: next and previous buttons, and swiping', (tester) async {
    await show(
        tester,
        iamMessage('m1', pages: [
          [textBlock('a', 'Page one')],
          [textBlock('b', 'Page two')],
        ]));
    expect(find.text('Page one'), findsOneWidget);
    await tester.tap(find.text('Next →'));
    await tester.pumpAndSettle();
    expect(find.text('Page two'), findsOneWidget);
    await tester.drag(find.text('Page two'), const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(find.text('Page one'), findsOneWidget);
  });

  testWidgets('banner at the top with its own close button', (tester) async {
    final sdk = await show(tester, iamMessage('m1', type: 'banner', config: {'position': 'top'}, blocks: [
      textBlock('t', 'Double stamps today'),
    ]));
    final top = tester.getTopLeft(find.text('Double stamps today')).dy;
    expect(top, lessThan(100));
    await tester.tap(find.text('×'));
    await settle(tester, sdk);
    expect(find.text('Double stamps today'), findsNothing);
  });

  testWidgets('banner at the bottom', (tester) async {
    await show(tester, iamMessage('m1', type: 'banner', config: {'position': 'bottom'}, blocks: [
      textBlock('t', 'Order ahead and skip the queue'),
    ]));
    final y = tester.getTopLeft(find.text('Order ahead and skip the queue')).dy;
    expect(y, greaterThan(400));
  });

  testWidgets('notification toast and full screen layouts', (tester) async {
    await show(tester, iamMessage('n1', type: 'notification', blocks: [textBlock('t', 'Your order is ready')]));
    expect(find.text('Your order is ready'), findsOneWidget);
    expect(find.text('App home'), findsOneWidget);

    resetIamGameStore();
    await show(
        tester,
        iamMessage('f1', type: 'modal', config: {
          'containerSettings': {'displayType': 'fullscreen', 'backgroundColor': '#081b30'}
        }, blocks: [
          textBlock('t', 'Winter menu', extra: {'color': '#ffffff'})
        ]));
    expect(find.text('Winter menu'), findsOneWidget);
    // displayType wins over messageType: the message fills the screen.
    final box = tester.getRect(find.byType(IamMessageView));
    expect(box.size, tester.view.physicalSize / tester.view.devicePixelRatio);
  });

  testWidgets('forms: answers are sent; consent is required for personal fields', (tester) async {
    final sdk = await show(tester, iamMessage('m1', blocks: [
      {
        'id': 'f',
        'type': 'form',
        'order': 0,
        'config': {
          'form': {
            'fields': [
              {'id': 'f1', 'name': 'email', 'label': 'Email', 'type': 'email', 'required': true},
              {'id': 'f2', 'name': 'drink', 'label': 'Favorite drink', 'type': 'select', 'options': ['Latte', 'Flat white']},
              {'id': 'f3', 'name': 'consent', 'label': 'Send me offers', 'type': 'checkbox'},
            ],
            'consentFieldId': 'f3',
            'submitButtonText': 'Join',
            'submitAction': {'type': 'update_profile'},
          }
        }
      }
    ]));
    await tester.enterText(find.byType(EditableText), 'sam@example.com');
    await tester.tap(find.text('Flat white'));
    await tester.tap(find.text('Join'));
    await settle(tester, sdk);
    expect(server.to('/bridge/capture'), isEmpty);
    expect(find.text('Tick the box to continue.'), findsOneWidget);

    await tester.tap(find.text('Send me offers'));
    await tester.tap(find.text('Join'));
    await settle(tester, sdk);
    final capture = server.to('/bridge/capture').single.body;
    expect(capture['formData'], {'email': 'sam@example.com', 'drink': 'Flat white', 'consent': 'true'});
    expect(capture['submitAction'], {'type': 'update_profile'});
  });

  testWidgets('rows, spacer, countdown and HTML (text without a web view)', (tester) async {
    final end = DateTime.now().add(const Duration(days: 1, hours: 2)).toUtc().toIso8601String();
    await show(tester, iamMessage('m1', blocks: [
      {
        'id': 'r',
        'type': 'row',
        'order': 0,
        'config': {
          'row': {
            'columns': 2,
            'cells': [
              [textBlock('l', 'Left column')],
              [textBlock('r', 'Right column')],
            ],
          }
        }
      },
      {'id': 's', 'type': 'spacer', 'order': 1, 'config': {'spacer': {'height': 12, 'showDivider': true}}},
      {'id': 'c', 'type': 'countdown', 'order': 2, 'config': {'countdown': {'mode': 'date', 'endAt': end}}},
      {'id': 'h', 'type': 'html', 'order': 3, 'config': {'html': {'content': '<p>Made <b>fresh</b> daily</p>'}}},
    ]));
    final left = tester.getCenter(find.text('Left column'));
    final right = tester.getCenter(find.text('Right column'));
    expect(left.dy, closeTo(right.dy, 1));
    expect(left.dx, lessThan(right.dx));
    expect(find.text('Days'), findsOneWidget);
    expect(find.text('01'), findsOneWidget);
    expect(find.text('Made fresh daily'), findsOneWidget);
  });

  testWidgets('shaped and bordered images render (regression: build loop)', (tester) async {
    await show(tester, iamMessage('m1', blocks: [
      {'id': 'i1', 'type': 'image', 'order': 0, 'config': {'image': {'url': 'https://img.test/a.png', 'shape': 'rounded'}}},
      {'id': 'i2', 'type': 'image', 'order': 1, 'config': {'image': {'url': 'https://img.test/b.png', 'alignment': 'full', 'shape': 'circle', 'borderWidth': 2}}},
    ]));
    await tester.pumpAndSettle();
    expect(find.text('Image unavailable'), findsNWidgets(2));
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('a broken image shows a placeholder, not an error', (tester) async {
    await show(tester, iamMessage('m1', blocks: [
      {'id': 'i', 'type': 'image', 'order': 0, 'config': {'image': {'url': 'https://img.test/x.png', 'alignment': 'full'}}},
    ]));
    await tester.pumpAndSettle();
    expect(find.text('Image unavailable'), findsOneWidget);
  });

  testWidgets('game: play button spins the wheel; tokens fill once revealed', (tester) async {
    server.responders['/in-app-messages/g1/play'] =
        (_) => FakeTappdServer.ok({'prizeIndex': 1, 'label': 'Free coffee', 'code': 'COFFEE1'});
    final sdk = await show(
        tester,
        iamMessage('g1', config: {
          'game': {
            'prizes': [
              {'label': '5% off'},
              {'label': 'Free coffee'},
            ]
          }
        }, blocks: [
          {'id': 'w', 'type': 'wheel', 'order': 0, 'config': {'wheel': {}}},
          {'id': 't', 'type': 'text', 'order': 1, 'config': {'text': {'content': 'You won: [[game.prize]]'}}},
          buttonBlock('b', 'Spin', action: {'type': 'play_game'}, order: 2),
        ]));
    expect(find.text('You won: '), findsOneWidget);
    await tester.tap(find.text('Spin'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(seconds: 6));
    await settle(tester, sdk);
    expect(server.to('/in-app-messages/g1/play'), hasLength(1));
    expect(find.text('You won: Free coffee'), findsOneWidget);
  });
}
