import 'package:flutter/widgets.dart';

import 'tappd_sdk.dart';

/// Returns the screen name for a route, or null to skip it.
typedef TappdScreenNameExtractor = String? Function(RouteSettings settings);

String? defaultScreenName(RouteSettings settings) {
  final name = settings.name;
  if (name == null || name.isEmpty) return null;
  return name;
}

/// Tracks screen time from navigation. Add it to `MaterialApp.navigatorObservers`
/// or to `GoRouter(observers: [...])`.
///
/// Routes are named by `RouteSettings.name`. With go_router, give your routes
/// a `name:` (or pass [screenName]) so screens have readable names. Dialogs and
/// bottom sheets are skipped: only [PageRoute]s count.
class TappdNavigatorObserver extends NavigatorObserver {
  TappdNavigatorObserver({TappdSDK? sdk, TappdScreenNameExtractor? screenName})
      : _sdk = sdk,
        _screenName = screenName ?? defaultScreenName;

  final TappdSDK? _sdk;
  final TappdScreenNameExtractor _screenName;

  TappdSDK? get _target =>
      _sdk ?? (TappdSDK.isInitialized ? TappdSDK.instance : null);

  void _show(Route<dynamic>? route) {
    if (route is! PageRoute) return;
    final name = _screenName(route.settings);
    if (name == null) return;
    _target?.trackScreen(name);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _show(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _show(newRoute);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute) _show(previousRoute);
  }
}
