# Supabase — urutan eksekusi

Semua file dijalankan di **SQL Editor** dan aman diulang (idempotent), kecuali `schema.sql` (instalasi awal).

| # | File | Isi |
|---|---|---|
| 1 | `schema.sql` | Tabel inti POS, fungsi stok/penjualan |
| 2 | `fix_01` … `fix_36` | Riwayat perubahan; jalankan berurutan pada instalasi baru. PIN yang dulu tertanam sudah dinetralkan. |
| 3 | **`fix_37_security_hardening.sql`** | PIN admin terpusat + lockout, rotasi PIN lemah, kunci tabel internal, soft-delete produk, lock stok, cabut akses fungsi internal |
| 4 | **`fix_38_shop_wijayapay.sql`** | Sesi aman, profil pelanggan, katalog, order, pembayaran Wijayapay, fungsi admin |
| — | `phase2_lockdown_pos.sql` | **Jangan dijalankan** sebelum `/pos` memakai Supabase Auth |

Instalasi **yang sudah berjalan**: cukup jalankan `fix_37` lalu `fix_38`.

### Setelah `fix_37`
Hasil query terakhir menampilkan **PIN admin baru** bila PIN lama lemah (mis. `1234`). Catat segera — hanya tampil sekali.
Untuk mengganti PIN sendiri:
```sql
select admin_change_pin('<PIN lama>', '<PIN baru 8–12 digit>');
```
PIN produk diverifikasi lewat RPC `admin_verify_pin` (lockout terpusat fix_41) — tidak perlu secret:
(tidak ada secret PIN; hapus ADMIN_PIN lama bila masih ada dengan `supabase secrets unset ADMIN_PIN`).

### Setelah `fix_38`
- Semua pelanggan harus **login ulang** satu kali (token lama `TOK-…` tidak berlaku — ini disengaja).
- Pesanan online yang sudah dibuat dengan Mayar tetap tersimpan; pembayaran baru memakai Wijayapay.
- Catatan di panel admin POS: bila order berisi tanda `⚠ PERLU REFUND` / `⚠ STOK KURANG` / `⚠ PEMBAYARAN KURANG`, tangani manual.

### Edge Function
| Fungsi | Peran | JWT |
|---|---|---|
| `wijayapay-create` | Membuat invoice QRIS untuk order milik pelanggan | tidak (token sesi divalidasi di dalam) |
| `wijayapay-webhook` | Menerima callback, validasi `X-Signature`, konfirmasi bayar | tidak (wajib, dipanggil Wijayapay) |
| `product-image` | Upload foto produk ke Cloudinary (PIN admin) | tidak berubah |

Deploy: `supabase functions deploy wijayapay-create wijayapay-webhook` (pengaturan JWT ada di `config.toml`).

### Batasan yang diketahui
- Membatalkan order yang **sudah dibayar** belum mengembalikan stok otomatis (stok sudah dipotong saat bayar). Kembalikan manual lewat stock opname/pembelian bila perlu.
- `process_multi_sale` (penjualan kasir kredit/bon) menolak PIN salah dengan `raise exception`, sehingga percobaan gagal di jalur itu tidak masuk hitungan lockout (jalur lain tetap terhitung).
- Ketergantungan `/pos` pada kunci publik: lihat `phase2_lockdown_pos.sql`.
