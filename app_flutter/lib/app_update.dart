import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

/// Cek versi terbaru di GitHub Releases dan tampilkan dialog update
/// bila versi release terbaru > versi app yang terpasang.
class AppUpdate {
  /// Naikkan setiap rilis APK baru.
  static const String currentVersion = '0.2.6';

  static Future<void> check(BuildContext context) async {
    try {
      final res = await http.get(
        Uri.parse(
            'https://api.github.com/repos/Thi-Net/TokoBarokah/releases/latest'),
        headers: {'Accept': 'application/vnd.github+json'},
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return;
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final tag = (data['tag_name'] ?? '') as String;
      final latest = tag.replaceFirst(RegExp(r'^v'), '');
      if (_isNewer(latest, currentVersion)) {
        String apk = '';
        final assets = (data['assets'] as List?) ?? [];
        for (final a in assets) {
          if ((a['name'] ?? '').toString().endsWith('.apk')) {
            apk = (a['browser_download_url'] ?? '').toString();
            break;
          }
        }
        if (!context.mounted) return;
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Text('Update tersedia'),
            content: Text(
                'Versi baru $latest tersedia (versi kamu: $currentVersion).\n'
                'Update sekarang untuk fitur terbaru.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Nanti'),
              ),
              FilledButton(
                onPressed: () async {
                  if (apk.isNotEmpty) {
                    await launchUrl(Uri.parse(apk),
                        mode: LaunchMode.externalApplication);
                  }
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                child: const Text('Update sekarang'),
              ),
            ],
          ),
        );
      }
    } catch (_) {
      // diam: cek update tidak boleh ganggu pemakaian
    }
  }

  /// bandingkan versi semantik "a.b.c"
  static bool _isNewer(String a, String b) {
    final pa = a.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final pb = b.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    for (var i = 0; i < 3; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }
}
