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

  /// Where the web pages live (account deletion, grievance, privacy).
  static String page(String path) => '$apiUrl$path';
}
