import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

import 'helpers.dart';

void main() {
  testWidgets('tracks named page routes and skips dialogs', (tester) async {
    final server = FakeTappdServer();
    final clock = TestClock();
    late TappdSDK sdk;
    await tester.runAsync(() async {
      sdk = await createSdk(server, clock: clock);
    });
    final navKey = GlobalKey<NavigatorState>();

    Route<void> page(RouteSettings settings) => PageRouteBuilder<void>(
          settings: settings,
          pageBuilder: (_, __, ___) => Text(settings.name ?? ''),
        );

    await tester.pumpWidget(WidgetsApp(
      navigatorKey: navKey,
      color: const Color(0xFF5A822B),
      navigatorObservers: [TappdNavigatorObserver(sdk: sdk)],
      initialRoute: '/',
      onGenerateRoute: page,
    ));

    clock.advance(const Duration(seconds: 3));
    navKey.currentState!.pushNamed('/menu').ignore();
    await tester.pumpAndSettle();

    showGeneralDialog<void>(
      context: navKey.currentContext!,
      routeSettings: const RouteSettings(name: 'dialog'),
      pageBuilder: (_, __, ___) => const Text('dialog'),
    ).ignore();
    await tester.pumpAndSettle();
    navKey.currentState!.pop();
    await tester.pumpAndSettle();

    clock.advance(const Duration(seconds: 4));
    navKey.currentState!.pop();
    await tester.pumpAndSettle();

    // Requests made inside the widget test zone complete as it pumps.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final viewed = server
        .events('screen.viewed')
        .map((r) => '${r.body['properties']['screenName']}:'
            '${r.body['properties']['duration']}')
        .toList();
    expect(viewed, ['/:3', '/menu:4']);
    sdk.dispose();
  });
}
