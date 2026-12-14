import 'dart:math';

final Random _random = Random.secure();

const String _alphabet = '0123456789abcdefghijklmnopqrstuvwxyz';

/// Builds an ID in the same shape as the React Native SDK:
/// `<prefix>_<13 random base36 chars><time in base36>`.
String generateId(String prefix, {DateTime? now}) {
  final buffer = StringBuffer('${prefix}_');
  for (var i = 0; i < 13; i++) {
    buffer.write(_alphabet[_random.nextInt(_alphabet.length)]);
  }
  buffer.write((now ?? DateTime.now()).millisecondsSinceEpoch.toRadixString(36));
  return buffer.toString();
}
