import '../core/api.dart';
import '../core/models.dart';

/// Phone sign-in. Kept behind an interface so the SMS provider can change
/// (MSG91 today, Firebase or another later) without touching the screens.
abstract class PhoneAuthService {
  /// Sends a 6-digit code by SMS. Returns how many seconds until a resend.
  Future<int> sendCode(String phone);

  /// Checks the code and returns a session.
  Future<AuthResult> verify(String phone, String code, String deviceId);
}

class AuthResult {
  final String token;
  final bool newUser;
  final Me me;
  const AuthResult(this.token, this.newUser, this.me);
}

/// Uses the Tapri server's /v1/auth endpoints, which talk to the SMS provider.
class ServerPhoneAuth implements PhoneAuthService {
  final ApiClient api;
  ServerPhoneAuth(this.api);

  @override
  Future<int> sendCode(String phone) async {
    final r = await api.post('/auth/otp', {'phone': phone});
    return (r['resend_after_secs'] as num?)?.toInt() ?? 30;
  }

  @override
  Future<AuthResult> verify(String phone, String code, String deviceId) async {
    final r = await api.post('/auth/verify', {'phone': phone, 'code': code, 'device_id': deviceId});
    return AuthResult(r['token'] as String, r['new_user'] == true, Me.fromJson((r['me'] as Map).cast<String, dynamic>()));
  }
}

/// Normalises an Indian mobile number to +91XXXXXXXXXX, or returns null.
String? normalizeIndianPhone(String input) {
  var d = input.replaceAll(RegExp(r'[^0-9]'), '');
  if (d.length == 12 && d.startsWith('91')) d = d.substring(2);
  if (d.length == 11 && d.startsWith('0')) d = d.substring(1);
  if (d.length != 10 || !RegExp(r'^[6-9]').hasMatch(d)) return null;
  return '+91$d';
}

/// Whole years between [dob] and [today].
int ageOn(DateTime dob, DateTime today) {
  var age = today.year - dob.year;
  if (today.month < dob.month || (today.month == dob.month && today.day < dob.day)) age--;
  return age;
}
