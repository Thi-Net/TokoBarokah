/// Model & state global untuk sesi pelanggan.
/// Disimpan via shared_preferences (native, bukan localStorage WebView).
library;

class Session {
  final String token;
  final String cid;
  final String name;
  final String email;
  final String phoneStatus; // 'ok' | 'missing'

  Session({
    required this.token,
    required this.cid,
    required this.name,
    required this.email,
    this.phoneStatus = '',
  });

  factory Session.fromJson(Map<String, dynamic> j) => Session(
        token: j['token'] as String,
        cid: (j['cid'] ?? '') as String,
        name: (j['name'] ?? '') as String,
        email: (j['email'] ?? '') as String,
        phoneStatus: (j['phoneStatus'] ?? '') as String,
      );

  Map<String, dynamic> toJson() => {
        'token': token,
        'cid': cid,
        'name': name,
        'email': email,
        'phoneStatus': phoneStatus,
      };
}

/// Item keranjang
class CartLine {
  final String productId;
  final String unit;
  final num qty;

  CartLine({required this.productId, required this.unit, required this.qty});

  factory CartLine.fromJson(Map<String, dynamic> j) => CartLine(
        productId: j['productId'] as String,
        unit: j['unit'] as String,
        qty: (j['qty'] ?? 0) as num,
      );

  Map<String, dynamic> toJson() =>
      {'productId': productId, 'unit': unit, 'qty': qty};

  @override
  bool operator ==(Object other) =>
      other is CartLine &&
      other.productId == productId &&
      other.unit == unit;

  @override
  int get hashCode => Object.hash(productId, unit);
}

class Product {
  final String id;
  final String name;
  final String category;
  final String baseUnit;
  final List<String> units;
  final Map<String, num> conv; // unit -> conversion rate
  final Map<String, num> prices; // unit -> price
  final num stock;
  final String imageUrl;

  Product({
    required this.id,
    required this.name,
    required this.category,
    required this.baseUnit,
    required this.units,
    required this.conv,
    required this.prices,
    required this.stock,
    required this.imageUrl,
  });

  factory Product.fromJson(Map<String, dynamic> j) {
    final unitsRaw = (j['units'] as List?) ?? [];
    final pricesRaw = (j['prices'] as Map?) ?? {};
    final convRaw = (j['conv'] as Map?) ?? {};
    return Product(
      id: (j['id'] ?? '') as String,
      name: (j['name'] ?? '') as String,
      category: (j['category'] ?? '') as String,
      baseUnit: (j['baseUnit'] ?? '') as String,
      units: unitsRaw.map((e) => e as String).toList(),
      conv: convRaw.map((k, v) => MapEntry(k as String, (v as num))),
      prices: pricesRaw.map((k, v) => MapEntry(k as String, (v as num))),
      stock: (j['stock'] ?? 0) as num,
      imageUrl: (j['imageUrl'] ?? '') as String,
    );
  }

  /// Format rupiah sederhana
  static String rp(num n) {
    final s = n.round().toString().replaceAllMapped(
        RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => '.');
    return 'Rp $s';
  }

  /// Harga satuan pertama yang tersedia (untuk preview di kartu)
  num get priceFrom =>
      prices[baseUnit] ??
      (prices.isNotEmpty ? prices.values.first : 0);

  /// Stok tersedia dalam satuan tertentu
  num stockIn(String unit) {
    final c = conv[unit] ?? 1;
    if (c <= 0) return 0;
    return (stock / c);
  }
}
