import 'dart:async';

import 'package:in_app_purchase/in_app_purchase.dart';

/// One thing for sale, with the price Google Play shows in rupees.
class StoreProduct {
  final String id;
  final String title;
  final String price;
  const StoreProduct(this.id, this.title, this.price);
}

/// A purchase Play says went through, waiting for the server to check it.
class CompletedPurchase {
  final String productId;
  final String token;
  final Object? raw;
  const CompletedPurchase(this.productId, this.token, [this.raw]);
}

/// Google Play Billing, behind an interface so tests can use a fake.
/// The server checks every purchase with Google before it grants anything;
/// nothing on the phone can unlock Plus or add coins by itself.
abstract class BillingService {
  static const plusMonthly = 'plus_monthly';
  static const plusYearly = 'plus_yearly';
  static const coinPacks = ['coins_60', 'coins_150', 'coins_400'];

  Stream<CompletedPurchase> get purchases;
  Future<bool> available();
  Future<List<StoreProduct>> products(Set<String> ids);

  /// Starts the Play purchase sheet. [accountTag] ties the purchase to this
  /// Tapri account so it can't be claimed by another.
  Future<void> buy(String productId, {required String accountTag});

  /// Tells Play the purchase is finished, once the server has granted it.
  Future<void> finish(CompletedPurchase p);
}

class PlayBilling implements BillingService {
  final InAppPurchase _iap = InAppPurchase.instance;
  final _out = StreamController<CompletedPurchase>.broadcast();
  final _details = <String, ProductDetails>{};
  StreamSubscription<List<PurchaseDetails>>? _sub;

  PlayBilling() {
    _sub = _iap.purchaseStream.listen((list) {
      for (final p in list) {
        if (p.status == PurchaseStatus.purchased || p.status == PurchaseStatus.restored) {
          _out.add(CompletedPurchase(p.productID, p.verificationData.serverVerificationData, p));
        } else if (p.status == PurchaseStatus.error || p.status == PurchaseStatus.canceled) {
          if (p.pendingCompletePurchase) _iap.completePurchase(p);
        }
      }
    });
  }

  @override
  Stream<CompletedPurchase> get purchases => _out.stream;

  @override
  Future<bool> available() => _iap.isAvailable();

  @override
  Future<List<StoreProduct>> products(Set<String> ids) async {
    final r = await _iap.queryProductDetails(ids);
    for (final d in r.productDetails) {
      _details[d.id] = d;
    }
    return [for (final d in r.productDetails) StoreProduct(d.id, d.title, d.price)];
  }

  @override
  Future<void> buy(String productId, {required String accountTag}) async {
    final d = _details[productId] ?? (await _iap.queryProductDetails({productId})).productDetails.firstOrNull;
    if (d == null) throw StateError('Product not found in Google Play');
    final param = PurchaseParam(productDetails: d, applicationUserName: accountTag);
    if (productId.startsWith('coins_')) {
      // The server consumes coin packs after granting them, so the app must not.
      await _iap.buyConsumable(purchaseParam: param, autoConsume: false);
    } else {
      await _iap.buyNonConsumable(purchaseParam: param);
    }
  }

  @override
  Future<void> finish(CompletedPurchase p) async {
    final raw = p.raw;
    if (raw is PurchaseDetails && raw.pendingCompletePurchase) await _iap.completePurchase(raw);
  }

  void dispose() {
    _sub?.cancel();
    _out.close();
  }
}

/// No store: used in tests and on devices without Google Play.
class NoBilling implements BillingService {
  final _out = StreamController<CompletedPurchase>.broadcast();
  @override
  Stream<CompletedPurchase> get purchases => _out.stream;
  @override
  Future<bool> available() async => false;
  @override
  Future<List<StoreProduct>> products(Set<String> ids) async => const [];
  @override
  Future<void> buy(String productId, {required String accountTag}) async {}
  @override
  Future<void> finish(CompletedPurchase p) async {}

  /// Tests push a "completed" purchase as Play would.
  void emit(CompletedPurchase p) => _out.add(p);
}

/// The Tapri account id as Play's obfuscated account id: the id without dashes.
String accountTagFor(String userId) => userId.replaceAll('-', '');
