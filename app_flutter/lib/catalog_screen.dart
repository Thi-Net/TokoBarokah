import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide Session;
import 'models.dart';
import 'store.dart';
import 'auth_screen.dart';
import 'orders_screen.dart';
import 'package:geolocator/geolocator.dart';
import 'app_update.dart';
import 'chat_screen.dart';

/// Layar katalog: grid produk, kategori chip, pencarian.
class CatalogScreen extends StatefulWidget {
  const CatalogScreen({super.key});

  @override
  State<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends State<CatalogScreen> {
  bool loading = true;
  String? error;
  String category = 'Semua';
  String query = '';
  final search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
    // cek update APK (dialog bila ada versi lebih baru)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppUpdate.check(context);
    });
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final res = await Supabase.instance.client.rpc('shop_catalog');
      Store.catalog = (res as List)
          .map((e) => Product.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      if (!mounted) return;
      setState(() => loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = e.toString();
        loading = false;
      });
    }
  }

  List<Product> get filtered {
    return Store.catalog.where((p) {
      if (category != 'Semua' && p.category != category) return false;
      if (query.isNotEmpty &&
          !p.name.toLowerCase().contains(query.toLowerCase())) {
        return false;
      }
      return true;
    }).toList();
  }

  List<String> get categories {
    final s = <String>{'Semua'};
    for (final p in Store.catalog) {
      if (p.category.isNotEmpty) s.add(p.category);
    }
    return s.toList();
  }

  void _openDetail(Product p) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _ProductDetail(p: p, onAdded: () => setState(() {})),
    );
  }

  void _openCart() {
    if (Store.session == null) {
      _requireAuth(() => _openCart());
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _CartSheet(refresh: () => setState(() {})),
    );
  }

  void _requireAuth(VoidCallback after) {
    Navigator.of(context)
        .push(MaterialPageRoute(
            builder: (_) => AuthScreen(afterAuth: after)))
        .then((_) => setState(() {}));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Image.asset('assets/logo.png', height: 40,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const Text('Toko Barokah')),
        backgroundColor: const Color(0xFF059669),
        foregroundColor: Colors.white,
        actions: [
          Stack(alignment: Alignment.center, children: [
            IconButton(
              icon: const Icon(Icons.shopping_cart_outlined),
              onPressed: _openCart,
            ),
            if (Store.cartCount > 0)
              Positioned(
                top: 8,
                right: 6,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: const BoxDecoration(
                      color: Colors.amber, shape: BoxShape.circle),
                  child: Text('${Store.cartCount}',
                      style: const TextStyle(
                          fontSize: 10, fontWeight: FontWeight.bold)),
                ),
              ),
          ]),
          IconButton(
            icon: const Icon(Icons.receipt_long),
            tooltip: 'Pesanan',
            onPressed: () {
              if (Store.session == null) {
                _requireAuth(() {});
                return;
              }
              Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const OrdersScreen()));
            },
          ),
          IconButton(
            icon: const Icon(Icons.headset),
            tooltip: 'Chat CS',
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const ChatScreen())),
          ),
          IconButton(
            icon: Icon(Store.session == null
                ? Icons.person_outline
                : Icons.person),
            onPressed: () {
              if (Store.session == null) {
                _requireAuth(() {});
              } else {
                _openProfile();
              }
            },
          ),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Gagal memuat katalog',
                          style: TextStyle(color: Colors.red.shade700)),
                      const SizedBox(height: 8),
                      FilledButton(onPressed: _load, child: const Text('Coba lagi')),
                    ],
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                      child: TextField(
                        controller: search,
                        onChanged: (v) => setState(() => query = v),
                        decoration: InputDecoration(
                          prefixIcon: const Icon(Icons.search),
                          hintText: 'Cari produk…',
                          isDense: true,
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                      ),
                    ),
                    SizedBox(
                      height: 44,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        children: categories
                            .map((c) => Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    label: Text(c),
                                    selected: category == c,
                                    selectedColor: const Color(0xFF059669),
                                    labelStyle: TextStyle(
                                        color: category == c
                                            ? Colors.white
                                            : null),
                                    onSelected: (_) =>
                                        setState(() => category = c),
                                  ),
                                ))
                            .toList(),
                      ),
                    ),
                    Expanded(
                      child: GridView.builder(
                        padding: const EdgeInsets.all(12),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.72,
                        ),
                        itemCount: filtered.length,
                        itemBuilder: (context, i) =>
                            _ProductCard(p: filtered[i], onTap: () => _openDetail(filtered[i])),
                      ),
                    ),
                  ],
                ),
    );
  }

  void _openProfile() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _ProfileSheet(refresh: () => setState(() {})),
    );
  }
}

/* ---------------- Kartu produk ---------------- */
class _ProductCard extends StatelessWidget {
  final Product p;
  final VoidCallback onTap;
  const _ProductCard({required this.p, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final out = p.stockIn(p.baseUnit) < 1;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.grey.shade200),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(16)),
                child: p.imageUrl.isNotEmpty
                    ? Image.network(p.imageUrl,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            Container(color: Colors.grey.shade100))
                    : Container(color: Colors.grey.shade100),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 2),
                  Text(Product.rp(p.priceFrom),
                      style: const TextStyle(
                          color: Color(0xFF059669),
                          fontWeight: FontWeight.w800)),
                  Text(out ? 'Stok habis' : 'Stok ${p.stockIn(p.baseUnit).toStringAsFixed(p.stockIn(p.baseUnit) % 1 == 0 ? 0 : 1)}',
                      style: TextStyle(
                          fontSize: 11,
                          color: out ? Colors.red : Colors.grey)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/* ---------------- Detail produk + tambah keranjang ---------------- */
class _ProductDetail extends StatefulWidget {
  final Product p;
  final VoidCallback onAdded;
  const _ProductDetail({required this.p, required this.onAdded});

  @override
  State<_ProductDetail> createState() => _ProductDetailState();
}

class _ProductDetailState extends State<_ProductDetail> {
  String unit = '';
  num qty = 1;

  @override
  void initState() {
    super.initState();
    unit = widget.p.units.isNotEmpty
        ? widget.p.units.first
        : widget.p.baseUnit;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    final price = p.prices[unit] ?? 0;
    final stockU = p.stockIn(unit);
    return Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (p.imageUrl.isNotEmpty)
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.network(p.imageUrl,
                    height: 180, fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox(height: 60)),
              ),
            const SizedBox(height: 12),
            Text(p.name,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text('${p.category} • stok ${stockU.toStringAsFixed(stockU % 1 == 0 ? 0 : 1)} $unit',
                style: const TextStyle(color: Colors.grey, fontSize: 12)),
            const SizedBox(height: 12),
            if (p.units.length > 1)
              Wrap(
                spacing: 8,
                children: p.units
                    .map((u) => ChoiceChip(
                          label: Text(u),
                          selected: unit == u,
                          selectedColor: const Color(0xFF059669),
                          labelStyle: TextStyle(
                              color: unit == u ? Colors.white : null),
                          onSelected: (_) => setState(() => unit = u),
                        ))
                    .toList(),
              ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(Product.rp(price * qty),
                    style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF059669))),
                Row(children: [
                  IconButton(
                    onPressed: () => setState(() => qty = (qty - 1 < 1) ? 1 : qty - 1),
                    icon: const Icon(Icons.remove_circle_outline),
                  ),
                  Text('$qty', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  IconButton(
                    onPressed: () => setState(() => qty += 1),
                    icon: const Icon(Icons.add_circle_outline),
                  ),
                ]),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF059669),
                  padding: const EdgeInsets.symmetric(vertical: 14)),
              onPressed: stockU < 1
                  ? null
                  : () async {
                      if (Store.session == null) {
                        Navigator.of(context).pop();
                        Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => AuthScreen(
                                afterAuth: () async {
                                  await Store.addLine(p.id, unit, qty);
                                  widget.onAdded();
                                })));
                        return;
                      }
                      await Store.addLine(p.id, unit, qty);
                      widget.onAdded();
                      if (context.mounted) Navigator.of(context).pop();
                    },
              icon: const Icon(Icons.add_shopping_cart),
              label: const Text('Tambah ke keranjang'),
            ),
          ],
        ),
      ),
    );
  }
}

/* ---------------- Keranjang ---------------- */
class _CartSheet extends StatefulWidget {
  final VoidCallback refresh;
  const _CartSheet({required this.refresh});

  @override
  State<_CartSheet> createState() => _CartSheetState();
}

class _CartSheetState extends State<_CartSheet> {
  bool busy = false;
  String? err;

  @override
  Widget build(BuildContext context) {
    final lines = Store.cart;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  const Text('Keranjang',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const Spacer(),
                  IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close)),
                ],
              ),
            ),
            Expanded(
              child: lines.isEmpty
                  ? const Center(child: Text('Keranjang kosong'))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: lines.length,
                      itemBuilder: (context, i) {
                        final l = lines[i];
                        final p = Store.productOf(l.productId);
                        final price = (p?.prices[l.unit] ?? 0) * l.qty;
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(p?.name ?? l.productId,
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text(l.unit),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                                icon: const Icon(Icons.remove_circle_outline),
                                onPressed: () async {
                                  await Store.setQty(l.productId, l.unit, l.qty - 1);
                                  setState(() {});
                                  widget.refresh();
                                }),
                            Text('${l.qty}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 16)),
                            IconButton(
                                icon: const Icon(Icons.add_circle_outline,
                                    color: Color(0xFF059669)),
                                onPressed: () async {
                                  // guard stok
                                  final p = Store.productOf(l.productId);
                                  final conv = p?.conv[l.unit] ?? 1;
                                  final stock = ((p?.stock ?? 0) / (conv == 0 ? 1 : conv)).floor();
                                  if (l.qty + 1 > stock) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                            content: Text(
                                                'Stok tidak cukup (sisa $stock ${l.unit})')));
                                    return;
                                  }
                                  await Store.setQty(l.productId, l.unit, l.qty + 1);
                                  setState(() {});
                                  widget.refresh();
                                }),
                            Text(Product.rp(price),
                                style: const TextStyle(fontWeight: FontWeight.bold)),
                            IconButton(
                                icon: const Icon(Icons.delete_outline,
                                    color: Colors.red),
                                onPressed: () async {
                                  await Store.setQty(l.productId, l.unit, 0);
                                  setState(() {});
                                  widget.refresh();
                                }),
                          ]),
                        );
                      },
                    ),
            ),
            if (err != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(err!, style: TextStyle(color: Colors.red.shade700)),
              ),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: Colors.grey.shade200)),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Total'),
                      Text(Product.rp(Store.cartTotal),
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w800)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF059669),
                        minimumSize: const Size.fromHeight(48)),
                    onPressed: lines.isEmpty || busy ? null : _checkout,
                    child: busy
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : const Text('Checkout'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _checkout() async {
    if (Store.session == null) return;
    // ==== Wizard checkout: fulfillment -> detail kirim -> metode bayar ====
    final args = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => const _CheckoutWizard(),
    );
    if (args == null || !mounted) return;

    setState(() {
      busy = true;
      err = null;
    });
    try {
      final sb = Supabase.instance.client;
      final res = await sb.rpc('shop_create_order', params: {
        'p_token': Store.session!.token,
        'p_items': Store.cart.map((l) => l.toJson()).toList(),
        'p_name': Store.session!.name,
        'p_fulfillment': args['fulfillment'],
        if (args['fulfillment'] == 'delivery') ...{
          'p_address': args['address'],
          'p_delivery_date': args['date'],
          'p_delivery_slot': args['slot'],
          if (args['lat'] != null && args['lng'] != null) ...{
            'p_lat': args['lat'],
            'p_lng': args['lng'],
          },
        },
      });
      if (res == null || res['ok'] != true) {
        throw Exception((res?['message'] ?? 'Gagal membuat pesanan') as String);
      }
      await Store.clearCart();
      widget.refresh();
      if (!mounted) return;
      Navigator.pop(context); // tutup keranjang
      final orderId = res['orderId'] as String;
      final total = (res['total'] ?? 0) as num;
      final method = args['method'] as String;
      if (method == 'cod') {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Pesanan dibuat — bayar tunai saat barang diterima/diambil.'),
            backgroundColor: Colors.green));
      } else {
        showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
          builder: (_) => PaySheet(orderId: orderId, total: total, onChanged: () {}),
        );
      }
    } catch (e) {
      setState(() => err = e.toString().replaceFirst('Exception: ', ''));
      // pesanan tetap ada di layar Pesanan bila gagal dibayar
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
}



/* ---------------- Wizard checkout: fulfillment -> kirim -> bayar ---------------- */
class _CheckoutWizard extends StatefulWidget {
  const _CheckoutWizard();
  @override
  State<_CheckoutWizard> createState() => _CheckoutWizardState();
}

class _CheckoutWizardState extends State<_CheckoutWizard> {
  double? lat, lng;
  String? locErr;
  String fulfillment = 'pickup';
  String method = 'qris';
  final _addrCtrl = TextEditingController();
  String? date; // yyyy-MM-dd (WIB)
  String? slot;
  final _noteCtrl = TextEditingController();

  static const List<List<dynamic>> _slots = [
    ['06.00-09.00', 6 * 60],
    ['09.00-12.00', 9 * 60],
    ['12.00-15.00', 12 * 60],
    ['15.00-18.00', 15 * 60],
    ['18.00-21.00', 18 * 60],
  ];

  /// now in WIB (UTC+7), tanpa dependensi timezone
  DateTime _wibNow() => DateTime.now().toUtc().add(const Duration(hours: 7));

  List<String> _slotsFor(DateTime d) {
    final now = _wibNow();
    final isToday = d.year == now.year && d.month == now.month && d.day == now.day;
    final nowMin = now.hour * 60 + now.minute;
    final open = now.hour >= 6 && now.hour < 21;
    final out = <String>[];
    if (isToday) {
      if (open) out.add('langsung');
    }
    for (final s in _slots) {
      if (isToday && s[1] <= nowMin) continue;
      out.add(s[0] as String);
    }
    if (isToday && !open && out.isNotEmpty) {
      // slot pertama sebagai nilai aman bila toko tutup
    }
    return out;
  }

  List<(DateTime, String)> _dateOptions() {
    final now = _wibNow();
    const names = ['Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab', 'Min'];
    final out = <(DateTime, String)>[];
    for (var i = 0; i < 7; i++) {
      final d = now.add(Duration(days: i));
      final label = i == 0
          ? 'Hari ini'
          : i == 1
              ? 'Besok'
              : names[d.weekday - 1];
      out.add((d, label));
    }
    return out;
  }

  Future<void> _pickLocation() async {
    try {
      bool serviceOn = await Geolocator.isLocationServiceEnabled();
      if (!serviceOn) {
        setState(() => locErr = 'GPS tidak aktif — nyalakan lokasi di HP');
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        setState(() =>
            locErr = 'Izin lokasi ditolak — alamat teks tetap wajib');
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 15)));
      setState(() {
        lat = pos.latitude;
        lng = pos.longitude;
        locErr = null;
      });
    } catch (e) {
      setState(() => locErr = 'Gagal ambil lokasi: $e');
    }
  }

  void _submit() {
    if (fulfillment == 'delivery') {
      final addr = _addrCtrl.text.trim();
      if (addr.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Alamat pengiriman wajib diisi')));
        return;
      }
      if (slot == null) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Pilih jam pengiriman dulu')));
        return;
      }
    }
    Navigator.pop(context, {
      'lat': lat,
      'lng': lng,
      'fulfillment': fulfillment,
      'method': method,
      'address': _addrCtrl.text.trim(),
      'date': date ?? _ymd(_wibNow()),
      'slot': slot ?? '06.00-09.00',
      'note': _noteCtrl.text.trim(),
    });
  }

  String _ymd(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final dates = _dateOptions();
    if (date == null) date = _ymd(dates.first.$1);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.85,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                const Text('Checkout',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const Spacer(),
                Text('Total: ${Product.rp(Store.cartTotal)}',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close)),
              ]),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  // 1. Ambil / kirim
                  const Text('Metode penerimaan',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  RadioListTile<String>(
                    value: 'pickup',
                    groupValue: fulfillment,
                    onChanged: (v) => setState(() => fulfillment = v!),
                    title: const Text('Ambil di toko'),
                    subtitle: const Text('Siap diambil setelah pembayaran'),
                  ),
                  RadioListTile<String>(
                    value: 'delivery',
                    groupValue: fulfillment,
                    onChanged: (v) => setState(() => fulfillment = v!),
                    title: const Text('Dikirim ke alamat'),
                    subtitle: const Text('Kurir toko — sesuai jam pilihan'),
                  ),
                  if (fulfillment == 'delivery') ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: _addrCtrl,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'Alamat lengkap',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(children: [
                      OutlinedButton.icon(
                        icon: lat == null
                            ? const Icon(Icons.my_location)
                            : const Icon(Icons.check_circle,
                                color: Colors.green),
                        label: Text(lat == null
                            ? 'Lampirkan lokasi (GPS)'
                            : 'Lokasi terlampir'),
                        onPressed: _pickLocation,
                      ),
                      const SizedBox(width: 8),
                      if (locErr != null)
                        Expanded(
                            child: Text(locErr!,
                                style: TextStyle(
                                    color: Colors.red.shade700, fontSize: 12))),
                    ]),
                    const SizedBox(height: 12),
                    // tanggal kirim (WIB)
                    SizedBox(
                      height: 40,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: dates.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (context, i) {
                          final d = dates[i];
                          final sel = date == _ymd(d.$1);
                          return ChoiceChip(
                            label: Text('${d.$2} · ${d.$1.day}/${d.$1.month}'),
                            selected: sel,
                            onSelected: (_) =>
                                setState(() { date = _ymd(d.$1); slot = null; }),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                    ..._slotsFor(
                        dates.firstWhere((d) => _ymd(d.$1) == date).$1)
                        .map((sl) => RadioListTile<String>(
                              dense: true,
                              value: sl,
                              groupValue: slot,
                              onChanged: (v) => setState(() => slot = v),
                              title: Text(sl == 'langsung'
                                  ? '⚡ Langsung setelah pembayaran'
                                  : sl.replaceAll('-', '–')),
                            )),
                    if (_slotsFor(
                            dates.firstWhere((d) => _ymd(d.$1) == date).$1)
                        .isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(8),
                        child: Text(
                            'Semua slot hari ini sudah lewat — pilih tanggal lain.',
                            style: TextStyle(color: Colors.red)),
                      ),
                  ],
                  const Divider(height: 24),
                  // 2. Metode pembayaran
                  const Text('Metode pembayaran',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  RadioListTile<String>(
                    value: 'qris',
                    groupValue: method,
                    onChanged: (v) => setState(() => method = v!),
                    title: const Text('QRIS'),
                    subtitle: const Text(
                        'Total sudah termasuk biaya admin QRIS',
                        style: TextStyle(fontSize: 12)),
                  ),
                  RadioListTile<String>(
                    value: 'cod',
                    groupValue: method,
                    onChanged: (v) => setState(() => method = v!),
                    title: const Text('COD — bayar tunai'),
                    subtitle: const Text('Bayar saat barang diterima/diambil',
                        style: TextStyle(fontSize: 12)),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _noteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Catatan (opsional)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: Colors.grey.shade200)),
              ),
              child: FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF059669),
                    minimumSize: const Size.fromHeight(48)),
                onPressed: _submit,
                child: const Text('Buat Pesanan'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/* ---------------- Popup QRIS ---------------- */
/* ---------------- Profil sederhana ---------------- */
class _ProfileSheet extends StatefulWidget {
  final VoidCallback refresh;
  const _ProfileSheet({required this.refresh});

  @override
  State<_ProfileSheet> createState() => _ProfileSheetState();
}

class _ProfileSheetState extends State<_ProfileSheet> {
  Map<String, dynamic>? profile;
  final name = TextEditingController();
  final phone = TextEditingController();
  final addr = TextEditingController();
  bool loading = true;
  bool saving = false;
  String? msg;

  @override
  void initState() {
    super.initState();
    _load();
    // cek update APK (dialog bila ada versi lebih baru)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppUpdate.check(context);
    });
  }

  Future<void> _load() async {
    try {
      final res = await Supabase.instance.client.rpc('shop_get_profile',
          params: {'p_token': Store.session!.token});
      if (res != null && res['profile'] != null) {
        final p = Map<String, dynamic>.from(res['profile']);
        profile = p;
        name.text = (p['name'] ?? '') as String;
        phone.text = (p['contactPhone'] ?? p['loginPhone'] ?? '') as String;
        addr.text = (p['defaultAddress'] ?? '') as String;
      }
    } catch (_) {}
    if (mounted) setState(() => loading = false);
  }

  Future<void> _save() async {
    setState(() => saving = true);
    try {
      final res = await Supabase.instance.client.rpc('shop_update_profile',
          params: {
            'p_token': Store.session!.token,
            'p_name': name.text.trim(),
            'p_phone': phone.text.trim(),
            'p_address': addr.text.trim(),
          });
      if (res != null && res['ok'] == true) {
        await _load();
        // sinkron phoneStatus ke sesi
        if (profile?['phoneStatus'] != null) {
          final s = Store.session!;
          await Store.setSession(Session(
            token: s.token,
            cid: s.cid,
            name: s.name,
            email: s.email,
            phoneStatus: profile!['phoneStatus'] as String,
          ));
        }
        setState(() => msg = 'Profil disimpan ✓');
        widget.refresh();
      } else {
        setState(() {
          msg = (res?['message'] ?? 'Gagal menyimpan') as String;
        });
      }
    } catch (e) {
      setState(() => msg = 'Gagal: $e');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: loading
            ? const Center(child: CircularProgressIndicator())
            : SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      const Text('Profil',
                          style: TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold)),
                      const Spacer(),
                      IconButton(
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close)),
                    ]),
                    if (profile?['phoneStatus'] == 'missing')
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                            color: Colors.amber.shade50,
                            borderRadius: BorderRadius.circular(12),
                            border:
                                Border.all(color: Colors.amber.shade200)),
                        child: Text('Nomor HP belum diisi — wajib untuk checkout.',
                            style: TextStyle(color: Colors.amber.shade900, fontSize: 12)),
                      ),
                    TextField(
                        controller: name,
                        decoration: const InputDecoration(
                            labelText: 'Nama lengkap',
                            border: OutlineInputBorder())),
                    const SizedBox(height: 12),
                    TextField(
                        controller: phone,
                        keyboardType: TextInputType.phone,
                        decoration: const InputDecoration(
                            labelText: 'Nomor HP/WhatsApp *',
                            hintText: '08xxxxxxxxxx',
                            border: OutlineInputBorder())),
                    const SizedBox(height: 12),
                    TextField(
                        controller: addr,
                        decoration: const InputDecoration(
                            labelText: 'Alamat (opsional)',
                            border: OutlineInputBorder())),
                    if (msg != null) ...[
                      const SizedBox(height: 8),
                      Text(msg!, style: const TextStyle(color: Color(0xFF059669))),
                    ],
                    const SizedBox(height: 16),
                    FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF059669),
                          minimumSize: const Size.fromHeight(48)),
                      onPressed: saving ? null : _save,
                      child: saving
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : const Text('Simpan'),
                    ),
                    const SizedBox(height: 8),
                    TextButton.icon(
                        onPressed: () async {
                          await Store.setSession(null);
                          widget.refresh();
                          if (context.mounted) Navigator.pop(context);
                        },
                        icon: const Icon(Icons.logout, color: Colors.red),
                        label: const Text('Keluar',
                            style: TextStyle(color: Colors.red))),
                  ],
                ),
              ),
      ),
    );
  }
}
