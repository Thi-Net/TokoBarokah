# TES-SQL — pengujian manual fix_41 (jalankan di SQL Editor setelah fix_41)

## A1 — Lockout PIN hanya menghitung PIN berbeda
```sql
-- (a) 100x PIN salah SAMA dari satu IP: baris attempt harus tetap 1, PIN benar tetap diterima
truncate admin_pin_attempts;
select count(*) from (
  select 1 from generate_series(1,100) g, lateral (select _admin_pin_ok('99999999','1.2.3.4') as ok) x
) t;                       -- jalankan; lalu:
select count(*) from admin_pin_attempts where ip='1.2.3.4';   -- HARUS 1
select _admin_pin_ok('<pin_benar>','1.2.3.4');                -- HARUS true

-- (b) 9 PIN salah BERBEDA: PIN benar ditolak
truncate admin_pin_attempts;
do $$ begin
  for i in 1..9 loop perform _admin_pin_ok(lpad(i::text,8,'0'),'1.2.3.4'); end loop;
end $$;
select _admin_pin_ok('<pin_benar>','1.2.3.4');                -- HARUS false (terkunci)

-- (c) idempoten: jalankan seluruh fix_41 dua kali tanpa error
```

## A3 — Kedaluwarsa order pending tanpa invoice
```sql
-- buat order pending uji tanpa payment, umur > 1 jam:
insert into orders (id, customer_id, total, status, created_at)
values ('ORD-TEST-EXP1', '<cid_uji>', 10000, 'pending', now() - interval '2 hours');
select shop_my_orders('<token>');          -- atau panggil _shop_expire_stale('<cid_uji>');
select status from orders where id='ORD-TEST-EXP1';   -- HARUS 'cancelled'
-- webhook terlambat tetap menandai PERLU REFUND (perilaku fix_38 tidak berubah)
```

## A6 — Restore stok saat order dibatalkan
```sql
-- skenario: order online paid (stok terpotong) -> dibatalkan
select status, stock_restored from orders where id='<order_id>';   -- sebelum
-- panggil shop_admin_set_status(<pin>, '<order_id>', 'cancelled');
select status, stock_restored from orders where id='<order_id>';   -- stock_restored HARUS true
-- saldo stok produk kembali naik sebanyak qty (cek stock_ledger REFUND)
-- batalkan dua kali: baris REFUND tidak bertambah (idempoten)
```
