import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<dynamic> _categories = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
  }

  Future<void> _loadCatalog() async {
    try {
      final res = await Supabase.instance.client.rpc('shop_catalog');
      final cats = <String>{};
      for (final item in res as List) {
        final c = (item['category'] as String?) ?? '';
        if (c.isNotEmpty) cats.add(c);
      }
      if (!mounted) return;
      setState(() {
        _categories = cats.toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Toko Barokah'),
        backgroundColor: const Color(0xFF059669),
        foregroundColor: Colors.white,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text('Gagal memuat: $_error',
                        textAlign: TextAlign.center),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    const Text('Katalog tersambung ke Supabase ✓',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    Text('Kategori: ${_categories.join(', ')}'),
                    const SizedBox(height: 16),
                    const Text(
                        'Fase 1: layar katalog, keranjang, checkout akan dibangun di sini.',
                        style: TextStyle(color: Colors.grey)),
                  ],
                ),
    );
  }
}
