import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'models.dart';

/// Store global: sesi + keranjang per-akun (mengikuti pola web).
class Store {
  static Session? session;
  static List<CartLine> cart = [];
  static List<Product> catalog = [];

  static const _kSession = 'shop_session';
  static const _kCartPrefix = 'shop_cart_v2_';

  static Future<void> loadSession() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_kSession);
    if (raw != null) {
      try {
        session = Session.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {
        session = null;
      }
    }
  }

  static Future<void> setSession(Session? s) async {
    session = s;
    final sp = await SharedPreferences.getInstance();
    if (s == null) {
      await sp.remove(_kSession);
    } else {
      await sp.setString(_kSession, jsonEncode(s.toJson()));
    }
    await loadCartFor();
  }

  static String get _cartKey =>
      '$_kCartPrefix${(session?.cid.isNotEmpty ?? false) ? session!.cid : 'anon'}';

  static Future<void> loadCartFor() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_cartKey);
    if (raw != null) {
      try {
        final list = jsonDecode(raw) as List;
        cart = list.map((e) => CartLine.fromJson(e as Map<String, dynamic>)).toList();
        return;
      } catch (_) {}
    }
    cart = [];
  }

  static Future<void> saveCart() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_cartKey,
        jsonEncode(cart.map((e) => e.toJson()).toList()));
  }

  static Future<void> addLine(String productId, String unit, num qty) async {
    final idx = cart.indexWhere((l) => l.productId == productId && l.unit == unit);
    if (idx >= 0) {
      cart[idx] = CartLine(productId: productId, unit: unit, qty: cart[idx].qty + qty);
    } else {
      cart.add(CartLine(productId: productId, unit: unit, qty: qty));
    }
    await saveCart();
  }

  static Future<void> setQty(String productId, String unit, num qty) async {
    final idx = cart.indexWhere((l) => l.productId == productId && l.unit == unit);
    if (idx < 0) return;
    if (qty <= 0) {
      cart.removeAt(idx);
    } else {
      cart[idx] = CartLine(productId: productId, unit: unit, qty: qty);
    }
    await saveCart();
  }

  static Future<void> clearCart() async {
    cart = [];
    await saveCart();
  }

  static Product? productOf(String id) {
    for (final p in catalog) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Total belanja (harga server-side saat checkout; ini hanya preview)
  static num get cartTotal {
    num t = 0;
    for (final l in cart) {
      final p = productOf(l.productId);
      if (p == null) continue;
      t += (p.prices[l.unit] ?? 0) * l.qty;
    }
    return t;
  }

  static int get cartCount => cart.length;

  /// PIN admin untuk mode kasir POS (null = mode pelanggan)
  static String? adminPin;
}