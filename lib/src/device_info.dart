import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

/// Platform name the Tappd API expects (`android` or `ios`).
String tappdPlatformName([TargetPlatform? platform]) {
  switch (platform ?? defaultTargetPlatform) {
    case TargetPlatform.iOS:
      return 'ios';
    case TargetPlatform.android:
      return 'android';
    default:
      return (platform ?? defaultTargetPlatform).name.toLowerCase();
  }
}

/// What the SDK knows about the device. Sent with push registration.
class TappdDeviceInfo {
  const TappdDeviceInfo({
    required this.platform,
    this.osName,
    this.osVersion,
    this.deviceModel,
    this.deviceBrand,
    this.deviceName,
    this.carrier,
  });

  final String platform;
  final String? osName;
  final String? osVersion;
  final String? deviceModel;
  final String? deviceBrand;
  final String? deviceName;
  final String? carrier;

  /// A readable label for the `last_device_name` system attribute.
  String? get label {
    if (deviceName != null && deviceName!.isNotEmpty) return deviceName;
    final parts = [deviceBrand, deviceModel]
        .whereType<String>()
        .where((p) => p.isNotEmpty)
        .toList();
    return parts.isEmpty ? null : parts.join(' ');
  }
}

/// Reads device details and the IANA timezone. Replace it in tests.
abstract class TappdDeviceInfoProvider {
  Future<TappdDeviceInfo> deviceInfo();

  /// IANA timezone name, for example `Australia/Sydney`. Null if unknown.
  Future<String?> timezone();
}

/// Default provider: `device_info_plus` and `flutter_timezone`.
class PlatformDeviceInfoProvider implements TappdDeviceInfoProvider {
  PlatformDeviceInfoProvider();

  TappdDeviceInfo? _cached;

  @override
  Future<TappdDeviceInfo> deviceInfo() async {
    if (_cached != null) return _cached!;
    final platform = tappdPlatformName();
    try {
      final plugin = DeviceInfoPlugin();
      if (defaultTargetPlatform == TargetPlatform.android) {
        final a = await plugin.androidInfo;
        return _cached = TappdDeviceInfo(
          platform: platform,
          osName: 'Android',
          osVersion: a.version.release,
          deviceModel: a.model,
          deviceBrand: a.brand,
          deviceName: a.model,
        );
      }
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final i = await plugin.iosInfo;
        return _cached = TappdDeviceInfo(
          platform: platform,
          osName: i.systemName,
          osVersion: i.systemVersion,
          deviceModel: i.utsname.machine,
          deviceBrand: 'Apple',
          deviceName: i.model,
        );
      }
    } catch (_) {
      // Fall through to the minimal record.
    }
    return _cached = TappdDeviceInfo(platform: platform);
  }

  @override
  Future<String?> timezone() async {
    try {
      final tz = await FlutterTimezone.getLocalTimezone();
      return _timezoneName(tz);
    } catch (_) {
      return null;
    }
  }

  // flutter_timezone returns a String up to 4.x and a TimezoneInfo from 5.x.
  static String? _timezoneName(Object? tz) {
    if (tz == null) return null;
    if (tz is String) return tz.isEmpty ? null : tz;
    try {
      final dynamic d = tz;
      final Object? id = d.identifier;
      if (id is String && id.isNotEmpty) return id;
    } catch (_) {}
    return null;
  }
}
