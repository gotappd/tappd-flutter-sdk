import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'version.dart';

/// The server answered with a status outside 2xx.
class TappdHttpException implements Exception {
  TappdHttpException(this.statusCode, this.body, {this.path});

  final int statusCode;
  final String body;
  final String? path;

  /// 408, 425, 429 and 5xx are worth retrying. Other 4xx mean the request
  /// itself is wrong (or the customer doesn't exist yet) and will never succeed.
  bool get isRetryable =>
      statusCode == 408 ||
      statusCode == 425 ||
      statusCode == 429 ||
      statusCode >= 500;

  /// The `error` or `message` field of a JSON error body, when there is one.
  String? get serverMessage {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final m = decoded['message'] ?? decoded['error'];
        if (m != null) return m.toString();
      }
    } catch (_) {}
    return null;
  }

  @override
  String toString() =>
      'TappdHttpException($statusCode${path != null ? ' $path' : ''}: ${serverMessage ?? body})';
}

/// Talks to the Tappd SDK API (`/api/v1/sdk`). Every request carries the App ID,
/// in the body for POST and in the `X-App-Id` header for both.
class TappdApiClient {
  TappdApiClient({
    required String apiUrl,
    required this.appId,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 15),
  })  : apiUrl = apiUrl.endsWith('/')
            ? apiUrl.substring(0, apiUrl.length - 1)
            : apiUrl,
        _client = httpClient ?? http.Client(),
        _ownsClient = httpClient == null;

  final String apiUrl;
  final String appId;
  final Duration timeout;
  final http.Client _client;
  final bool _ownsClient;

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'X-App-Id': appId,
        'X-Tappd-Sdk': '$sdkName/$sdkVersion',
      };

  /// POSTs [body] (plus `appId`) and returns the decoded JSON response.
  /// Throws [TappdHttpException] for non-2xx answers and lets network errors
  /// (SocketException, http.ClientException, TimeoutException) through.
  Future<Map<String, dynamic>> post(
      String path, Map<String, dynamic> body) async {
    final payload = <String, dynamic>{...withoutNulls(body), 'appId': appId};
    final response = await _client
        .post(Uri.parse('$apiUrl$path'),
            headers: _headers, body: jsonEncode(payload))
        .timeout(timeout);
    return _decode(path, response);
  }

  Future<Map<String, dynamic>> get(String path,
      [Map<String, String?>? params]) async {
    final query = <String, String>{};
    params?.forEach((k, v) {
      if (v != null) query[k] = v;
    });
    final uri = Uri.parse('$apiUrl$path')
        .replace(queryParameters: query.isEmpty ? null : query);
    final response =
        await _client.get(uri, headers: _headers).timeout(timeout);
    return _decode(path, response);
  }

  Map<String, dynamic> _decode(String path, http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw TappdHttpException(response.statusCode, response.body, path: path);
    }
    if (response.body.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) return decoded;
      return <String, dynamic>{'data': decoded};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  void close() {
    if (_ownsClient) _client.close();
  }
}

/// Drops null values (recursively in maps) so payloads match what
/// `JSON.stringify` sends from the JavaScript SDKs.
Map<String, dynamic> withoutNulls(Map<String, dynamic> input) {
  final out = <String, dynamic>{};
  input.forEach((key, value) {
    if (value == null) return;
    if (value is Map<String, dynamic>) {
      out[key] = withoutNulls(value);
    } else {
      out[key] = value;
    }
  });
  return out;
}
