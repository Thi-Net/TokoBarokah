import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

/// Konfigurasi (harus sinkron dengan main.dart --dart-define)
class SupabaseConfigUrl {
  static const url = String.fromEnvironment('SUPABASE_URL',
      defaultValue: 'https://zosdcuiulgpjevgbyquw.supabase.co');
  static const anonKey = String.fromEnvironment('SUPABASE_ANON_KEY',
      defaultValue: 'sb_publishable_ZyeF0KWUjAuH9quXYELRuw_HlDDlBo0');
}

/// Notifikasi status pesanan: polling shop_my_orders (terbatim di
/// background via Workmanager) + notifikasi lokal saat ada perubahan.
class OrderNotify {
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static const _taskName = 'tb_order_poll';

  static Future<void> init() async {
    const android = AndroidInitializationSettings('@mipmap/launcher_icon');
    await _plugin.initialize(
        const InitializationSettings(android: android));
    // minta izin notifikasi (Android 13+)
    await _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
  }

  /// Polling periodik di background (15 menit, batas Workmanager).
  static Future<void> registerBackground() async {
    await Workmanager().registerPeriodicTask(
      'tb_order_poll_id',
      _taskName,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingWorkPolicy.keep,
    );
  }

  /// Dipanggil Workmanager di isolate terpisah.
  static Future<void> backgroundTask() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('shop_session');
      if (raw == null) return;
      final token =
          ((jsonDecode(raw) as Map)['token'] ?? '') as String;
      if (token.isEmpty) return;
      // store.dart pakai static; di isolate init manual cukup via prefs token
      // isolate terpisah: Supabase belum di-init — panggil PostgREST langsung
      final url = Uri.parse(
          '${SupabaseConfigUrl.url}/rest/v1/rpc/shop_my_orders');
      final anon = SupabaseConfigUrl.anonKey;
      final httpRes = await http.post(url,
          headers: {
            'apikey': anon,
            'Authorization': 'Bearer $anon',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'p_token': token}));
      if (httpRes.statusCode != 200) return;
      final data = jsonDecode(httpRes.body);
      final rows = (data is Map ? data['orders'] : data) as List?;
      if (rows == null) return;
      final Map<String, String> status = {
        for (final o in rows)
          (o['id'] ?? '').toString(): (o['status'] ?? '').toString(),
      };
      final savedRaw = prefs.getString('order_notify_status') ?? '{}';
      final saved = Map<String, String>.from(jsonDecode(savedRaw));
      final plugin = FlutterLocalNotificationsPlugin();
      await plugin.initialize(const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/launcher_icon')));
      int n = 0;
      for (final e in status.entries) {
        final old = saved[e.key];
        if (old != null && old != e.value) {
          await _notify(plugin,
              title: 'Pesanan diperbarui',
              body: '${e.key} → ${_label(e.value)}',
              id: n++);
        }
      }
      await prefs.setString(
          'order_notify_status', jsonEncode(status));
    } catch (_) {
      // jangan crash di background
    }
  }

  /// Pembanding cepat saat app aktif (dipanggil dari layar Pesanan).
  static Future<void> compareAndNotify(List rows) async {
    final prefs = await SharedPreferences.getInstance();
    final savedRaw = prefs.getString('order_notify_status') ?? '{}';
    final saved = Map<String, String>.from(jsonDecode(savedRaw));
    int n = DateTime.now().millisecondsSinceEpoch % 1000;
    for (final o in rows) {
      final id = (o['id'] ?? '').toString();
      final st = (o['status'] ?? '').toString();
      final old = saved[id];
      if (old != null && old != st) {
        await _notify(_plugin,
            title: 'Pesanan diperbarui',
            body: '$id → ${_label(st)}',
            id: n++);
      }
    }
    final Map<String, String> status = {
      for (final o in rows)
        (o['id'] ?? '').toString(): (o['status'] ?? '').toString(),
    };
    await prefs.setString('order_notify_status', jsonEncode(status));
  }

  /// Notif sukses pembayaran (dipanggil setelah cek status bayar sukses).
  static Future<void> paymentSuccess(String orderId) async {
    await _notify(_plugin,
        title: 'Pembayaran berhasil 🎉',
        body: '$orderId sudah kami terima. Terima kasih!',
        id: 99);
  }

  static Future<void> _notify(FlutterLocalNotificationsPlugin plugin,
      {required String title,
      required String body,
      required int id}) async {
    const android = AndroidNotificationDetails(
      'order_status',
      'Status Pesanan',
      channelDescription: 'Update status pesanan Toko Barokah',
      importance: Importance.high,
      priority: Priority.high,
    );
    await plugin.show(
        id, title, body, const NotificationDetails(android: android));
  }

  static String _label(String s) {
    switch (s) {
      case 'pending':
        return 'Menunggu pembayaran';
      case 'paid':
        return 'Dibayar';
      case 'processing':
        return 'Diproses';
      case 'ready':
        return 'Siap diambil';
      case 'shipping':
        return 'Dikirim';
      case 'completed':
        return 'Selesai';
      case 'cancelled':
        return 'Dibatalkan';
      default:
        return s;
    }
  }
}

/// Entry-point Workmanager (top-level, wajib).
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    await OrderNotify.backgroundTask();
    return true;
  });
}
