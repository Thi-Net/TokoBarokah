import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'models.dart';
import 'order_notify.dart';
import 'store.dart';

/// Layar pesanan pelanggan: daftar + detail status, tombol bayar & batal.
class OrdersScreen extends StatefulWidget {
  const OrdersScreen({super.key});

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> {
  List<dynamic> orders = [];
  Map<String, List<dynamic>> items = {};
  bool loading = true;
  String? err;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      err = null;
    });
    try {
      final sb = Supabase.instance.client;
      final res = await sb.rpc('shop_my_orders',
          params: {'p_token': Store.session!.token});
      if (res == null || res['ok'] != true) {
        throw Exception((res?['message'] ?? 'Gagal memuat pesanan') as String);
      }
      orders = (res['orders'] as List?) ?? [];
      await OrderNotify.compareAndNotify(orders);
      final it = (res['items'] as List?) ?? [];
      final map = <String, List<dynamic>>{};
      for (final row in it) {
        map.putIfAbsent(row['order_id'] as String, () => []).add(row);
      }
      items = map;
    } catch (e) {
      err = e.toString().replaceFirst('Exception: ', '');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  static const statusLabels = {
    'pending': 'Menunggu pembayaran',
    'paid': 'Dibayar — disiapkan',
    'processing': 'Diproses',
    'ready': 'Siap diambil',
    'shipping': 'Dikirim',
    'completed': 'Selesai',
    'cancelled': 'Dibatalkan',
  };

  static const statusColors = {
    'pending': Colors.orange,
    'paid': Color(0xFF059669),
    'processing': Colors.blue,
    'ready': Color(0xFF059669),
    'shipping': Colors.blue,
    'completed': Colors.green,
    'cancelled': Colors.red,
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pesanan Saya'),
        backgroundColor: const Color(0xFF059669),
        foregroundColor: Colors.white,
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : err != null
              ? Center(child: Text(err!, style: const TextStyle(color: Colors.red)))
              : orders.isEmpty
                  ? const Center(child: Text('Belum ada pesanan'))
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.builder(
                        padding: const EdgeInsets.all(12),
                        itemCount: orders.length,
                        itemBuilder: (context, i) =>
                            _orderCard(orders[i] as Map<String, dynamic>),
                      ),
                    ),
    );
  }

  Widget _orderCard(Map<String, dynamic> o) {
    final id = o['id'] as String;
    final status = (o['status'] ?? '') as String;
    final total = (o['total'] ?? 0) as num;
    final fulfillment = (o['fulfillment'] ?? '') as String;
    final its = items[id] ?? [];
    final payMethod = (o['payment_method'] ?? '') as String;
    final pending = status == 'pending';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Colors.grey.shade200)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Text(id,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: (statusColors[status] ?? Colors.grey).withAlpha(30),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  statusLabels[status] ?? status,
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: statusColors[status] ?? Colors.grey),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            ...its.map((row) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(children: [
                    Expanded(
                        child: Text(
                            '${(row as Map)['product_name'] ?? row['product_id']} • ${(row['unit_name'] ?? '')} × ${row['qty']}',
                            style: const TextStyle(fontSize: 13))),
                    Text(Product.rp((row['subtotal'] ?? 0) as num),
                        style: const TextStyle(fontSize: 12)),
                  ]),
                )),
            const Divider(height: 16),
            Row(children: [
              Text(
                  fulfillment == 'delivery' ? '🚚 Diantar' : '🏪 Ambil di toko',
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
              const Spacer(),
              Text(Product.rp(total),
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ]),
            if (pending) ...[
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _pay(id),
                    icon: const Icon(Icons.qr_code, size: 18),
                    label: const Text('Bayar sekarang'),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                  onPressed: () => _cancel(id),
                  icon: const Icon(Icons.close, size: 18),
                  label: const Text('Batal'),
                ),
              ]),
            ] else if (payMethod.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text('Dibayar via ${payMethod.toUpperCase()}',
                  style: const TextStyle(fontSize: 11, color: Colors.grey)),
            ],
          ],
        ),
      ),
    );
  }

  void _pay(String orderId) async {
    final o = orders.firstWhere((e) => (e as Map)['id'] == orderId)
        as Map<String, dynamic>;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => PaySheet(
          orderId: orderId,
          total: (o['total'] ?? 0) as num,
          onChanged: _load),
    );
  }

  Future<void> _cancel(String orderId) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Batalkan pesanan?'),
        content: Text('Pesanan $orderId akan dibatalkan.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Tidak')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Ya, batalkan',
                  style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final res = await Supabase.instance.client.rpc('shop_cancel_order',
          params: {'p_token': Store.session!.token, 'p_order_id': orderId});
      if (res != null && res['ok'] == true) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Pesanan dibatalkan')));
        }
        _load();
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content:
                  Text((res?['message'] ?? 'Gagal membatalkan') as String)));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Gagal: $e')));
      }
    }
  }
}

/* ------------- Popup pembayaran (QRIS / COD) ------------- */
class PaySheet extends StatefulWidget {
  final String orderId;
  final num total;
  final VoidCallback? onChanged;
  const PaySheet(
      {super.key, required this.orderId, required this.total, this.onChanged});

  @override
  State<PaySheet> createState() => _PaySheetState();
}

class _PaySheetState extends State<PaySheet> {
  bool busy = true;
  String? err;
  Map<String, dynamic>? inv;
  bool checking = false;

  @override
  void initState() {
    super.initState();
    _createQris();
  }

  Future<void> _createQris() async {
    setState(() {
      busy = true;
      err = null;
    });
    try {
      final r = await Supabase.instance.client.functions
          .invoke('wijayapay-create', body: {
        'token': Store.session!.token,
        'orderId': widget.orderId,
        'method': 'QRIS',
      });
      final data = r.data;
      if (data is Map && data['ok'] == true) {
        inv = Map<String, dynamic>.from(data);
      } else {
        err = (data?['message'] ?? 'Gagal membuat QRIS') as String;
      }
    } catch (e) {
      err = 'Gagal menghubungi pembayaran: $e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _payCod() async {
    setState(() => busy = true);
    try {
      final res = await Supabase.instance.client.rpc('shop_create_payment',
          params: {
            'p_token': Store.session!.token,
            'p_order_id': widget.orderId,
            'p_method': 'cod',
          });
      if (res != null && res['ok'] == true) {
        if (mounted) {
          Navigator.pop(context);
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text(
                  'Pesanan dicatat dengan COD. Bayar saat barang diterima.')));
        }
        widget.onChanged?.call();
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content:
                  Text((res?['message'] ?? 'Gagal mencatat COD') as String)));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Gagal: $e')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _checkStatus() async {
    setState(() => checking = true);
    try {
      final res = await Supabase.instance.client.rpc('shop_resume_payment',
          params: {'p_token': Store.session!.token, 'p_order_id': widget.orderId});
      if (mounted) {
        if (res != null && res['ok'] == true && res['resume'] != true) {
          // belum ada invoice — order masih menunggu
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Belum terbayar. Coba lagi setelah membayar.')));
        } else {
          await OrderNotify.paymentSuccess(widget.orderId);
          Navigator.pop(context);
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Pembayaran terkonfirmasi — terima kasih!')));
        }
        widget.onChanged?.call();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Belum terbayar. Coba lagi setelah membayar.')));
      }
    } finally {
      if (mounted) setState(() => checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final amount = num.tryParse('${inv?['amount'] ?? widget.total}') ?? widget.total;
    final fee = amount - widget.total;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const Text('Pembayaran',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const Spacer(),
              IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close)),
            ]),
            Text('Pesanan ${widget.orderId}',
                style: const TextStyle(color: Colors.grey)),
            const SizedBox(height: 12),
            const Text('Total yang harus dibayar',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey, fontSize: 12)),
            Text(Product.rp(amount),
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF059669))),
            if (fee > 0)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.amber.shade200),
                ),
                child: Text(
                  'Ada tambahan biaya admin QRIS ${Product.rp(fee)}\nSubtotal ${Product.rp(widget.total)} + admin ${Product.rp(fee)} = total ${Product.rp(amount)}',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11, color: Colors.amber.shade900),
                ),
              ),
            const SizedBox(height: 16),
            if (busy)
              const Padding(
                  padding: EdgeInsets.all(40),
                  child: Center(child: CircularProgressIndicator()))
            else if (err != null)
              Column(children: [
                Text(err!, style: TextStyle(color: Colors.red.shade700)),
                const SizedBox(height: 8),
                FilledButton(onPressed: _createQris, child: const Text('Coba lagi')),
              ])
            else ...[
              if ((inv?['qrImage'] ?? '') != '')
                Center(
                    child: Image.network(inv!['qrImage'] as String,
                        height: 220,
                        errorBuilder: (_, __, ___) =>
                            const SizedBox(height: 60))),
              const SizedBox(height: 12),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF059669)),
                onPressed: checking ? null : _checkStatus,
                icon: checking
                    ? const SizedBox(
                        height: 16,
                        width: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.refresh),
                label: const Text('Saya sudah bayar — cek status'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _payCod,
                icon: const Icon(Icons.payments),
                label: const Text('Bayar tunai saat terima (COD)'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
