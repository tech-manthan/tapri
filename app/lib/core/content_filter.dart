/// Checks a chat message on the phone before it is sent. Messages never reach
/// our server, so this is the place the abuse, phone-number and link filter runs.
/// Covers English, Hindi and Hinglish, with common letter swaps.
enum FilterResult { ok, phoneNumber, link, handle, abuse }

class ContentFilter {
  /// Extra words the server can push through /v1/config.
  final Set<String> extraWords;
  ContentFilter({Iterable<String> extraWords = const []}) : extraWords = extraWords.map((w) => w.toLowerCase()).toSet();

  static const _blocked = <String>{
    // English
    'fuck', 'fucker', 'fucking', 'motherfucker', 'bitch', 'cunt', 'whore', 'slut', 'nigger', 'faggot', 'retard', 'rape',
    'nudes', 'sendnudes',
    // Hinglish / Hindi in Latin letters
    'madarchod', 'mc', 'bhenchod', 'behenchod', 'bc', 'chutiya', 'chutiye', 'gandu', 'randi', 'bhosdike', 'bhosdi', 'lauda',
    'lawda', 'lodu', 'harami', 'kamina', 'chinal', 'gaand',
    // Devanagari
    'मादरचोद', 'भेनचोद', 'बहनचोद', 'चूतिया', 'गांडू', 'रंडी', 'भोसडीके', 'लौड़ा', 'हरामी',
  };

  static final _link = RegExp(
    r'(https?://|www\.|\b[a-z0-9-]+\.(com|in|net|org|io|me|co|xyz|app|link|ly|gg)\b|t\.me/|wa\.me/|bit\.ly)',
    caseSensitive: false,
  );
  static final _handle = RegExp(
    r'(\binsta(gram)?\b|\bsnap(chat)?\b|\btelegram\b|\bwhats ?app\b|\bfb\b|\bfacebook\b|\bdiscord\b)(\s+(is|id|handle|pe|par|on|me|hai|mera|my)\b)*\s*[:\-]?\s*@?[a-z0-9_.]{3,}',
    caseSensitive: false,
  );
  static final _atHandle = RegExp(r'(^|\s)@[a-z0-9_.]{3,}', caseSensitive: false);
  static final _digitWords = RegExp(r'\b(zero|one|two|three|four|five|six|seven|eight|nine|ek|do|teen|char|paanch|chhe|saat|aath|nau)\b',
      caseSensitive: false);

  FilterResult check(String text) {
    final digits = text.replaceAll(RegExp(r'[^0-9०-९]'), '');
    if (digits.length >= 8) return FilterResult.phoneNumber;
    if (_digitWords.allMatches(text).length >= 6) return FilterResult.phoneNumber;
    if (_link.hasMatch(text)) return FilterResult.link;
    if (_handle.hasMatch(text) || _atHandle.hasMatch(text)) return FilterResult.handle;
    if (_isAbusive(text)) return FilterResult.abuse;
    return FilterResult.ok;
  }

  static String _squash(String s) => s
      .toLowerCase()
      .replaceAll('@', 'a')
      .replaceAll('4', 'a')
      .replaceAll('3', 'e')
      .replaceAll('1', 'i')
      .replaceAll('!', 'i')
      .replaceAll('0', 'o')
      .replaceAll('\$', 's')
      .replaceAll('5', 's')
      .replaceAll('7', 't');

  bool _isAbusive(String text) {
    final words = _squash(text).split(RegExp(r'[^a-z\u0900-\u097F]+')).where((w) => w.isNotEmpty).toList();
    final all = {..._blocked, ...extraWords};
    for (final w in words) {
      final collapsed = w.replaceAllMapped(RegExp(r'(.)\1{2,}'), (m) => m[1]!);
      if (all.contains(w) || all.contains(collapsed)) return true;
    }
    // Letters spaced out to dodge the filter: "f u c k".
    final singles = words.where((w) => w.length == 1).join();
    if (singles.length >= 4) {
      for (final b in all) {
        if (b.length >= 4 && singles.contains(b)) return true;
      }
    }
    return false;
  }

  static String explain(FilterResult r) => switch (r) {
        FilterResult.ok => '',
        FilterResult.phoneNumber => "Phone numbers can't be shared on Tapri. Stay safe and keep it in the chat.",
        FilterResult.link => "Links can't be shared on Tapri.",
        FilterResult.handle => "Social handles can't be shared here. Add them as a friend on Tapri instead.",
        FilterResult.abuse => 'That message breaks the rules. Keep it kind.',
      };

  /// Shown in place of a received message that broke the filter. A modified
  /// app on the other side can skip the send-side check, so we check again.
  static String hiddenNote(FilterResult r) => switch (r) {
        FilterResult.ok => '',
        FilterResult.phoneNumber => 'Message hidden: it had a phone number.',
        FilterResult.link => 'Message hidden: it had a link.',
        FilterResult.handle => 'Message hidden: it had a social handle.',
        FilterResult.abuse => 'Message hidden: it broke the rules. You can report this chat.',
      };
}
