import 'package:flutter_test/flutter_test.dart';
import 'package:tapri/core/content_filter.dart';

void main() {
  final f = ContentFilter();

  test('ordinary chat goes through', () {
    for (final s in ['hi! kaise ho?', 'I love cricket and movies', 'Mumbai mein rehta hu', 'scored 99 runs in 2024']) {
      expect(f.check(s), FilterResult.ok, reason: s);
    }
  });

  test('blocks phone numbers, even spaced out or in words', () {
    expect(f.check('call me 98765 43210'), FilterResult.phoneNumber);
    expect(f.check('9-8-7-6-5-4-3-2-1-0'), FilterResult.phoneNumber);
    expect(f.check('nine eight seven six five four three'), FilterResult.phoneNumber);
    expect(f.check('mera number ९८७६५४३२१०'), FilterResult.phoneNumber);
  });

  test('blocks links and handles', () {
    expect(f.check('see www.example.com'), FilterResult.link);
    expect(f.check('join t.me/somegroup'), FilterResult.link);
    expect(f.check('https://bit.ly/x'), FilterResult.link);
    expect(f.check('my insta is coolguy99'), FilterResult.handle);
    expect(f.check('add me @coolguy99'), FilterResult.handle);
    expect(f.check('snapchat: abcdef'), FilterResult.handle);
  });

  test('blocks abuse in English, Hinglish and Hindi, with letter swaps', () {
    expect(f.check('you are a b1tch'), FilterResult.abuse);
    expect(f.check('chutiya hai tu'), FilterResult.abuse);
    expect(f.check('MADARCHOD'), FilterResult.abuse);
    expect(f.check('tu चूतिया है'), FilterResult.abuse);
    expect(f.check('f u c k you'), FilterResult.abuse);
    expect(f.check('fuuuuck'), FilterResult.abuse);
  });

  test('does not flag words that only contain a bad word', () {
    expect(f.check('I passed my class'), FilterResult.ok);
    expect(f.check('Scunthorpe is a town'), FilterResult.ok);
  });

  test('server can add words', () {
    final g = ContentFilter(extraWords: ['Badword']);
    expect(g.check('such a badword'), FilterResult.abuse);
  });
}
