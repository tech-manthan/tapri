import 'dart:async';

import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:material_ui/material_ui.dart';

import '../config.dart';

/// Ads, kept behind an interface so tests and Plus users get none.
/// Rule from the plan: no ad ever covers or interrupts a live chat. Banners
/// only show on the waiting screen and between chats.
abstract class AdsService {
  Future<void> init();

  /// A 320x50 banner, or an empty box when ads are off.
  Widget banner();

  /// Shows a rewarded ad. Completes true only if the person watched it through.
  /// [userTag] goes to AdMob's server-side verification callback, so the
  /// server can grant the reward from Google's signed callback instead of
  /// trusting the app.
  Future<bool> showRewarded({String? userTag});
}

class NoAds implements AdsService {
  const NoAds();
  @override
  Future<void> init() async {}
  @override
  Widget banner() => const SizedBox.shrink();
  @override
  Future<bool> showRewarded({String? userTag}) async => false;
}

class AdMobAds implements AdsService {
  bool _ready = false;

  @override
  Future<void> init() async {
    try {
      await MobileAds.instance.initialize();
      // Not for children, and no personalised ads until consent is wired up.
      await MobileAds.instance.updateRequestConfiguration(RequestConfiguration(
        ageRestrictedTreatment: AgeRestrictedTreatment.unspecified,
        maxAdContentRating: MaxAdContentRating.t,
      ));
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  @override
  Widget banner() => _ready ? const _Banner() : const SizedBox.shrink();

  @override
  Future<bool> showRewarded({String? userTag}) async {
    if (!_ready) return false;
    final done = Completer<bool>();
    var earned = false;
    await RewardedAd.load(
      adUnitId: AppConfig.rewardedAdUnit,
      request: const AdRequest(nonPersonalizedAds: true),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          final options = rewardOptionsFor(userTag);
          if (options != null) ad.setServerSideOptions(options);
          ad.fullScreenContentCallback = FullScreenContentCallback(
            onAdDismissedFullScreenContent: (ad) {
              ad.dispose();
              if (!done.isCompleted) done.complete(earned);
            },
            onAdFailedToShowFullScreenContent: (ad, _) {
              ad.dispose();
              if (!done.isCompleted) done.complete(false);
            },
          );
          ad.show(onUserEarnedReward: (_, _) => earned = true);
        },
        onAdFailedToLoad: (_) {
          if (!done.isCompleted) done.complete(false);
        },
      ),
    );
    return done.future;
  }
}

class _Banner extends StatefulWidget {
  const _Banner();
  @override
  State<_Banner> createState() => _BannerState();
}

class _BannerState extends State<_Banner> {
  BannerAd? _ad;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _ad = BannerAd(
      adUnitId: AppConfig.bannerAdUnit,
      size: AdSize.banner,
      request: const AdRequest(nonPersonalizedAds: true),
      listener: BannerAdListener(
        onAdLoaded: (_) => mounted ? setState(() => _loaded = true) : null,
        onAdFailedToLoad: (ad, _) => ad.dispose(),
      ),
    )..load();
  }

  @override
  void dispose() {
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded || _ad == null) return const SizedBox(height: 50);
    return SizedBox(width: 320, height: 50, child: AdWidget(ad: _ad!));
  }
}

/// The server-side verification options for a rewarded ad. The server reads
/// `user_id` from Google's signed callback, so it must be this account's tag.
ServerSideVerificationOptions? rewardOptionsFor(String? userTag) =>
    (userTag == null || userTag.isEmpty) ? null : ServerSideVerificationOptions(userId: userTag);
