import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'store.dart';

/// Mode POS (kasir) — diakses lewat PIN admin. Tab: Kasir, Pesanan Online,
/// Produk, Laporan. RPC sama dengan POS web.
class PosScreen extends StatefulWidget {
  const PosScreen({super.key});
  @override
  State<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends State<PosScreen> {
  bool _pinOk = false;
  bool _checking = false;
  final _pinCtrl = TextEditingController();

  Future<void> _checkPin() async {
    final pin = _pinCtrl.text.trim();
    if (pin.isEmpty) return;
    setState(() => _checking = true);
    try {
      // Guard PIN lewat RPC admin (server-side validasi).
      final res = await Supabase.instance.client
          .rpc('shop_admin_orders', params: {'p_admin_pin': pin});
      final ok = res is Map && res['ok'] == true;
      if (!mounted) return;
      if (ok) {
        Store.adminPin = pin;
        setState(() => _pinOk = true);
      } else {
        final msg = (res is Map ? res['message'] : null) ?? 'PIN admin salah';
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Gagal: $e')));
      }
    }
    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!_pinOk) return _pinGate();
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Kasir POS'),
          backgroundColor: const Color(0xFF166534),
          foregroundColor: Colors.white,
          actions: [
            IconButton(
              icon: const Icon(Icons.logout),
              tooltip: 'Keluar mode kasir',
              onPressed: () {
                Store.adminPin = null;
                setState(() => _pinOk = false);
              },
            ),
          ],
          bottom: const TabBar(
            indicatorColor: Colors.white,
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white70,
            tabs: [
              Tab(text: 'Kasir', icon: Icon(Icons.point_of_sale)),
              Tab(text: 'Pesanan', icon: Icon(Icons.receipt_long)),
              Tab(text: 'Produk', icon: Icon(Icons.inventory_2)),
              Tab(text: 'Laporan', icon: Icon(Icons.assessment)),
            ],
          ),
        ),
        body: const TabBarView(
          children: [
            CashierTab(),
            AdminOrdersTab(),
            AdminProductsTab(),
            AdminReportTab(),
          ],
        ),
      ),
    );
  }

  Widget _pinGate() {
    return Scaffold(
      appBar: AppBar(title: const Text('Mode Kasir')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_outline, size: 64, color: Color(0xFF166534)),
              const SizedBox(height: 16),
              const Text('Masukkan PIN Admin',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              TextField(
                controller: _pinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                maxLength: 8,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  hintText: '••••',
                  counterText: '',
                ),
                onSubmitted: (_) => _checkPin(),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _checking ? null : _checkPin,
                child: _checking
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Masuk Kasir'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============ KASIR ============
class CashierTab extends StatefulWidget {
  const CashierTab({super.key});
  @override
  State<CashierTab> createState() => _CashierTabState();
}

class _CashierTabState extends State<CashierTab> {
  List _products = [];
  final List<Map<String, dynamic>> _cart = [];
  bool _loading = true;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await Supabase.instance.client.rpc('get_active_products_list');
      if (mounted) setState(() { _products = List.from(res); _loading = false; });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Gagal muat produk: $e')));
      }
    }
  }

  List get _filtered {
    if (_search.isEmpty) return _products;
    final q = _search.toLowerCase();
    return _products.where((p) {
      final name = (p['name'] ?? '').toString().toLowerCase();
      final bc = (p['barcode'] ?? '').toString().toLowerCase();
      return name.contains(q) || bc.contains(q) || p['id'].toString().toLowerCase().contains(q);
    }).toList();
  }

  Map<String, num> _prices(p) {
    final pr = p['prices'];
    final out = <String, num>{};
    if (pr is Map) pr.forEach((k, v) => out[k.toString()] = num.tryParse(v.toString()) ?? 0);
    return out;
  }

  int _stockOf(p) {
    final s = p['stock'];
    return s is num ? s.toInt() : 0;
  }

  void _addProduct(p) {
    final prices = _prices(p);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(p['name'], style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              const SizedBox(height: 8),
              Text('Stok: ${_stockOf(p)} ${p['baseUnit'] ?? ''}'),
              const SizedBox(height: 12),
              ...(prices.keys).map((u) => ListTile(
                title: Text(u),
                subtitle: Text('Rp${_fmt(prices[u] ?? 0)}'),
                trailing: const Icon(Icons.add_circle, color: Color(0xFF166534)),
                onTap: () => Navigator.pop(ctx, u),
              )),
            ],
          ),
        ),
      ),
    ).then((unit) {
      if (unit == null) return;
      final price = _prices(p)[unit] ?? 0;
      // merge kalau produk+unit sama
      final i = _cart.indexWhere((c) => c['productId'] == p['id'] && c['unitName'] == unit);
      if (i != -1) {
        _cart[i]['qty'] += 1;
        _cart[i]['subtotal'] = _cart[i]['qty'] * _cart[i]['price'];
      } else {
        _cart.add({
          'productId': p['id'],
          'productName': p['name'],
          'unitName': unit,
          'qty': 1,
          'price': price,
          'subtotal': price,
        });
      }
      setState(() {});
    });
  }

  int get _total {
    var t = 0;
    for (final c in _cart) {
      t += (c['subtotal'] as num).toInt();
    }
    return t;
  }

  void _editQty(int i, int delta) {
    final q = (_cart[i]['qty'] as num).toInt() + delta;
    if (q <= 0) { _cart.removeAt(i); } else { _cart[i]['qty'] = q; _cart[i]['subtotal'] = q * _cart[i]['price']; }
    setState(() {});
  }

  Future<void> _checkout() async {
    if (_cart.isEmpty) return;
    final method = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Padding(padding: EdgeInsets.all(12), child: Text('Metode Pembayaran', style: TextStyle(fontWeight: FontWeight.bold))),
          ListTile(leading: const Icon(Icons.payments), title: const Text('Tunai (cash)'), onTap: () => Navigator.pop(ctx, 'cash')),
          ListTile(leading: const Icon(Icons.transfer_within_a_station), title: const Text('Transfer'), onTap: () => Navigator.pop(ctx, 'transfer')),
          ListTile(leading: const Icon(Icons.book_online), title: const Text('Bon (utang)'), onTap: () => Navigator.pop(ctx, 'bon')),
        ]),
      ),
    );
    if (method == null) return;
    String? creditorId;
    if (method == 'bon') {
      try {
        final cr = await Supabase.instance.client.rpc('get_creditors');
        if (!mounted) return;
        creditorId = await showModalBottomSheet<String>(
          context: context,
          builder: (ctx) => SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Padding(padding: EdgeInsets.all(12), child: Text('Pilih nama peminjam', style: TextStyle(fontWeight: FontWeight.bold))),
              ...(cr is List ? cr : []).map<Widget>((c) => ListTile(
                title: Text(c['name'] ?? '?'),
                onTap: () => Navigator.pop(ctx, c['id']),
              )),
            ]),
          ),
        );
        if (creditorId == null) return;
      } catch (_) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Gagal muat daftar piutang')));
        return;
      }
    }
    final pin = Store.adminPin;
    try {
      final res = await Supabase.instance.client.rpc('process_multi_sale', params: {
        'p_items': _cart,
        'p_payment_method': method,
        'p_creditor_id': creditorId,
        'p_pin': pin,
        'p_note': null,
      });
      if (!mounted) return;
      final ids = (res is Map && res['saleIds'] is List) ? (res['saleIds'] as List) : [];
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Transaksi berhasil! Total Rp${_fmt(_total)}'
            + (ids.isNotEmpty ? ' (${ids.first})' : '')
            + (method == 'bon' ? ' — tercatat di piutang' : '')),
        backgroundColor: Colors.green));
      setState(_cart.clear as void Function());
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal simpan: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(8),
        child: TextField(
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            hintText: 'Cari nama / barcode / ID produk',
            border: OutlineInputBorder(),
            isDense: true),
          onChanged: (v) => setState(() => _search = v),
        ),
      ),
      Expanded(child: ListView.builder(
        itemCount: _filtered.length,
        itemBuilder: (ctx, i) {
          final p = _filtered[i];
          final stock = _stockOf(p);
          return ListTile(
            leading: stock == 0
                ? const Icon(Icons.remove_circle_outline, color: Colors.red)
                : const Icon(Icons.inventory, color: Color(0xFF166534)),
            title: Text(p['name'] ?? ''),
            subtitle: Text('${p['id']} • stok $stock ${(p['baseUnit'] ?? '')}'),
            trailing: Text('Rp${_fmt((_prices(p)[p['baseUnit']] ?? 0))}'),
            onTap: stock == 0 ? null : () => _addProduct(p),
          );
        },
      )),
      if (_cart.isNotEmpty) Container(
        color: Colors.white,
        padding: const EdgeInsets.all(8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(height: 120, child: ListView.builder(
            itemCount: _cart.length,
            itemBuilder: (ctx, i) => Row(children: [
              Expanded(child: Text('${_cart[i]['productName']} (${_cart[i]['unitName']}) ×${_cart[i]['qty']}')),
              Text('Rp${_fmt(_cart[i]['subtotal'])}'),
              IconButton(icon: const Icon(Icons.remove_circle_outline, size: 20), onPressed: () => _editQty(i, -1)),
              IconButton(icon: const Icon(Icons.add_circle_outline, size: 20), onPressed: () => _editQty(i, 1)),
            ]),
          )),
          Row(children: [
            Expanded(child: Text('Total: Rp${_fmt(_total)}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
            FilledButton(onPressed: _checkout, child: const Text('Bayar')),
          ]),
        ]),
      ),
    ]);
  }
}

// ============ PESANAN ONLINE ============
class AdminOrdersTab extends StatefulWidget {
  const AdminOrdersTab({super.key});
  @override
  State<AdminOrdersTab> createState() => _AdminOrdersTabState();
}

class _AdminOrdersTabState extends State<AdminOrdersTab> {
  List _orders = [];
  bool _loading = true;

  static const _labels = {
    'pending': 'Menunggu Bayar', 'paid': 'Dibayar', 'processing': 'Diproses',
    'ready': 'Siap Diambil', 'shipping': 'Dikirim', 'completed': 'Selesai',
    'cancelled': 'Dibatalkan', 'failed': 'Gagal',
  };
  static const _flowPickup = ['pending', 'paid', 'processing', 'ready', 'completed'];
  static const _flowDelivery = ['pending', 'paid', 'processing', 'shipping', 'completed'];

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final res = await Supabase.instance.client
          .rpc('shop_admin_orders', params: {'p_admin_pin': Store.adminPin});
      if (mounted) setState(() {
        _orders = res is Map && res['orders'] is List ? List.from(res['orders']) : [];
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal: $e')));
      }
    }
  }

  Future<void> _setStatus(Map o, String status) async {
    try {
      final res = await Supabase.instance.client.rpc('shop_admin_set_status', params: {
        'p_admin_pin': Store.adminPin, 'p_order_id': o['id'], 'p_status': status});
      if (!mounted) return;
      final ok = res is Map && res['ok'] == true;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok ? 'Status pesanan ${o['id']} → ${_labels[status] ?? status}'
                         : (res is Map ? res['message'] : 'Gagal')),
        backgroundColor: ok ? Colors.green : Colors.orange));
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_orders.isEmpty) return Center(child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [const Text('Belum ada pesanan online'),
        IconButton(onPressed: _load, icon: const Icon(Icons.refresh))]));
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        itemCount: _orders.length,
        itemBuilder: (ctx, i) {
          final o = _orders[i];
          final status = (o['status'] ?? 'pending').toString();
          final flow = o['fulfillment'] == 'delivery' ? _flowDelivery : _flowPickup;
          final idx = flow.indexOf(status);
          final next = (idx >= 0 && idx + 1 < flow.length) ? flow[idx + 1] : null;
          return Card(
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('${o['id']}', style: const TextStyle(fontWeight: FontWeight.bold))),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: status == 'completed' ? Colors.green
                          : status == 'cancelled' || status == 'failed' ? Colors.red
                          : Colors.orange,
                      borderRadius: BorderRadius.circular(12)),
                    child: Text(_labels[status] ?? status,
                      style: const TextStyle(color: Colors.white, fontSize: 12)),
                  ),
                ]),
                const SizedBox(height: 4),
                Text('Rp${_fmt(o['total'])} • ${(o['fulfillment'] ?? 'pickup') == 'delivery' ? 'Kirim' : 'Ambil di toko'} • ${o['payment_method'] ?? '-'}'),
                if (o['address'] != null) Text(o['address'], style: const TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 8),
                Row(children: [
                  TextButton(onPressed: _load, child: const Text('Refresh')),
                  const Spacer(),
                  if (next != null) FilledButton(
                    onPressed: () => _setStatus(o, next),
                    child: Text('→ ${_labels[next] ?? next}')),
                ]),
              ]),
            ),
          );
        },
      ),
    );
  }
}

// ============ PRODUK ============
class AdminProductsTab extends StatefulWidget {
  const AdminProductsTab({super.key});
  @override
  State<AdminProductsTab> createState() => _AdminProductsTabState();
}

class _AdminProductsTabState extends State<AdminProductsTab> {
  List _products = [];
  bool _loading = true;
  String _search = '';

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final res = await Supabase.instance.client.rpc('get_active_products_list');
      if (mounted) setState(() { _products = List.from(res); _loading = false; });
    } catch (e) {
      if (mounted) { setState(() => _loading = false); }
    }
  }

  int _stockOf(p) { final s = p['stock']; return s is num ? s.toInt() : 0; }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final list = _search.isEmpty ? _products : _products.where((p) =>
      (p['name'] ?? '').toString().toLowerCase().contains(_search.toLowerCase())).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(8),
        child: TextField(
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search),
            hintText: 'Cari produk', border: OutlineInputBorder(), isDense: true),
          onChanged: (v) => setState(() => _search = v))),
      Expanded(child: ListView.builder(
        itemCount: list.length,
        itemBuilder: (ctx, i) {
          final p = list[i];
          final stock = _stockOf(p);
          final low = stock <= ((p['reorder'] ?? 5) as num).toInt();
          return ListTile(
            leading: stock == 0
                ? const Icon(Icons.error_outline, color: Colors.red)
                : Icon(low ? Icons.warning_amber_outlined : Icons.check_circle_outline,
                    color: low ? Colors.orange : Colors.green),
            title: Text(p['name'] ?? ''),
            subtitle: Text('${p['id']} • stok $stock ${(p['baseUnit'] ?? '')} • ${(p['category'] ?? '-')}'),
          );
        })),
    ]);
  }
}

// ============ LAPORAN ============
class AdminReportTab extends StatefulWidget {
  const AdminReportTab({super.key});
  @override
  State<AdminReportTab> createState() => _AdminReportTabState();
}

class _AdminReportTabState extends State<AdminReportTab> {
  Map? _summary;
  bool _loading = true;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final res = await Supabase.instance.client.rpc('get_dashboard_summary');
      if (mounted) setState(() { _summary = res is Map ? Map.from(res) : null; _loading = false; });
    } catch (e) {
      if (mounted) { setState(() => _loading = false); }
    }
  }

  Widget _card(String title, String value, Color color) => Card(
    child: Padding(padding: const EdgeInsets.all(16),
      child: Column(children: [
        Text(title, style: const TextStyle(fontSize: 12, color: Colors.grey)),
        const SizedBox(height: 4),
        Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color)),
      ])));

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final f = (_summary?['finance'] ?? {}) as Map;
    final inv = (_summary?['inventoryHealth'] ?? {}) as Map;
    final items = (inv['items'] ?? []) is List ? List.from(inv['items'] ?? []) : [];
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(8), children: [
        Row(children: [
          Expanded(child: _card('Penjualan', 'Rp${_fmt(f['sales'])}', Colors.green)),
          Expanded(child: _card('Laba Kotor', 'Rp${_fmt(f['grossProfit'])}', Colors.blue)),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: _card('Pembelian', 'Rp${_fmt(f['purchases'])}', Colors.orange)),
          Expanded(child: _card('Laba Bersih', 'Rp${_fmt(f['netProfit'])}', const Color(0xFF166534))),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: _card('Stok Aman', '${inv['safe'] ?? 0}', Colors.green)),
          Expanded(child: _card('Stok Rendah', '${inv['low'] ?? 0}', Colors.orange)),
          Expanded(child: _card('Stok Habis', '${inv['critical'] ?? 0}', Colors.red)),
        ]),
        const SizedBox(height: 12),
        const Text('Perlu restock:', style: TextStyle(fontWeight: FontWeight.bold)),
        ...items.map((it) => ListTile(
          dense: true,
          leading: const Icon(Icons.warning_amber_outlined, color: Colors.red),
          title: Text(it['name'] ?? ''),
          subtitle: Text('stok ${it['stock']}'))),
        TextButton(onPressed: _load, child: const Text('Refresh')),
      ]),
    );
  }
}

String _fmt(dynamic v) {
  final n = v is num ? v : num.tryParse('$v') ?? 0;
  final s = n.toInt().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final rem = s.length - i;
    b.write(s[i]);
    if (rem > 1 && rem % 3 == 1) b.write('.');
  }
  return b.toString();
}
