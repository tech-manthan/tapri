import 'dart:convert';

import 'package:http/http.dart' as http;

/// An error the server sent back, with a message that's safe to show.
class ApiException implements Exception {
  final int status;
  final String code;
  final String message;
  final int? retryAfterSecs;
  ApiException(this.status, this.code, this.message, {this.retryAfterSecs});

  @override
  String toString() => 'ApiException($status, $code, $message)';
}

/// Thin JSON client for the Tapri server.
class ApiClient {
  final String baseUrl;
  final http.Client _http;
  String? token;

  /// Called when the server says the session is no longer valid.
  void Function()? onUnauthorized;

  ApiClient(this.baseUrl, {http.Client? client, this.token}) : _http = client ?? http.Client();

  Future<Map<String, dynamic>> get(String path) => _send('GET', path);
  Future<Map<String, dynamic>> post(String path, [Object? body]) => _send('POST', path, body);
  Future<Map<String, dynamic>> put(String path, [Object? body]) => _send('PUT', path, body);
  Future<Map<String, dynamic>> delete(String path) => _send('DELETE', path);

  Future<Map<String, dynamic>> _send(String method, String path, [Object? body]) async {
    final uri = Uri.parse('$baseUrl/v1$path');
    final req = http.Request(method, uri);
    req.headers['accept'] = 'application/json';
    if (token != null) req.headers['authorization'] = 'Bearer $token';
    if (body != null) {
      req.headers['content-type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    http.StreamedResponse res;
    try {
      res = await _http.send(req).timeout(const Duration(seconds: 15));
    } catch (_) {
      throw ApiException(0, 'network', "Can't reach Tapri. Check your internet and try again.");
    }
    final text = await res.stream.bytesToString();
    Map<String, dynamic> json = {};
    if (text.isNotEmpty) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map<String, dynamic>) json = decoded;
      } catch (_) {}
    }
    if (res.statusCode >= 200 && res.statusCode < 300) return json;
    if (res.statusCode == 401) onUnauthorized?.call();
    throw ApiException(
      res.statusCode,
      (json['error'] as String?) ?? 'error',
      (json['message'] as String?) ?? 'Something went wrong. Try again.',
      retryAfterSecs: json['retry_after_secs'] as int?,
    );
  }
}
