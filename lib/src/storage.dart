import 'package:shared_preferences/shared_preferences.dart';

/// Key/value storage the SDK keeps its IDs, queue and push state in.
///
/// The default is [SharedPreferencesStorage]. Pass your own to
/// `TappdConfig.storage` if you keep app data somewhere else, or
/// [MemoryStorage] in tests.
abstract class TappdStorage {
  Future<String?> getString(String key);
  Future<void> setString(String key, String value);
  Future<void> remove(String key);
}

/// Storage that caches values in memory and can read them again from disk.
/// Geofencing reloads before reading its state, because a background isolate
/// may have changed it.
abstract class ReloadableStorage implements TappdStorage {
  Future<void> reload();
}

/// Storage backed by `shared_preferences`.
class SharedPreferencesStorage implements ReloadableStorage {
  SharedPreferencesStorage();

  SharedPreferences? _prefs;

  Future<SharedPreferences> get _p async =>
      _prefs ??= await SharedPreferences.getInstance();

  @override
  Future<String?> getString(String key) async => (await _p).getString(key);

  @override
  Future<void> reload() async {
    await (await _p).reload();
  }

  @override
  Future<void> setString(String key, String value) async {
    await (await _p).setString(key, value);
  }

  @override
  Future<void> remove(String key) async {
    await (await _p).remove(key);
  }
}

/// In-memory storage. Data is lost when the app stops: use it for tests only.
class MemoryStorage implements TappdStorage {
  MemoryStorage([Map<String, String>? initial]) : values = {...?initial};

  final Map<String, String> values;

  @override
  Future<String?> getString(String key) async => values[key];

  @override
  Future<void> setString(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    values.remove(key);
  }
}

/// Storage keys. They match the React Native SDK where the meaning is the same.
class StorageKeys {
  static const anonymousId = '_tappd_anonymous_id';
  static const externalId = '_tappd_external_id';
  static const userId = '_tappd_user_id';
  static const deviceId = '_tappd_device_id';
  static const firstLaunch = '_tappd_first_launch';
  static const timezone = '_tappd_timezone';
  static const queue = '_tappd_queue';
  static const pushToken = '_tappd_push_token';
  static const pushRegistration = '_tappd_push_registration';
  static const attributionTouches = '_tappd_attribution_touches';

  /// Queue of an SDK made with [TappdSDK.createForBackground], kept apart so
  /// the app and a background isolate never send the same request.
  static const backgroundQueue = '_tappd_queue_background';
}
