import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// Keeps the sign-in token and a random install id on the phone.
class SessionStore {
  static const _tokenKey = 'session_token';
  static const _deviceKey = 'device_id';

  Future<String?> readToken() async => (await SharedPreferences.getInstance()).getString(_tokenKey);

  Future<void> saveToken(String? token) async {
    final p = await SharedPreferences.getInstance();
    if (token == null) {
      await p.remove(_tokenKey);
    } else {
      await p.setString(_tokenKey, token);
    }
  }

  /// A random id made on first launch, used to limit accounts per phone
  /// and to enforce bans. It holds nothing about the person.
  Future<String> deviceId() async {
    final p = await SharedPreferences.getInstance();
    var id = p.getString(_deviceKey);
    if (id == null) {
      final r = Random.secure();
      id = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      await p.setString(_deviceKey, id);
    }
    return id;
  }
}
