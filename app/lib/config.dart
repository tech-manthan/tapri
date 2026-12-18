/// Build-time settings. Pass with --dart-define, for example:
///   flutter run --dart-define=API_URL=http://10.0.2.2:8080
class AppConfig {
  /// The Tapri server. 10.0.2.2 is the host machine from the Android emulator.
  static const apiUrl = String.fromEnvironment('API_URL', defaultValue: 'http://10.0.2.2:8080');

  /// AdMob ad unit ids. The defaults are Google's public test ids; replace them
  /// with your own from the AdMob console for release builds.
  static const bannerAdUnit = String.fromEnvironment('ADMOB_BANNER', defaultValue: 'ca-app-pub-3940256099942544/6300978111');
  static const rewardedAdUnit = String.fromEnvironment('ADMOB_REWARDED', defaultValue: 'ca-app-pub-3940256099942544/5224354917');

  /// Set to false to run without any ads SDK (tests, screenshots).
  static const adsEnabled = bool.fromEnvironment('ADS', defaultValue: true);

  /// A release build must talk to the server over https: sessions and sign-in
  /// codes travel on this connection. Debug builds may use plain http for the
  /// emulator. Returns why the URL is refused, or null when it is fine.
  static String? checkApiUrl(String url, {required bool release}) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return 'API_URL is not a valid address.';
    if (release && u.scheme != 'https') return 'Release builds need an https API_URL.';
    if (u.scheme != 'https' && u.scheme != 'http') return 'API_URL must be http or https.';
    return null;
  }

  /// Where the web pages live (account deletion, grievance, privacy).
  static String page(String path) => '$apiUrl$path';
}
