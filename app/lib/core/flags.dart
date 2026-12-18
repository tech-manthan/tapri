/// One feature flag as the server evaluated it for this user.
class FlagView {
  final bool on;
  final bool locked;
  final String? lockedReason;
  final String tier;
  final Map<String, dynamic> config;

  const FlagView({required this.on, this.locked = false, this.lockedReason, this.tier = 'free', this.config = const {}});

  static const off = FlagView(on: false);

  /// On and not locked: the person can use it now.
  bool get usable => on && !locked;

  /// On but needs Plus, coins, verification or more karma first.
  bool get showLocked => on && locked;

  factory FlagView.fromJson(Map<String, dynamic> j) => FlagView(
        on: j['on'] == true,
        locked: j['locked'] == true,
        lockedReason: j['locked_reason'] as String?,
        tier: (j['tier'] as String?) ?? 'free',
        config: (j['config'] as Map?)?.cast<String, dynamic>() ?? const {},
      );

  T cfg<T>(String key, T fallback) {
    final v = config[key];
    return v is T ? v : fallback;
  }
}

/// All flags for this user, read from GET /v1/config.
class FeatureFlags {
  final Map<String, FlagView> _flags;
  const FeatureFlags(this._flags);
  static const empty = FeatureFlags({});

  factory FeatureFlags.fromJson(Map<String, dynamic> j) =>
      FeatureFlags(j.map((k, v) => MapEntry(k, FlagView.fromJson((v as Map).cast<String, dynamic>()))));

  /// Unknown flags count as off, so an old app never shows an unfinished feature.
  FlagView operator [](String key) => _flags[key] ?? FlagView.off;
  bool usable(String key) => this[key].usable;
}
