# Toko Barokah — POS & Toko Online

Sistem kasir (POS) dan toko online untuk Toko Barokah.

| Bagian | Lokasi | Keterangan |
|---|---|---|
| Landing | `web/landing.html` → `/` | Halaman depan |
| POS (kasir/admin) | `web/index.html` → `/pos` | Web app kasir, stok, laporan, piutang |
| **Toko online** | `web/shop/index.html` → `/shop` | Katalog, keranjang, akun pelanggan, pembayaran QRIS |
| Backend | `supabase/` | Skema Postgres (SQL bernomor), Edge Function |
| Android | `android/` | Pembungkus WebView POS + notifikasi pesanan |

**Domain produksi:** https://tokobarokahonline.my.id (toko: `/shop`, kasir: `/pos`)
Hosting sementara: GitHub + Vercel. Rencana: pindah ke VPS (lihat bagian *Migrasi ke VPS*).

## Arsitektur singkat

```
Browser ──► Vercel (file statis web/)
   │
   ├─ RPC  ──► Supabase PostgREST ──► fungsi SQL (security definer)
   └─ QRIS ──► Edge Function wijayapay-create ──► Wijayapay
                                  ▲
Wijayapay ──callback──► Edge Function wijayapay-webhook ──► shop_confirm_gateway_payment()
```

Aturan emas: **harga & total selalu dihitung di database**, bukan di browser.

## Setup dari nol / pembaruan

Urutan lengkap ada di [`supabase/README.md`](supabase/README.md). Ringkasnya:

1. Supabase SQL Editor: jalankan `schema.sql`, `fix_01` … `fix_36` (sekali, urut) lalu **`fix_37`** dan **`fix_38`**.
   Catat **PIN admin baru** yang tampil di akhir `fix_37`.
2. Edge Function (butuh [Supabase CLI](https://supabase.com/docs/guides/cli)):
   ```bash
   supabase link --project-ref <project-ref>
   cp .env.example .env   # isi nilai Wijayapay & ADMIN_PIN
   supabase secrets set --env-file .env
   supabase functions deploy wijayapay-create wijayapay-webhook   # verify_jwt=false diatur di supabase/config.toml
   ```
3. Dashboard Wijayapay: set **Callback URL** =
   `https://<project-ref>.supabase.co/functions/v1/wijayapay-webhook`
   (fungsi create juga mengirim `callback_url` yang sama pada setiap transaksi).
4. Vercel → Project → Settings → Domains: tambahkan `tokobarokahonline.my.id` (dan `www` bila perlu), arahkan DNS sesuai petunjuk Vercel.
5. Uji: buat akun di `/shop`, pesan 1 produk termurah, bayar QRIS (mode sandbox dulu), pastikan status berubah **Dibayar** otomatis dan stok berkurang.

## Status keamanan

| Area | Status |
|---|---|
| Token sesi pelanggan acak (hash di DB, kedaluwarsa 30 hari) | ✅ fix_38 |
| Pendaftaran tidak lagi menimpa password akun lain | ✅ fix_38 |
| Password bcrypt (hash lama otomatis di-upgrade saat login) + lockout login | ✅ fix_38 |
| OTP demo & "bayar demo" (bayar gratis) dihapus | ✅ fix_38 |
| Webhook wajib `X-Signature` valid + cek silang status + cek nominal | ✅ Edge Function |
| `shop_admin_orders` tidak lagi membocorkan hash password | ✅ fix_38 |
| `delete_product` tidak lagi menghapus permanen (nonaktifkan saja) | ✅ fix_37 |
| PIN admin: dirotasi paksa bila lemah, lockout 8 gagal/15 menit | ✅ fix_37 |
| Fungsi internal (`record_stock_ledger`, `_shop_*`) tidak bisa dipanggil publik | ✅ fix_37/38 |
| Lock stok per produk, ID acak 6 digit | ✅ fix_37 |
| XSS: semua data dinamis di `/shop` di-escape | ✅ web/shop |
| **POS masih memakai kunci publik (anon) tanpa login** — tabel & RPC POS bisa dipanggil siapa pun yang punya kunci | ⏳ butuh perubahan `/pos` → `supabase/phase2_lockdown_pos.sql` |
| Kredensial login `/pos` masih tertanam di JavaScript | ⏳ butuh perubahan `/pos` |

> Selama Phase 2 belum dilakukan, anggap data kasir (omzet, harga, stok) **tidak sepenuhnya privat**.
> Prioritaskan Supabase Auth di `/pos`.

## Migrasi ke VPS (rencana)

- **Statis (`web/`)**: layani dengan Nginx/Caddy; routing sama dengan `vercel.json` (`/`→landing, `/pos`→index, `/shop`→shop/index).
- **Database**: Supabase self-hosted (docker compose resmi) atau tetap Supabase Cloud. Seluruh logika ada di `supabase/*.sql` sehingga portabel.
- **Edge Function**: jalankan lewat Supabase self-hosted (edge-runtime) atau port ke Node/Deno kecil; env var sama (`.env.example`).
- **Setelah pindah**: ubah `SB_URL`/`SB_KEY` default di `web/shop/index.html` & `web/index.html`, URL callback di dashboard Wijayapay, dan `ALLOWED_ORIGINS`.
- Vendorkan `qrcodejs` ke `web/libs/` (saat ini dimuat dari cdnjs hanya bila gateway tidak mengirim gambar QR).
