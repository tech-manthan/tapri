import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tapri/core/api.dart';
import 'package:tapri/core/session.dart';
import 'package:tapri/services/ads.dart';
import 'package:tapri/services/auth_service.dart';
import 'package:tapri/services/billing.dart';
import 'package:tapri/state/app_state.dart';

import 'fake_server.dart';

void main() {
  test('account tag is the id without dashes', () {
    expect(accountTagFor('35eced6e-21b9-4fe8-bc54-0fe25b75a6bd'), '35eced6e21b94fe8bc540fe25b75a6bd');
  });

  test('a Play purchase is only granted after the server checks it', () async {
    SharedPreferences.setMockInitialValues({});
    final server = FakeServer()
      ..dobSet = true
      ..rules = true
      ..nickname = 'X'
      ..interests = ['a', 'b', 'c'];
    final client = ApiClient('https://test', client: server.client);
    final billing = NoBilling();
    final app = AppState(client: client, auth: ServerPhoneAuth(client), session: SessionStore(), ads: const NoAds(), billing: billing);
    await app.session.saveToken('tok');
    await app.boot();

    billing.emit(const CompletedPurchase('plus_monthly', 'test_abc'));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(server.calls, contains('POST /purchases/verify'));
    expect(server.lastPurchase, {'product_id': 'plus_monthly', 'purchase_token': 'test_abc'});
    expect(app.purchaseMessage, 'Welcome to Plus!');

    // A token the server refuses leaves Plus off and shows its message.
    billing.emit(const CompletedPurchase('plus_monthly', 'forged'));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(app.purchaseMessage, "Google Play doesn't know this purchase.");
  });
}
