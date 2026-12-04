import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'store.dart';
import 'catalog_screen.dart';
import 'package:workmanager/workmanager.dart';
import 'order_notify.dart';

/// Konfigurasi Supabase — publishable key (aman untuk client).
/// Migrasi ke VPS/homelab (Supabase self-hosted): cukup ganti
/// SUPABASE_URL & SUPABASE_ANON_KEY lewat --dart-define, kode tidak berubah.
const String supabaseUrl = String.fromEnvironment('SUPABASE_URL',
    defaultValue: 'https://zosdcuiulgpjevgbyquw.supabase.co');
const String supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_ZyeF0KWUjAuH9quXYELRuw_HlDDlBo0');

const String edgeFunctionBase = '$supabaseUrl/functions/v1';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(url: supabaseUrl, publishableKey: supabaseAnonKey);
  await Store.loadSession();
  // Notifikasi status pesanan (izin diminta saat init; polling di background)
  Workmanager().initialize(callbackDispatcher);
  await OrderNotify.init();
  await OrderNotify.registerBackground();
  runApp(const TokoBarokahApp());
}

class TokoBarokahApp extends StatelessWidget {
  const TokoBarokahApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Toko Barokah',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF059669), // emerald-600 (brand)
          brightness: Brightness.light,
        ),
        appBarTheme: const AppBarTheme(centerTitle: false),
      ),
      home: const CatalogScreen(),
    );
  }
}
