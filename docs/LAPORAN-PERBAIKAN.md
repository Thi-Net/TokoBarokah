# Laporan Perbaikan — Security Round 2

Branch: `fix/security-round-2` · Tanggal: 2026-12-04

| ID | Status | Commit | Bukti | Catatan |
|---|---|---|---|---|
| A1 (N1,S1,S5) | Selesai (kode) | `48a937b` | pglast PARSE OK; tes manual di docs/TES-SQL.md | Lockout per tebakan berbeda + admin_verify_pin utk Edge |
| A2 (K2) | Selesai (kode) | `48a937b` | trigger `_strip_angle`; pglast PARSE OK | Data lama dibersihkan via no-op update |
| A3 (T5) | Selesai (kode) | `48a937b` | `_shop_expire_stale` + shop_my_orders/shop_create_order didefinisi ulang | pg_cron hanya didokumentasikan (opsional) |
| A4 (N3) | Selesai (kode) | `48a937b` | cs_rate_check + tabel cs_rate_limit | kill-switch 600/jam |
| A5 (S3) | Selesai (kode) | `48a937b` | shop_login_email per (email,IP) 8 / email-any 60 / IP 30 | |
| A6 (S4) | Selesai (kode) | `48a937b` | `_shop_restore_order_stock` + wire di shop_admin_set_status; baris sales NEGATIF | **pertanyaan pemilik:** pilihan baris negatif (bukan hapus) agar laporan laba korektif — konfirmasi? |
| B1 (N3,N4,N5,N6) | Selesai (kode) | `001067a` | cs-chat ditulis ulang; unit tes `tests/cs_chat_units.mjs` PASS | Tes runtime Deno tidak bisa dijalankan lokal (batas) |
| B2 (T2) | Selesai | `001067a` | default ALLOWED_ORIGINS memuat domain live (cs-chat + wijayapay-create) | secret live tetap perlu di-update manual |
| B3 (S1) | Selesai | `d2788cd` | `grep -R ADMIN_PIN` kosong; verifikasi via admin_verify_pin | |
| D1 (K2) | Selesai | `341034c` | escHtml + escape semua interpolasi data DB; `node --check` OK; `tests/e2e_pos_xss.mjs` PASS | Audit 37 innerHTML; 3 sisanya = alert() teks (aman) |
| D2 (N2,N1) | Selesai | `341034c` | saveAdminPin cek resp.ok/d.ok + update kpos_admin_pin + bridge; polling berhenti setelah 3 fail | |
| C1 (N6) | Selesai | `58e8685` | window.csClear + dipanggil di clearSession | |
| C2 (L2) | Selesai | `58e8685` | QRIS < Rp1.000 disembunyikan + catatan; filter avail konsisten `Math.floor(stock/baseOf)` | |
| C3 (S2) | Selesai | `eeb2889` | qrcodejs lokal `web/libs/qrcode.min.js` SHA-256 `c541ef06…4f36`; tanpa cdnjs | |
| C4 (N6) | Selesai | `58e8685` | bagian baru di privacy.html | |
| C5 (N7,L2) | Selesai | `58e8685` | password min 8 sudah ada (dipastikan); teks transfer→COD; APK link → v0.2.6 + auto-latest tetap | |
| E1 (N1) | Selesai | `b1a8f06` | OrderPollService: stop pada 401/403/ok:false setelah 3 fail; hapus PIN basi; notif "Login ulang" | javac COMPILE OK (android-35) |
| E2 (T4) | Selesai | `b1a8f06` | allowlist exact, kamera-only, guard bridge fromLocalPage(), openUrl https/http saja, saveFile nama-file+mime+ukuran, allowBackup=false + dataExtractionRules | javac OK; assembleDebug belum (tanpa gradlew lokal) |
| F1 (L3) | Selesai | `eeb2889` | permissions minimal di alias-primary-domain.yml; workflows lain sudah punya | |
| F2 (S2) | Selesai | `eeb2889` | CSP-Report-Only di vercel.json (mode lapor) | setelah laporan bersih → ganti ke CSP menegakkan |
| F3 | Selesai | `d2788cd` | .env.example & README: CS_LLM_* didokumentasikan; ADMIN_PIN dihapus | |
| F4 (L1) | Selesai (catatan) | — | xlsx 0.18.5 hanya ekspor; catatan di README belum ditambah → **catatan**: jangan tambah fitur impor sebelum upgrade ≥0.20.2 | |
| H | Sebagian | `tests/` | e2e_pos_xss.mjs PASS; cs_chat_units.mjs PASS; e2e_shop.py Playwright **belum** (Playwright tak tersedia di mesin) | |
| Fase G (K1,K3) | Selesai (kode, menunggu deploy) | `fcc0982`, `cc1ebc3` | fix_42 SQL PARSE OK; web `node --check` OK; javac COMPILE OK; kredensial tertanam 0 (`grep POS_USERS/barokah2026/kasir123` kosong) | **Bukti K1 live (pre-deploy):** smoke 2026-12-04 — `update_selling_price` anon → 409 (fungsi dieksekusi), `selling_prices` → 200, `stock_ledger` → 200, `get_raw_table` → 200. Semua tertutup setelah fix_42 dijalankan + frontend/APK baru ter-deploy |

## Tidak bisa diverifikasi (jujur)
- Semua SQL belum dijalankan di database sungguhan (aturan dokumen: pemilik yang menjalankan).
- Edge Function belum diuji di runtime Deno (deploy + secrets oleh pemilik).
- Uji QRIS sandbox Wijayapay belum dilakukan.
- `./gradlew assembleDebug` Android WebView POS belum dijalankan (javac compile OK terhadap android-35 sebagai verifikasi sintaks).

## Pertanyaan untuk pemilik
1. A6: pembatalan order dibayar dikoreksi dengan **baris sales negatif** (data tidak dihapus) — setuju?
2. Fase G (Supabase Auth staf) — kapan mau dimulai? Perlu jendela perawatan.
3. pg_cron untuk kedaluwarsa order otomatis per 10 menit — mau diaktifkan?
