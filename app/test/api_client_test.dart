import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tapri/core/api.dart';

void main() {
  test('sends the token and parses JSON', () async {
    late http.Request seen;
    final api = ApiClient('https://x', token: 'abc', client: MockClient((r) async {
      seen = r;
      return http.Response(jsonEncode({'ok': true}), 200);
    }));
    final r = await api.post('/match/join', {'mode': 'text'});
    expect(r['ok'], isTrue);
    expect(seen.url.toString(), 'https://x/v1/match/join');
    expect(seen.headers['authorization'], 'Bearer abc');
    expect(jsonDecode(seen.body), {'mode': 'text'});
  });

  test('turns server errors into ApiException with the server message', () async {
    final api = ApiClient('https://x', client: MockClient((_) async => http.Response(
        jsonEncode({'error': 'cooldown', 'message': 'Wait a moment.', 'retry_after_secs': 5}), 429)));
    expect(
      () => api.get('/match/poll'),
      throwsA(isA<ApiException>()
          .having((e) => e.code, 'code', 'cooldown')
          .having((e) => e.message, 'message', 'Wait a moment.')
          .having((e) => e.retryAfterSecs, 'retry', 5)),
    );
  });

  test('401 calls onUnauthorized', () async {
    var called = false;
    final api = ApiClient('https://x', client: MockClient((_) async => http.Response('', 401)))..onUnauthorized = () => called = true;
    await expectLater(api.get('/me'), throwsA(isA<ApiException>()));
    expect(called, isTrue);
  });

  test('network failure gives a friendly message', () async {
    final api = ApiClient('https://x', client: MockClient((_) async => throw Exception('down')));
    await expectLater(api.get('/me'), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'network')));
  });

  test('non-JSON error body still works', () async {
    final api = ApiClient('https://x', client: MockClient((_) async => http.Response('<html>bad gateway</html>', 502)));
    await expectLater(api.get('/me'), throwsA(isA<ApiException>().having((e) => e.status, 'status', 502)));
  });
}
