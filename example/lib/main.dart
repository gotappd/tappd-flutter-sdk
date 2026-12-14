import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tappd_flutter_sdk/firebase.dart';
import 'package:tappd_flutter_sdk/tappd_flutter_sdk.dart';

// Pass these with --dart-define. Use a test app, never production keys.
//   flutter run --dart-define=TAPPD_APP_ID=... \
//     --dart-define=TAPPD_API_URL=http://10.0.2.2:3002/api/v1/sdk
const appId = String.fromEnvironment('TAPPD_APP_ID');
const apiUrl = String.fromEnvironment('TAPPD_API_URL',
    defaultValue: 'https://sdk.tappd.io/api/v1/sdk');
const memberId = String.fromEnvironment('TAPPD_MEMBER_ID', defaultValue: 'member-123');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final tappd = appId.isEmpty
      ? null
      : await TappdSDK.initialize(const TappdConfig(
          appId: appId,
          apiUrl: apiUrl,
          debug: true,
        ));

  // Firebase is optional here: the example runs without google-services.json,
  // and you can register a test token by hand.
  var firebaseReady = false;
  try {
    await Firebase.initializeApp();
    firebaseReady = true;
  } catch (e) {
    debugPrint('Firebase not configured: $e');
  }

  if (tappd != null && firebaseReady) {
    // Your app keeps its own permission request, onMessage and background
    // handler. Tappd only registers the token and reports opens.
    await FirebaseMessaging.instance.requestPermission();
    final push = await TappdFirebaseMessaging.attach(tappd);
    await push.handleInitialMessage(
        await FirebaseMessaging.instance.getInitialMessage());
  }

  runApp(ExampleApp(tappd: tappd, firebaseReady: firebaseReady));
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key, required this.tappd, required this.firebaseReady});

  final TappdSDK? tappd;
  final bool firebaseReady;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tappd Flutter example',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF5A822B)),
      navigatorObservers: [TappdNavigatorObserver()],
      // Shows Tappd in-app messages above every screen.
      builder: (context, child) =>
          tappd == null ? child! : TappdInAppMessageHost(child: child!),
      initialRoute: '/',
      routes: {
        '/': (_) => HomeScreen(tappd: tappd, firebaseReady: firebaseReady),
        '/rewards': (_) => const RewardsScreen(),
      },
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.tappd, required this.firebaseReady});

  final TappdSDK? tappd;
  final bool firebaseReady;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _memberId = TextEditingController(text: memberId);
  final _email = TextEditingController(text: 'sam@example.com');
  final List<String> _log = [];

  void _show(String line) => setState(() => _log.insert(0, line));

  Future<void> _run(String label, Future<Object?> Function(TappdSDK t) fn) async {
    final t = widget.tappd;
    if (t == null) {
      _show('Set TAPPD_APP_ID to try the SDK');
      return;
    }
    final result = await fn(t);
    _show('$label: ${result ?? 'done'}');
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tappd;
    return Scaffold(
      appBar: AppBar(title: const Text('Tappd Flutter example')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(t == null
              ? 'No App ID. Run with --dart-define=TAPPD_APP_ID=...'
              : 'Anonymous ID: ${t.anonymousId}\n'
                  'Customer: ${t.externalId ?? 'not signed in'}\n'
                  'Push: ${widget.firebaseReady ? 'Firebase' : 'no Firebase, use a test token'}'),
          const SizedBox(height: 16),
          TextField(
              controller: _memberId,
              decoration: const InputDecoration(labelText: 'Member ID')),
          TextField(
              controller: _email,
              decoration: const InputDecoration(labelText: 'Email')),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => _run(
                'Identify',
                (t) => t.identify(TappdCustomer(
                      externalId: _memberId.text,
                      email: _email.text,
                      attributes: const {'stamps': 3},
                    ))),
            child: const Text('Sign in as this member'),
          ),
          OutlinedButton(
            onPressed: () => _run('Track',
                (t) => t.track('stamp.added', {'cafe': 'Brunswick', 'stamps': 4})),
            child: const Text('Add a stamp'),
          ),
          OutlinedButton(
            onPressed: () => _run('Register',
                (t) => t.setPushToken('example-test-token-${t.deviceId}')),
            child: const Text('Register a test push token'),
          ),
          OutlinedButton(
            onPressed: () => _run('Messages', (t) async {
              await t.inAppMessages.syncInAppMessages();
              return '${t.inAppMessages.cachedMessages.length} waiting';
            }),
            child: const Text('Check for messages'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(context).pushNamed('/rewards'),
            child: const Text('Open rewards'),
          ),
          TextButton(
            onPressed: () async {
              await _run('Reset', (t) async {
                await t.reset();
                return null;
              });
              setState(() {});
            },
            child: const Text('Sign out'),
          ),
          const Divider(),
          for (final line in _log) Text(line),
        ],
      ),
    );
  }
}

class RewardsScreen extends StatelessWidget {
  const RewardsScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Rewards')),
        body: const Center(child: Text('3 of 10 stamps')),
      );
}
