import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tappd_flutter_sdk/src/iam/iam_games.dart';
import 'package:tappd_flutter_sdk/src/iam/widgets/game_blocks.dart';

const prizes = [
  {'label': '10% off'},
  {'label': 'Free coffee', 'message': 'Show this at the counter'},
  {'label': 'Try again', 'win': false},
];

Map<String, dynamic> gameMessage(
  String type, {
  Map<String, dynamic> blockConfig = const {},
  Map<String, dynamic>? result,
  int pages = 1,
  int? revealPageIndex,
  int? autoAdvanceMs,
}) {
  final block = {
    'id': 'g1',
    'type': type,
    'order': 0,
    'config': {type: blockConfig},
  };
  return {
    '_id': 'msg-1',
    'config': {
      'game': {
        'prizes': prizes,
        if (result != null) 'result': result,
        if (revealPageIndex != null) 'revealPageIndex': revealPageIndex,
        if (autoAdvanceMs != null) 'autoAdvanceMs': autoAdvanceMs,
      },
      'pages': [
        {
          'id': 'p0',
          'blocks': [block],
        },
        for (var i = 1; i < pages; i++) {'id': 'p$i', 'blocks': <dynamic>[]},
      ],
    },
  };
}

Map<String, dynamic> firstBlock(Map<String, dynamic> message) =>
    ((message['config']['pages'] as List).first['blocks'] as List).first as Map<String, dynamic>;

const freeCoffee = IamGameResult(prizeIndex: 1, label: 'Free coffee', code: 'COFFEE10', message: 'Show this at the counter');

class Harness {
  Harness(Map<String, dynamic> message,
      {Future<IamGameResult> Function()? play, this.page = 0}) {
    controller = IamGameController(
      message: message,
      play: (id, type) {
        playCalls.add('$id:$type');
        return play != null ? play() : Future.value(freeCoffee);
      },
      track: (id, event, meta) => tracked.add(event),
      navigatePage: navigated.add,
      currentPage: () => page,
    );
  }

  late final IamGameController controller;
  final List<String> playCalls = [];
  final List<String> tracked = [];
  final List<int> navigated = [];
  int page;
}

Widget wrap(IamGameController ctl, Map<String, dynamic> block) => MediaQuery(
      data: const MediaQueryData(size: Size(400, 900)),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: IamGameScope(
          controller: ctl,
          child: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(width: 360, child: buildIamGameBlock(block)),
          ),
        ),
      ),
    );

void main() {
  setUp(resetIamGameStore);

  group('wheel geometry', () {
    test('slices split the wheel evenly with readable text', () {
      final s = wheelSlices(['A', 'B', 'C'], {
        'colors': ['#FFFFFF', '#000000']
      });
      expect(s.map((x) => x.startAngle), [0, 120, 240]);
      expect(s.map((x) => x.sweep).toSet(), {120});
      expect(s[0].centerAngle, 60);
      expect(s.map((x) => x.fill), ['#FFFFFF', '#000000', '#FFFFFF']);
      expect(s[0].textColor, '#111827');
      expect(s[1].textColor, '#FFFFFF');
      expect(wheelSlices(['A'], {'textColor': '#FF0000'}).single.textColor, '#FF0000');
      expect(wheelSlices(const [], {}), isEmpty);
    });

    test('default colors, and the last slice avoids matching the first', () {
      expect(wheelSlices(['A', 'B'], {}).map((x) => x.fill), defaultWheelColors);
      final s = wheelSlices(['A', 'B', 'C', 'D'], {
        'colors': ['#111111', '#222222', '#333333']
      });
      expect(s.map((x) => x.fill), ['#111111', '#222222', '#333333', '#222222']);
    });

    test('targetRotation stops the prize under the pointer', () {
      expect(targetRotation(0, 4, turns: 0), 315);
      expect(targetRotation(1, 4, turns: 0), 225);
      expect(targetRotation(0, 4), 6 * 360 + 315);
      // Jitter stays within 35% of a slice and is clamped.
      expect(targetRotation(0, 4, turns: 0, jitter: 5), 315 + 90 * 0.35);
      expect(targetRotation(0, 4, turns: 0, jitter: -1), 315 - 90 * 0.35);
    });

    test('labels shrink, then get cut short', () {
      expect(fitWheelLabel(' Hi ', 3), (text: 'Hi', fontSize: 11.0));
      expect(fitWheelLabel('Hi', 6).fontSize, 9.5);
      expect(fitWheelLabel('Hi', 9).fontSize, 8.0);
      final long = fitWheelLabel('A very long prize label here', 10);
      expect(long.fontSize, 6);
      expect(long.text, 'A very long pri…');
    });
  });

  group('scratch grid', () {
    test('a tap clears the tile under it', () {
      expect(tilesUnderStroke(5, 5, 5, 5, 120, 80, 4), [0]);
    });

    test('a stroke across the first row clears only that row', () {
      expect(tilesUnderStroke(0, 5, 120, 5, 120, 80, 4), List.generate(12, (i) => i));
    });

    test('clampNumber', () {
      expect(clampNumber(500, 160, 480, 280), 480);
      expect(clampNumber('200', 160, 480, 280), 200);
      expect(clampNumber(null, 160, 480, 280), 280);
      expect(clampNumber('', 160, 480, 280), 280);
      expect(clampNumber('abc', 160, 480, 280), 280);
    });
  });

  group('tokens and parsing', () {
    test('fillGameTokens fills, blanks and escapes', () {
      const r = IamGameResult(prizeIndex: 0, label: '<b>10% off</b>', code: 'SAVE10');
      expect(fillGameTokens('You won [[game.prize]], code [[ game.code ]]', r),
          'You won <b>10% off</b>, code SAVE10');
      expect(fillGameTokens('[[game.prize]]', r, html: true), '&lt;b&gt;10% off&lt;/b&gt;');
      expect(fillGameTokens('Code: [[game.code]] [[game.message]]', null), 'Code:  ');
      expect(fillGameTokens('No tokens', r), 'No tokens');
    });

    test('IamDeliveredGame.read', () {
      expect(IamDeliveredGame.read({}), isNull);
      expect(IamDeliveredGame.read({'game': {'prizes': []}}), isNull);
      final g = IamDeliveredGame.read({
        'game': {
          'prizes': [
            {'label': 'A', 'win': true},
            {'label': 'B', 'message': 'm'},
            'junk',
          ],
          'revealPageIndex': 2,
          'autoAdvanceMs': 800,
          'result': {'prizeIndex': 1, 'label': 'B', 'code': ''},
        }
      })!;
      expect(g.prizes.map((p) => p.label), ['A', 'B']);
      expect(g.prizes[0].win, isTrue);
      expect(g.prizes[1].win, isNull);
      expect(g.prizes[1].message, 'm');
      expect(g.revealPageIndex, 2);
      expect(g.autoAdvanceMs, 800);
      expect(g.result!.prizeIndex, 1);
      expect(g.result!.code, isNull, reason: 'an empty code means none');

      final bad = IamDeliveredGame.read({
        'game': {
          'prizes': [
            {'label': 'A'}
          ],
          'revealPageIndex': -1,
          'result': {'prizeIndex': -2},
        }
      })!;
      expect(bad.revealPageIndex, isNull);
      expect(bad.result, isNull);
    });

    test('parsePlayResponse', () {
      final r = parsePlayResponse({
        'success': true,
        'data': {'prizeIndex': 2, 'label': 'Try again', 'alreadyPlayed': true}
      });
      expect(r.prizeIndex, 2);
      expect(r.alreadyPlayed, isTrue);
      expect(() => parsePlayResponse({'success': false, 'message': 'Already played'}), throwsStateError);
      expect(() => parsePlayResponse({'success': true, 'data': {}}), throwsStateError);
    });

    test('isIamGameWin uses the prize flag, else the code', () {
      final g = IamDeliveredGame.read({
        'game': {'prizes': prizes}
      });
      expect(isIamGameWin(g, freeCoffee), isTrue);
      expect(isIamGameWin(g, const IamGameResult(prizeIndex: 0, label: '10% off')), isFalse);
      expect(isIamGameWin(g, const IamGameResult(prizeIndex: 2, label: 'Try again', code: 'X')), isFalse);
      expect(isIamGameWin(g, null), isFalse);
    });

    test('mixHexColors', () {
      expect(mixHexColors('#000000', '#FFFFFF', 0.5), '#808080');
      expect(mixHexColors('#000000', '#FFFFFF', 2), '#ffffff');
      expect(mixHexColors('red', '#FFFFFF', 0.5), 'red');
    });

    test('findFirstGameBlock searches pages and rows', () {
      final ref = findFirstGameBlock({
        'pages': [
          {
            'blocks': [
              {'id': 't', 'type': 'text', 'order': 0},
              {
                'id': 'r',
                'type': 'row',
                'order': 1,
                'config': {
                  'row': {
                    'cells': [
                      [
                        {'id': 's1', 'type': 'scratch', 'order': 0}
                      ]
                    ]
                  }
                }
              },
            ]
          }
        ]
      });
      expect(ref?.id, 's1');
      expect(ref?.type, 'scratch');
    });
  });

  group('IamGameController', () {
    testWidgets('double taps share one /play request', (tester) async {
      final done = Completer<IamGameResult>();
      final h = Harness(gameMessage('wheel'), play: () => done.future);
      final a = h.controller.requestPlay();
      final b = h.controller.requestPlay();
      expect(h.controller.state.phase, IamGamePhase.playing);
      done.complete(freeCoffee);
      expect(await a, same(await b));
      expect(h.playCalls, ['msg-1:wheel']);
      expect(h.controller.state.phase, IamGamePhase.revealing);
      // Once there is a result, it is returned without another call.
      expect((await h.controller.requestPlay())!.label, 'Free coffee');
      expect(h.playCalls, hasLength(1));
      h.controller.dispose();
    });

    testWidgets('a failed play records the error and lets the customer retry', (tester) async {
      var fail = true;
      final h = Harness(gameMessage('wheel'),
          play: () => fail ? Future.error(Exception('offline')) : Future.value(freeCoffee));
      expect(await h.controller.requestPlay(), isNull);
      expect(h.controller.state.phase, IamGamePhase.idle);
      expect(h.controller.state.error, iamGameErrorText);
      fail = false;
      expect((await h.controller.requestPlay())!.prizeIndex, 1);
      expect(h.controller.state.error, isNull);
      h.controller.dispose();
    });

    testWidgets('finishReveal fills tokens and moves to revealPageIndex after autoAdvanceMs', (tester) async {
      final h = Harness(gameMessage('wheel', pages: 3, revealPageIndex: 2, autoAdvanceMs: 800));
      expect(h.controller.fill('[[game.prize]]'), '');
      await h.controller.requestPlay();
      expect(h.controller.fill('[[game.prize]]'), '', reason: 'blank until revealed');
      h.controller.finishReveal();
      expect(h.controller.state.phase, IamGamePhase.revealed);
      expect(h.controller.fill('Won [[game.prize]]'), 'Won Free coffee');
      await tester.pump(const Duration(milliseconds: 799));
      expect(h.navigated, isEmpty);
      await tester.pump(const Duration(milliseconds: 2));
      expect(h.navigated, [2]);
      h.controller.dispose();
    });

    testWidgets('without revealPageIndex it moves to the next page after 1.5 s', (tester) async {
      final h = Harness(gameMessage('wheel', pages: 2));
      await h.controller.requestPlay();
      h.controller.finishReveal();
      await tester.pump(const Duration(milliseconds: 1499));
      expect(h.navigated, isEmpty);
      await tester.pump(const Duration(milliseconds: 2));
      expect(h.navigated, [1]);
      h.controller.dispose();
    });

    testWidgets('finishReveal(advance: false) and single-page messages stay put', (tester) async {
      final h = Harness(gameMessage('wheel', pages: 2));
      await h.controller.requestPlay();
      h.controller.finishReveal(advance: false);
      await tester.pump(const Duration(seconds: 3));
      expect(h.navigated, isEmpty);
      h.controller.dispose();

      resetIamGameStore();
      final single = Harness(gameMessage('wheel'));
      await single.controller.requestPlay();
      single.controller.finishReveal();
      await tester.pump(const Duration(seconds: 3));
      expect(single.navigated, isEmpty);
      single.controller.dispose();
    });

    testWidgets('state survives a new controller for the same message', (tester) async {
      final a = Harness(gameMessage('wheel'));
      await a.controller.requestPlay();
      a.controller.finishReveal();
      a.controller.dispose();
      final b = Harness(gameMessage('wheel'));
      expect(b.controller.state.phase, IamGamePhase.revealed);
      expect(b.controller.state.result!.label, 'Free coffee');
      b.controller.dispose();
    });
  });

  group('wheel block', () {
    testWidgets('a tap spins once and reveals the prize', (tester) async {
      final message = gameMessage('wheel');
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      expect(find.text('Free coffee'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('tappd-wheel')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('tappd-wheel')));
      await tester.pumpAndSettle();

      expect(h.playCalls, ['msg-1:wheel']);
      expect(h.controller.state.phase, IamGamePhase.revealed);
      expect(find.text('Free coffee'), findsOneWidget);
      expect(find.text('Show this at the counter'), findsOneWidget);
      h.controller.dispose();
    });

    testWidgets('the play_game button (controller.start) spins the mounted wheel', (tester) async {
      final message = gameMessage('wheel', blockConfig: {'rimLights': true, 'rimWidth': 8, 'hubText': 'SPIN'});
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      expect(find.text('SPIN'), findsOneWidget);
      h.controller.start();
      await tester.pump();
      expect(h.controller.state.phase, isNot(IamGamePhase.idle));
      await tester.pumpAndSettle();
      expect(h.playCalls, hasLength(1));
      expect(h.controller.state.phase, IamGamePhase.revealed);
      h.controller.dispose();
    });

    testWidgets('a result from the server shows without spinning', (tester) async {
      final message = gameMessage('wheel', result: {'prizeIndex': 1, 'label': 'Free coffee'});
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      expect(h.controller.state.phase, IamGamePhase.revealed);
      expect(h.controller.state.fromServer, isTrue);
      expect(find.text('Free coffee'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tappd-wheel')));
      await tester.pumpAndSettle();
      expect(h.playCalls, isEmpty);
      h.controller.dispose();
    });

    testWidgets('an error is shown and the wheel can be spun again', (tester) async {
      final message = gameMessage('wheel');
      var fail = true;
      final h = Harness(message, play: () => fail ? Future.error(Exception('x')) : Future.value(freeCoffee));
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      await tester.tap(find.byKey(const ValueKey('tappd-wheel')));
      await tester.pumpAndSettle();
      expect(find.text(iamGameErrorText), findsOneWidget);
      fail = false;
      await tester.tap(find.byKey(const ValueKey('tappd-wheel')));
      await tester.pumpAndSettle();
      expect(find.text(iamGameErrorText), findsNothing);
      expect(h.controller.state.phase, IamGamePhase.revealed);
      h.controller.dispose();
    });

    testWidgets('confetti on a win does not break the reveal', (tester) async {
      final message = gameMessage('wheel', blockConfig: {
        'confetti': true,
        'confettiColors': ['#5A822B']
      });
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      await tester.tap(find.byKey(const ValueKey('tappd-wheel')));
      await tester.pumpAndSettle();
      expect(h.controller.state.phase, IamGamePhase.revealed);
      expect(tester.takeException(), isNull);
      h.controller.dispose();
    });

    testWidgets('a block that is not the game block renders nothing', (tester) async {
      final message = gameMessage('wheel');
      final h = Harness(message);
      final other = {...firstBlock(message), 'id': 'other'};
      await tester.pumpWidget(wrap(h.controller, other));
      expect(find.byKey(const ValueKey('tappd-wheel')), findsNothing);
      h.controller.dispose();
    });
  });

  group('scratch block', () {
    Future<void> scratchEverything(WidgetTester tester) async {
      final cover = find.byKey(const ValueKey('tappd-scratch-cover'));
      final rect = tester.getRect(cover);
      final g = await tester.startGesture(rect.topLeft + const Offset(2, 2));
      for (var row = 0; row < 9; row++) {
        final y = rect.top + 2 + row * (rect.height - 4) / 8;
        await g.moveTo(Offset(row.isEven ? rect.right - 2 : rect.left + 2, y));
        await g.moveTo(Offset(row.isEven ? rect.right - 2 : rect.left + 2, y + (rect.height - 4) / 16));
      }
      await g.up();
    }

    testWidgets('scratching past the threshold reveals the prize', (tester) async {
      final message = gameMessage('scratch', blockConfig: {'showCode': true, 'revealSubtext': 'Code inside'});
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      expect(find.text('Scratch here'), findsOneWidget);

      await scratchEverything(tester);
      await tester.pumpAndSettle();

      expect(h.playCalls, ['msg-1:scratch']);
      expect(h.controller.state.phase, IamGamePhase.revealed);
      expect(find.byKey(const ValueKey('tappd-scratch-cover')), findsNothing);
      expect(find.text('Free coffee'), findsOneWidget);
      expect(find.text('COFFEE10'), findsOneWidget);
      h.controller.dispose();
    });

    testWidgets('a short scratch starts the play but keeps the cover', (tester) async {
      final message = gameMessage('scratch', blockConfig: {'threshold': 0.9});
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      await tester.drag(find.byKey(const ValueKey('tappd-scratch-cover')), const Offset(30, 0));
      await tester.pumpAndSettle();
      expect(h.playCalls, hasLength(1));
      expect(h.controller.state.phase, IamGamePhase.revealing);
      expect(find.byKey(const ValueKey('tappd-scratch-cover')), findsOneWidget);
      h.controller.dispose();
    });

    testWidgets('play_game clears the whole card', (tester) async {
      final message = gameMessage('scratch', blockConfig: {'coverStyle': 'foil', 'coverPattern': 'sparkle'});
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      h.controller.start();
      await tester.pumpAndSettle();
      expect(h.controller.state.phase, IamGamePhase.revealed);
      expect(find.byKey(const ValueKey('tappd-scratch-cover')), findsNothing);
      h.controller.dispose();
    });

    testWidgets('a result from the server shows the prize with no cover', (tester) async {
      final message = gameMessage('scratch', result: {'prizeIndex': 1, 'label': 'Free coffee'});
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      expect(find.byKey(const ValueKey('tappd-scratch-cover')), findsNothing);
      expect(find.text('Free coffee'), findsOneWidget);
      expect(h.playCalls, isEmpty);
      h.controller.dispose();
    });

    testWidgets('a failed play puts the cover back', (tester) async {
      final message = gameMessage('scratch');
      final h = Harness(message, play: () => Future.error(Exception('x')));
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      await scratchEverything(tester);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tappd-scratch-cover')), findsOneWidget);
      expect(find.text(iamGameErrorText), findsOneWidget);
      h.controller.dispose();
    });
  });

  group('gift box block', () {
    testWidgets('tapping a box opens it and shows the prize', (tester) async {
      final message = gameMessage('giftbox', blockConfig: {'count': 4, 'boxMark': 'number'});
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      expect(find.byKey(const ValueKey('tappd-giftbox-3')), findsOneWidget);
      expect(find.text('4'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tappd-giftbox-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tappd-giftbox-2')));
      await tester.pumpAndSettle();

      expect(h.playCalls, ['msg-1:giftbox']);
      expect(h.controller.state.phase, IamGamePhase.revealed);
      expect(h.controller.state.openedIndex, 1);
      expect(find.text('Free coffee'), findsOneWidget);
      expect(find.text('Show this at the counter'), findsOneWidget);
      h.controller.dispose();
    });

    testWidgets('badge style shows the code', (tester) async {
      final message = gameMessage('giftbox', blockConfig: {'revealStyle': 'badge', 'showCode': true});
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      await tester.tap(find.byKey(const ValueKey('tappd-giftbox-0')));
      await tester.pumpAndSettle();
      expect(find.text('COFFEE10'), findsOneWidget);
      h.controller.dispose();
    });

    testWidgets('play_game opens a box', (tester) async {
      final message = gameMessage('giftbox');
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      h.controller.start();
      await tester.pumpAndSettle();
      expect(h.controller.state.phase, IamGamePhase.revealed);
      expect(h.controller.state.openedIndex, isNotNull);
      h.controller.dispose();
    });

    testWidgets('a result from the server shows the middle box open', (tester) async {
      final message = gameMessage('giftbox', result: {'prizeIndex': 1, 'label': 'Free coffee'});
      final h = Harness(message);
      await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
      expect(find.text('Free coffee'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tappd-giftbox-0')));
      await tester.pumpAndSettle();
      expect(h.playCalls, isEmpty);
      h.controller.dispose();
    });
  });

  group('animations', () {
    testWidgets('scratch hints and gift box idle animations run until played', (tester) async {
      for (final hint in ['shine', 'swipe']) {
        resetIamGameStore();
        final message = gameMessage('scratch', blockConfig: {'hint': hint});
        final h = Harness(message);
        await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        h.controller.dispose();
      }
      for (final anim in ['wiggle', 'float', 'pulse']) {
        resetIamGameStore();
        final message = gameMessage('giftbox', blockConfig: {'idleAnimation': anim, 'boxColors': ['#5A822B', '#081B30']});
        final h = Harness(message);
        await tester.pumpWidget(wrap(h.controller, firstBlock(message)));
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(tester.takeException(), isNull);
        // Opening a box stops the idle loop, so everything settles.
        await tester.tap(find.byKey(const ValueKey('tappd-giftbox-0')));
        await tester.pumpAndSettle();
        expect(h.controller.state.phase, IamGamePhase.revealed);
        await tester.pumpWidget(const SizedBox());
        h.controller.dispose();
      }
    });

    testWidgets('reduce motion spins the wheel in a fraction of the time', (tester) async {
      final message = gameMessage('wheel');
      final h = Harness(message);
      await tester.pumpWidget(MediaQuery(
        data: const MediaQueryData(size: Size(400, 900), disableAnimations: true),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: IamGameScope(controller: h.controller, child: buildIamGameBlock(firstBlock(message))),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('tappd-wheel')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: wheelReducedSpinMs + 50));
      expect(h.controller.state.phase, IamGamePhase.revealed);
      h.controller.dispose();
    });
  });

  testWidgets('copyGameCode writes to the clipboard', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    expect(await copyGameCode('SAVE10'), isTrue);
    expect(copied, 'SAVE10');
    expect(await copyGameCode(''), isFalse);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });
}
