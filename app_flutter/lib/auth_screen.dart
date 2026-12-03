import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide Session;
import 'models.dart';
import 'store.dart';

/// Layar login/daftar: satu kolom identitas (email ATAU nomor HP) + password.
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, this.afterAuth});

  final VoidCallback? afterAuth;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  bool register = false;
  final ident = TextEditingController();
  final phone = TextEditingController();
  final name = TextEditingController();
  final pass = TextEditingController();
  bool busy = false;
  String? err;
  bool showPass = false;

  @override
  void dispose() {
    ident.dispose();
    phone.dispose();
    name.dispose();
    pass.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    setState(() {
      busy = true;
      err = null;
    });
    final sb = Supabase.instance.client;
    try {
      Map<String, dynamic>? res;
      if (register) {
        final ph = phone.text.replaceAll(RegExp(r'[^0-9]'), '');
        if (ph.length < 9 || ph.length > 14) {
          throw Exception('Nomor HP wajib diisi (contoh: 08123456789).');
        }
        if (pass.text.length < 8) throw Exception('Password minimal 8 karakter.');
        if (name.text.trim().isEmpty) throw Exception('Nama wajib diisi.');
        final rr = await sb.rpc('shop_register_email', params: {
          'p_email': ident.text.trim(),
          'p_phone': phone.text.trim(),
          'p_password': pass.text,
          'p_name': name.text.trim(),
        });
        res = rr == null ? null : Map<String, dynamic>.from(rr as Map);
      } else {
        final rr = await sb.rpc('shop_login_email', params: {
          'p_email': ident.text.trim(),
          'p_password': pass.text,
        });
        res = rr == null ? null : Map<String, dynamic>.from(rr as Map);
      }
      if (res == null || res['ok'] != true) {
        throw Exception((res?['message'] ?? 'Gagal') as String);
      }
      await Store.setSession(Session(
        token: res['token'] as String,
        cid: (res['customerId'] ?? '') as String,
        name: (res['name'] ?? '') as String,
        email: (res['email'] ?? '') as String,
        phoneStatus: (res['phone'] ?? '').toString().isNotEmpty ? 'ok' : 'missing',
      ));
      if (!mounted) return;
      Navigator.of(context).pop();
      widget.afterAuth?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() => err = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(register ? 'Daftar Pelanggan' : 'Masuk Pelanggan'),
        backgroundColor: const Color(0xFF059669),
        foregroundColor: Colors.white,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (register) ...[
              TextField(
                controller: name,
                decoration: const InputDecoration(
                    labelText: 'Nama lengkap', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                    labelText: 'Nomor HP *',
                    hintText: '08xxxxxxxxxx',
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: ident,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(
                  labelText: register ? 'Email (opsional)' : 'Email atau nomor HP',
                  border: const OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pass,
              obscureText: !showPass,
              decoration: InputDecoration(
                labelText: 'Password${register ? ' (min. 8 karakter)' : ''}',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(showPass ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => showPass = !showPass),
                ),
              ),
            ),
            if (err != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(err!,
                    style: TextStyle(color: Colors.red.shade700, fontSize: 13)),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF059669),
                  padding: const EdgeInsets.symmetric(vertical: 14)),
              onPressed: busy ? null : submit,
              child: busy
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : Text(register ? 'Daftar' : 'Masuk'),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => setState(() {
                register = !register;
                err = null;
              }),
              child: Text(register ? 'Sudah punya akun? Masuk' : 'Belum punya akun? Daftar'),
            ),
          ],
        ),
      ),
    );
  }
}
