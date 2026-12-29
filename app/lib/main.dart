import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'config.dart';
import 'core/api.dart';
import 'core/session.dart';
import 'screens/profile_setup_screen.dart';
import 'screens/shell.dart';
import 'screens/sign_up_screen.dart';
import 'screens/welcome_screen.dart';
import 'services/ads.dart';
import 'services/auth_service.dart';
import 'services/billing.dart';
import 'services/media.dart';
import 'state/app_state.dart';
import 'theme.dart';
import 'widgets/common.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final badUrl = AppConfig.checkApiUrl(AppConfig.apiUrl, release: kReleaseMode);
  if (badUrl != null) {
    // Refuse to run rather than send sign-in codes and sessions in the clear.
    runApp(MaterialApp(home: Scaffold(body: Center(child: Text(badUrl)))));
    return;
  }
  final client = ApiClient(AppConfig.apiUrl);
  final AdsService ads = AppConfig.adsEnabled ? AdMobAds() : const NoAds();
  final app = AppState(client: client, auth: ServerPhoneAuth(client), session: SessionStore(), ads: ads, billing: PlayBilling(), translator: MlKitTranslator());
  runApp(TapriApp(state: app));
  ads.init();
  app.boot();
}

class TapriApp extends StatelessWidget {
  final AppState state;
  const TapriApp({super.key, required this.state});

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider.value(
        value: state,
        child: MaterialApp(
          title: 'Tapri',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          home: const Root(),
        ),
      );
}

/// Picks the first screen from where the person is in sign-up.
class Root extends StatelessWidget {
  const Root({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return switch (app.stage) {
      Stage.loading => const SplashScreen(),
      Stage.signedOut => const WelcomeScreen(),
      Stage.needsProfile => (app.me?.needsBirthDate ?? true) || !(app.me?.rulesAccepted ?? false)
          ? const AgeGateScreen()
          : const ProfileSetupScreen(),
      Stage.ready => const Shell(),
    };
  }
}

class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: TapriColors.of(context).primary,
        body: const Center(child: TapriLogo(size: 120)),
      );
}
