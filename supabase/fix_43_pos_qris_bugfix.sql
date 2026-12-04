-- ============================================================
-- Fix 43 — Bugfix + fitur (setelah fix_41, fix_42):
--   B1. Login toko: email ATAU nomor HP lagi (08xx/628xx) + lockout
--       per (email,IP) dari fix_41 tetap berlaku. (Regresi fix_41.)
--   B2. Profil: Nomor WhatsApp otomatis terisi dari nomor login bila kosong.
--   F1. QRIS di POS: invoice QR dinamis Wijayapay senilai total belanja;
--       penjualan dicatat HANYA setelah pembayaran terkonfirmasi webhook.
--   F2. Hapus nama pengutang (hanya bila tidak punya utang tersisa).
-- Idempotent. Tidak destruktif. Jalankan di SQL Editor.
-- ============================================================
begin;

-- ============ B1. shop_login_email: kembalikan cabang nomor HP ============
create or replace function shop_login_email(p_email text, p_password text)
returns json
language plpgsql security definer set search_path = public, extensions
as $fn$
declare
  v_ident text := lower(btrim(coalesce(p_email, '')));
  v_phone text;
  v_ip text := _req_ip();
  v_id text;
  v_by_ident int; v_by_ident_all int; v_by_ip int;
begin
  if v_ident = '' then
    return json_build_object('ok', false, 'message', 'Email atau nomor HP wajib diisi.');
  end if;
  if position('@' in v_ident) = 0 then
    v_phone := regexp_replace(v_ident, '[^0-9]', '', 'g');
    if v_phone like '0%' then v_phone := '62' || substr(v_phone, 2);
    elsif v_phone like '8%' then v_phone := '62' || v_phone; end if;
    if v_phone !~ '^62[0-9]{8,13}$' then
      return json_build_object('ok', false, 'message', 'Nomor HP tidak valid (contoh: 08123456789).');
    end if;
  end if;

  -- A5 (fix_41): lockout per (ident, IP) — penyerang tak bisa mengunci korban
  select count(*) filter (where email = v_ident and ip = v_ip),
         count(*) filter (where email = v_ident),
         count(*) filter (where ip = v_ip)
  into v_by_ident, v_by_ident_all, v_by_ip
  from shop_login_attempts
  where kind = 'login' and ok = false and at > now() - interval '15 minutes';
  if v_by_ident >= 8 or v_by_ident_all >= 60 or v_by_ip >= 30 then
    return json_build_object('ok', false, 'message', 'Terlalu banyak percobaan. Coba lagi dalam 15 menit.');
  end if;

  select id into v_id from customers
  where lower(coalesce(email, '')) = v_ident
     or (v_phone is not null and regexp_replace(coalesce(phone, ''), '[^0-9]', '', 'g') = v_phone)
  limit 1;
  if v_id is null or not _shop_check_pass(v_id, p_password) then
    insert into shop_login_attempts (kind, email, ip, ok) values ('login', v_ident, v_ip, false);
    delete from shop_login_attempts where at < now() - interval '2 days';
    return json_build_object('ok', false, 'message', 'Email/nomor HP atau password salah.');
  end if;
  delete from shop_login_attempts where kind = 'login' and email = v_ident;
  return json_build_object('ok', true, 'customerId', v_id,
    'name', (select name from customers where id = v_id),
    'email', coalesce((select email from customers where id = v_id), ''),
    'phone', (select phone from customers where id = v_id),
    'token', _shop_new_session(v_id));
end;
$fn$;

-- ============ B2. Profil: contact_phone fallback ke nomor login ============
-- shop_get_profile: contactPhone kosong -> tampilkan nomor login (tanpa mengubah data)
create or replace function shop_get_profile(p_token text) returns json
language plpgsql security definer set search_path = public
as $fn$
declare v_cid text := _shop_auth(p_token); c record; v_n int; v_sum numeric;
begin
  if v_cid is null then return json_build_object('ok', false, 'message', 'Sesi tidak valid.'); end if;
  select id, name, email, phone, contact_phone, default_address, created_at into c from customers where id = v_cid;
  select count(*), coalesce(sum(total) filter (where status in ('paid','processing','ready','shipping','completed')), 0)
  into v_n, v_sum from orders where customer_id = v_cid and status <> 'cancelled';
  return json_build_object('ok', true,
    'profile', json_build_object('id', c.id, 'name', c.name, 'email', coalesce(c.email, ''),
      'loginPhone', case when c.phone like 'EMAIL-%' then '' else coalesce(c.phone, '') end,
      'contactPhone', coalesce(nullif(c.contact_phone, ''), case when c.phone like 'EMAIL-%' then '' else coalesce(c.phone, '') end),
      'contactPhoneSaved', coalesce(c.contact_phone, ''),
      'defaultAddress', coalesce(c.default_address, ''),
      'phoneStatus', case when (c.phone like 'EMAIL-%' or coalesce(c.phone, '') = '') and coalesce(c.contact_phone, '') = ''
                          then 'missing' else 'ok' end,
      'createdAt', c.created_at),
    'stats', json_build_object('orders', v_n, 'spent', v_sum));
end;
$fn$;

-- ============ F1. QRIS POS (invoice dinamis Wijayapay) ============
create table if not exists pos_qris_invoices (
  id text primary key,                -- ref: POS-YYMMDD-XXXXXX (dikirim ke gateway sbg ref_id)
  items jsonb not null,
  total numeric not null check (total > 0),
  note text,
  status text not null default 'pending' check (status in ('pending','paid','expired','cancelled')),
  qr_string text,
  qr_image text,
  pay_url text,
  gateway_trx text,
  expires_at timestamptz,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  sale_ids jsonb
);
alter table pos_qris_invoices enable row level security;
revoke all on pos_qris_invoices from anon, authenticated;
grant select, insert, update on pos_qris_invoices to authenticated;
drop policy if exists pos_qris_staff_only on pos_qris_invoices;
create policy pos_qris_staff_only on pos_qris_invoices for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

-- Validasi item (stok & harga) TANPA mencatat penjualan; kembalikan total
create or replace function _pos_qris_validate(p_items json)
returns numeric
language plpgsql security definer set search_path = public
as $fn$
declare
  v_item jsonb; v_conv numeric; v_qty_base numeric; v_stock numeric;
  v_price numeric; v_total numeric := 0; v_n int;
begin
  if p_items is null or json_typeof(p_items) <> 'array' or json_array_length(p_items) = 0 then
    raise exception 'Keranjang kosong.';
  end if;
  select count(*) into v_n from json_array_elements(p_items);
  if v_n > 60 then raise exception 'Maksimal 60 baris item.'; end if;
  for v_item in select * from jsonb_array_elements(p_items::jsonb) loop
    if coalesce(v_item->>'qty', '') !~ '^[0-9]{1,4}(\.[0-9]{1,3})?$' then
      raise exception 'Jumlah tidak valid.';
    end if;
    select conversion_rate into v_conv from product_units
    where product_id = v_item->>'productId' and lower(unit_name) = lower(v_item->>'unitName');
    if v_conv is null then
      raise exception 'Satuan % tidak ditemukan untuk %', v_item->>'unitName', v_item->>'productId';
    end if;
    v_qty_base := (v_item->>'qty')::numeric * v_conv;
    select balance into v_stock from stock_ledger
    where product_id = v_item->>'productId' order by id desc limit 1;
    if coalesce(v_stock, 0) < v_qty_base then
      raise exception 'Stok kurang untuk %: sisa %', v_item->>'productId', coalesce(v_stock, 0);
    end if;
    select price into v_price from selling_prices
    where product_id = v_item->>'productId' and lower(unit_name) = lower(v_item->>'unitName') and active = true
    order by effective_at desc limit 1;
    if v_price is null or v_price <= 0 then
      raise exception 'Harga belum diatur untuk %', v_item->>'productId';
    end if;
    v_total := v_total + (v_item->>'qty')::numeric * v_price;
  end loop;
  if v_total <= 0 then raise exception 'Total tidak valid.'; end if;
  return v_total;
end;
$fn$;
revoke execute on function _pos_qris_validate(json) from public, anon, authenticated;

-- Buat invoice QRIS POS (PIN admin tetap wajib — faktor kedua, semangat fix_40)
create or replace function pos_qris_create(p_pin text, p_items json, p_note text default null)
returns json
language plpgsql security definer set search_path = public
as $fn$
declare
  v_total numeric; v_ref text; v_id uuid;
begin
  if not public.is_staff() then
    return json_build_object('ok', false, 'message', 'Akses hanya untuk staf yang login.');
  end if;
  if not _admin_pin_ok(p_pin) then
    return json_build_object('ok', false, 'message', 'PIN Admin salah atau kosong.');
  end if;
  begin
    v_total := _pos_qris_validate(p_items);
  exception when others then
    return json_build_object('ok', false, 'message', SQLERRM);
  end;
  loop
    v_ref := 'POS-' || to_char(now() at time zone 'Asia/Jakarta', 'YYMMDD') || '-' ||
             lpad((floor(random() * 900000) + 100000)::bigint::text, 6, '0');
    exit when not exists (select 1 from pos_qris_invoices where id = v_ref);
  end loop;
  insert into pos_qris_invoices (id, items, total, note, expires_at)
  values (v_ref, p_items::jsonb, v_total, nullif(btrim(coalesce(p_note, '')), ''), now() + interval '60 minutes');
  -- tandai kedaluwarsa invoice lama yang masih pending
  update pos_qris_invoices set status = 'expired'
  where status = 'pending' and expires_at < now();
  return json_build_object('ok', true, 'ref', v_ref, 'total', v_total,
    'expiresAt', to_char(now() + interval '60 minutes', 'YYYY-MM-DD"T"HH24:MI:SSOF'));
end;
$fn$;
revoke execute on function pos_qris_create(text, json, text) from public, anon;
grant execute on function pos_qris_create(text, json, text) to authenticated;

-- Status invoice (untuk polling kasir)
create or replace function pos_qris_status(p_ref text)
returns json
language plpgsql security definer set search_path = public
as $fn$
declare r record;
begin
  if not public.is_staff() then
    return json_build_object('ok', false, 'message', 'Akses hanya untuk staf yang login.');
  end if;
  select * into r from pos_qris_invoices where id = p_ref;
  if not found then return json_build_object('ok', false, 'message', 'Invoice tidak ditemukan.'); end if;
  if r.status = 'pending' and r.expires_at < now() then
    update pos_qris_invoices set status = 'expired' where id = p_ref;
    r.status := 'expired';
  end if;
  return json_build_object('ok', true, 'status', r.status, 'total', r.total,
    'qrString', r.qr_string, 'qrImage', r.qr_image, 'payUrl', r.pay_url,
    'expiresAt', r.expires_at, 'saleIds', r.sale_ids);
end;
$fn$;
revoke execute on function pos_qris_status(text) from public, anon;
grant execute on function pos_qris_status(text) to authenticated;

-- Pencatatan penjualan saat invoice QRIS dibayar (idempoten; logika = process_multi_sale)
create or replace function _pos_qris_fulfill(p_ref text)
returns json
language plpgsql security definer set search_path = public
as $fn$
declare
  v_inv record; v_item jsonb; v_conv numeric; v_qty_base numeric;
  v_stock numeric; v_hpp numeric; v_price numeric;
  v_total_sale numeric; v_total_hpp numeric; v_profit numeric;
  v_total_profit numeric := 0; v_ids jsonb := '[]'::jsonb; v_id text;
begin
  select * into v_inv from pos_qris_invoices where id = p_ref for update;
  if not found then return json_build_object('ok', false, 'message', 'Invoice tidak ditemukan.'); end if;
  if v_inv.status = 'paid' then
    return json_build_object('ok', true, 'message', 'Sudah diproses.', 'saleIds', v_inv.sale_ids);
  end if;
  if v_inv.status <> 'pending' then
    return json_build_object('ok', false, 'message', 'Invoice berstatus ' || v_inv.status || '.');
  end if;
  for v_item in select * from jsonb_array_elements(v_inv.items) loop
    select conversion_rate into v_conv from product_units
    where product_id = v_item->>'productId' and lower(unit_name) = lower(v_item->>'unitName');
    if v_conv is null then v_conv := 1; end if;
    v_qty_base := (v_item->>'qty')::numeric * v_conv;
    select balance, hpp_avg into v_stock, v_hpp
    from stock_ledger where product_id = v_item->>'productId' order by id desc limit 1;
    v_hpp := coalesce(v_hpp, 0);
    if coalesce(v_stock, 0) < v_qty_base then
      -- stok kurang saat pembayaran masuk: invoice tetap dibayar, catat peringatan
      update pos_qris_invoices set note = coalesce(note, '') || ' [⚠ STOK KURANG saat dibayar — cek stok]'
      where id = p_ref;
    end if;
    select price into v_price from selling_prices
    where product_id = v_item->>'productId' and lower(unit_name) = lower(v_item->>'unitName') and active = true
    order by effective_at desc limit 1;
    if v_price is null then v_price := 0; end if;
    v_id := 'SLS-' || to_char(now(),'YYMMDD') || '-' || floor(random()*900000+100000)::int;
    v_total_sale := (v_item->>'qty')::numeric * v_price;
    v_total_hpp := v_qty_base * v_hpp;
    v_profit := v_total_sale - v_total_hpp;
    perform record_stock_ledger(v_item->>'productId', 'SALE', v_id, 0, v_qty_base, 0);
    insert into sales (id, product_id, unit_name, qty, qty_base, price_snapshot, total_sale,
      hpp_base_snapshot, total_hpp, gross_profit, payment_method, note)
    values (v_id, v_item->>'productId', v_item->>'unitName', (v_item->>'qty')::numeric, v_qty_base,
      v_price, v_total_sale, v_hpp, v_total_hpp, v_profit, 'qris',
      'QRIS-POS ' || p_ref || coalesce(' / ' || v_inv.note, ''));
    v_total_profit := v_total_profit + v_profit;
    v_ids := v_ids || to_jsonb(v_id);
  end loop;
  update pos_qris_invoices set status = 'paid', paid_at = now(), sale_ids = v_ids where id = p_ref;
  return json_build_object('ok', true, 'saleIds', v_ids);
end;
$fn$;
revoke execute on function _pos_qris_fulfill(text) from public, anon, authenticated;

-- Konfirmasi pembayaran dari webhook (analog shop_confirm_gateway_payment)
create or replace function pos_confirm_gateway_payment(
  p_ref_id text, p_paid_amount numeric default null, p_trx text default null,
  p_verified boolean default false)
returns json
language plpgsql security definer set search_path = public
as $fn$
declare v_inv record;
begin
  select * into v_inv from pos_qris_invoices where id = p_ref_id;
  if not found then return json_build_object('ok', false, 'message', 'Transaksi tidak dikenal.'); end if;
  if v_inv.status = 'paid' then return json_build_object('ok', true, 'message', 'Sudah diproses.', 'ref', v_inv.id); end if;
  if v_inv.status <> 'pending' then
    return json_build_object('ok', false, 'message', 'Invoice berstatus ' || v_inv.status || ' — perlu cek manual/refund.');
  end if;
  if p_paid_amount is null and not p_verified then
    return json_build_object('ok', false, 'message', 'Nominal pembayaran tidak terverifikasi.');
  end if;
  if p_paid_amount is not null and p_paid_amount < v_inv.total then
    update pos_qris_invoices set note = coalesce(note, '') || ' [⚠ PEMBAYARAN KURANG: diterima Rp' || p_paid_amount::bigint || ' dari Rp' || v_inv.total::bigint || ']'
    where id = v_inv.id;
    return json_build_object('ok', false, 'message', 'Nominal kurang dari total.');
  end if;
  update pos_qris_invoices set gateway_trx = coalesce(p_trx, gateway_trx) where id = v_inv.id;
  return _pos_qris_fulfill(v_inv.id);
end;
$fn$;
revoke execute on function pos_confirm_gateway_payment(text, numeric, text, boolean) from public, anon, authenticated;
grant execute on function pos_confirm_gateway_payment(text, numeric, text, boolean) to service_role;

-- ============ F2. Hapus nama pengutang ============
create or replace function delete_creditor(p_pin text, p_creditor_id text)
returns json
language plpgsql security definer set search_path = public
as $fn$
declare v_open numeric; v_name text;
begin
  if not public.is_staff() then
    return json_build_object('ok', false, 'message', 'Akses hanya untuk staf yang login.');
  end if;
  if not _admin_pin_ok(p_pin) then
    return json_build_object('ok', false, 'message', 'PIN Admin salah atau kosong.');
  end if;
  select name into v_name from creditors where id = p_creditor_id;
  if not found then return json_build_object('ok', false, 'message', 'Nama tidak ditemukan.'); end if;
  select coalesce(sum(amount), 0) into v_open from debts
  where creditor_id = p_creditor_id and status = 'open';
  if v_open > 0 then
    return json_build_object('ok', false, 'message',
      v_name || ' masih punya utang Rp' || v_open::bigint || '. Lunasi dulu lewat menu Piutang.');
  end if;
  delete from creditors where id = p_creditor_id;
  return json_build_object('ok', true, 'message', v_name || ' dihapus dari daftar pengutang.');
end;
$fn$;
revoke execute on function delete_creditor(text, text) from public, anon;
grant execute on function delete_creditor(text, text) to authenticated;

commit;
