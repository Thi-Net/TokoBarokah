# RUNBOOK DARURAT (dijalankan MANUAL oleh pemilik — jangan dijalankan agent)

## P0-1 — Buka kunci admin (N1)
Setelah `fix_41` dijalankan, lockout hanya menghitung PIN berbeda — poller tidak lagi mengunci admin.
Bila admin masih terkunci dari kejadian lama, di Supabase SQL Editor:

```sql
truncate admin_pin_attempts;
```

Lalu di APK POS Android: keluar → login ulang (memperbarui PIN tersimpan).

## P0-2 — CORS domain live (T2)
```bash
supabase secrets set ALLOWED_ORIGINS=https://tokobarokah-two.vercel.app,https://tokobarokahonline.my.id,https://tokobarokah.vercel.app
supabase functions deploy wijayapay-create cs-chat
```

## P0-3 — Cek postur keamanan (read-only)
```bash
bash scripts/security-smoke.sh   # isi SB & KEY dulu
```

## P0-4 — Anggap kredensial lama bocor (K3)
`taufik/barokah2026`, `kasir/kasir123`, PIN lama ada di riwayat git publik.
Ganti password login POS setelah Fase G (Supabase Auth staf) diterapkan.

## Urutan deploy (staging dulu)
1. P0 di atas.
2. `fix_41_hardening_round2.sql` di SQL Editor (staging → produksi).
3. `supabase functions deploy wijayapay-create wijayapay-webhook product-image cs-chat`;
   set secret baru `CS_LLM_BASE_URL`, `CS_LLM_API_KEY`, `CS_LLM_MODEL` (jika mau LLM);
   `supabase secrets unset ADMIN_PIN` bila masih ada.
4. Push `main` → Vercel. Login ulang POS & APK (PIN tersimpan diperbarui).
5. Uji sandbox Wijayapay: order → bayar QRIS → status otomatis Dibayar (belum teruji).
6. Fase G (Supabase Auth staf) di jendela terpisah, setelah persetujuan.
