-- ============================================================
-- Fix 38 — Toko online v2: sesi aman, profil pelanggan, pembayaran Wijayapay
-- Jalankan SETELAH fix_37. Idempotent.
-- Efek: semua pelanggan harus login ulang satu kali (token lama tidak berlaku).
-- ============================================================
begin;
create extension if not exists pgcrypto;

-- ---------- 1. Tabel & kolom ----------
create table if not exists shop_sessions (
  token_hash text primary key,
  customer_id text not null references customers(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  last_used_at timestamptz not null default now()
);
create index if not exists idx_shop_sessions_cust on shop_sessions (customer_id);

create table if not exists shop_login_attempts (
  id bigserial primary key,
  kind text not null default 'login',
  email text,
  ip text,
  ok boolean not null default false,
  at timestamptz not null default now()
);
create index if not exists idx_shop_login_attempts_email on shop_login_attempts (email, at desc);
create index if not exists idx_shop_login_attempts_ip on shop_login_attempts (ip, at desc);

alter table shop_sessions enable row level security;
alter table shop_login_attempts enable row level security;
revoke all on shop_sessions, shop_login_attempts from anon, authenticated;

alter table customers add column if not exists contact_phone text;
alter table customers add column if not exists default_address text;

alter table payments add column if not exists gateway_ref text;
alter table payments add column if not exists gateway_trx text;
alter table payments add column if not exists pay_url text;
alter table payments add column if not exists qr_string text;
alter table payments add column if not exists qr_image text;
alter table payments add column if not exists expires_at timestamptz;
alter table payments add column if not exists amount_due numeric;
alter table payments add column if not exists needs_refund boolean not null default false;
create unique index if not exists payments_gateway_ref_uq on payments (gateway_ref) where gateway_ref is not null;

-- ---------- 2. Sesi (token acak, disimpan sebagai hash) ----------
create or replace function _shop_auth(p_token text) returns text
language plpgsql security definer set search_path = public
as $$
declare v_h text; v_cid text; v_exp timestamptz;
begin
  if p_token is null or length(p_token) < 32 or length(p_token) > 200 then return null; end if;
  v_h := encode(sha256(convert_to(p_token, 'UTF8')), 'hex');
  select customer_id, expires_at into v_cid, v_exp from shop_sessions where token_hash = v_h;
  if v_cid is null or v_exp < now() then return null; end if;
  if v_exp < now() + interval '15 days' then
    update shop_sessions set expires_at = now() + interval '30 days', last_used_at = now() where token_hash = v_h;
  end if;
  return v_cid;
end;
$$;

create or replace function _shop_new_session(p_cid text) returns text
language plpgsql security definer set search_path = public
as $$
declare v_tok text := 'TK' || replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
begin
  insert into shop_sessions (token_hash, customer_id, expires_at)
  values (encode(sha256(convert_to(v_tok, 'UTF8')), 'hex'), p_cid, now() + interval '30 days');
  delete from shop_sessions where expires_at < now();
  delete from shop_sessions where customer_id = p_cid and token_hash not in (
    select token_hash from shop_sessions where customer_id = p_cid order by created_at desc limit 10);
  return v_tok;
end;
$$;

create or replace function _shop_check_pass(p_cid text, p_pass text) returns boolean
language plpgsql security definer set search_path = public, extensions
as $$
declare v_hash text; v_salt text; v_ok boolean := false;
begin
  select pass_hash, pass_salt into v_hash, v_salt from customers where id = p_cid;
  if v_hash is null or p_pass is null then return false; end if;
  if v_hash like '$2%' then
    v_ok := (v_hash = crypt(p_pass, v_hash));
  else
    v_ok := (v_hash = _shop_pass_hash(coalesce(v_salt, ''), p_pass));
    if v_ok then   -- upgrade hash lama (sha256) ke bcrypt saat login berhasil
      update customers set pass_hash = crypt(p_pass, gen_salt('bf', 10)), pass_salt = null where id = p_cid;
    end if;
  end if;
  return v_ok;
end;
$$;

-- ---------- 3. Daftar / masuk / keluar ----------
create or replace function shop_register_email(p_email text, p_password text, p_name text default '')
returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_name text := left(btrim(coalesce(p_name, '')), 80);
  v_ip text := _req_ip();
  v_id text; v_hash text; v_n int;
begin
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' or length(v_email) > 120 then
    return json_build_object('ok', false, 'message', 'Format email tidak valid.');
  end if;
  if length(coalesce(p_password, '')) < 8 then
    return json_build_object('ok', false, 'message', 'Password minimal 8 karakter.');
  end if;
  if length(p_password) > 72 then
    return json_build_object('ok', false, 'message', 'Password maksimal 72 karakter.');
  end if;
  select count(*) into v_n from shop_login_attempts
  where kind = 'register' and ip = v_ip and at > now() - interval '1 hour';
  if v_n >= 10 then
    return json_build_object('ok', false, 'message', 'Terlalu banyak pendaftaran. Coba lagi nanti.');
  end if;
  insert into shop_login_attempts (kind, email, ip, ok) values ('register', v_email, v_ip, false);

  select id, pass_hash into v_id, v_hash from customers where email = v_email;
  if v_id is not null and v_hash is not null then
    -- JANGAN timpa password akun yang sudah ada (celah takeover versi lama)
    return json_build_object('ok', false, 'message', 'Email sudah terdaftar. Silakan masuk.');
  end if;
  if v_id is null then
    loop
      v_id := 'CUS-' || to_char(now() at time zone 'Asia/Jakarta', 'YYMMDD') || '-' ||
              lpad((floor(random() * 900000) + 100000)::bigint::text, 6, '0');
      exit when not exists (select 1 from customers where id = v_id);
    end loop;
    insert into customers (id, phone, name, email) values (v_id, 'EMAIL-' || v_id, v_name, v_email);
  end if;
  update customers
  set pass_hash = crypt(p_password, gen_salt('bf', 10)), pass_salt = null,
      name = case when v_name <> '' then v_name else name end
  where id = v_id;
  return json_build_object('ok', true, 'customerId', v_id,
    'name', (select name from customers where id = v_id), 'email', v_email,
    'token', _shop_new_session(v_id));
exception when unique_violation then
  return json_build_object('ok', false, 'message', 'Email sudah terdaftar. Silakan masuk.');
end;
$$;

create or replace function shop_login_email(p_email text, p_password text)
returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_ip text := _req_ip();
  v_id text; v_by_email int; v_by_ip int;
begin
  select count(*) filter (where email = v_email), count(*) filter (where ip = v_ip)
  into v_by_email, v_by_ip
  from shop_login_attempts
  where kind = 'login' and ok = false and at > now() - interval '15 minutes';
  if v_by_email >= 8 or v_by_ip >= 30 then
    return json_build_object('ok', false, 'message', 'Terlalu banyak percobaan. Coba lagi dalam 15 menit.');
  end if;

  select id into v_id from customers where email = v_email;
  if v_id is null or not _shop_check_pass(v_id, p_password) then
    insert into shop_login_attempts (kind, email, ip, ok) values ('login', v_email, v_ip, false);
    delete from shop_login_attempts where at < now() - interval '2 days';
    return json_build_object('ok', false, 'message', 'Email atau password salah.');
  end if;
  delete from shop_login_attempts where kind = 'login' and email = v_email;
  return json_build_object('ok', true, 'customerId', v_id,
    'name', (select name from customers where id = v_id), 'email', v_email,
    'token', _shop_new_session(v_id));
end;
$$;

create or replace function shop_logout(p_token text) returns json
language plpgsql security definer set search_path = public
as $$
begin
  if p_token is not null then
    delete from shop_sessions where token_hash = encode(sha256(convert_to(p_token, 'UTF8')), 'hex');
  end if;
  return json_build_object('ok', true);
end;
$$;

-- ---------- 4. Profil pelanggan ----------
create or replace function shop_get_profile(p_token text) returns json
language plpgsql security definer set search_path = public
as $$
declare v_cid text := _shop_auth(p_token); c record; v_n int; v_sum numeric;
begin
  if v_cid is null then return json_build_object('ok', false, 'message', 'Sesi tidak valid.'); end if;
  select id, name, email, contact_phone, default_address, created_at into c from customers where id = v_cid;
  select count(*), coalesce(sum(total) filter (where status in ('paid','processing','ready','shipping','completed')), 0)
  into v_n, v_sum from orders where customer_id = v_cid and status <> 'cancelled';
  return json_build_object('ok', true,
    'profile', json_build_object('id', c.id, 'name', c.name, 'email', c.email,
      'contactPhone', coalesce(c.contact_phone, ''), 'defaultAddress', coalesce(c.default_address, ''),
      'createdAt', c.created_at),
    'stats', json_build_object('orders', v_n, 'spent', v_sum));
end;
$$;

create or replace function shop_update_profile(p_token text, p_name text, p_phone text default '', p_address text default '')
returns json
language plpgsql security definer set search_path = public
as $$
declare
  v_cid text := _shop_auth(p_token);
  v_name text := left(btrim(coalesce(p_name, '')), 80);
  v_digits text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  v_addr text := left(btrim(coalesce(p_address, '')), 400);
begin
  if v_cid is null then return json_build_object('ok', false, 'message', 'Sesi tidak valid.'); end if;
  if v_name = '' then return json_build_object('ok', false, 'message', 'Nama wajib diisi.'); end if;
  if v_digits <> '' then
    if v_digits like '0%' then v_digits := '62' || substr(v_digits, 2);
    elsif v_digits like '8%' then v_digits := '62' || v_digits; end if;
    if v_digits !~ '^62[0-9]{8,13}$' then
      return json_build_object('ok', false, 'message', 'Nomor WhatsApp tidak valid (contoh: 08123456789).');
    end if;
  end if;
  update customers set name = v_name, contact_phone = nullif(v_digits, ''), default_address = nullif(v_addr, '')
  where id = v_cid;
  return json_build_object('ok', true, 'message', 'Profil disimpan.');
end;
$$;

create or replace function shop_change_password(p_token text, p_old text, p_new text) returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare v_cid text := _shop_auth(p_token);
begin
  if v_cid is null then return json_build_object('ok', false, 'message', 'Sesi tidak valid.'); end if;
  if not _shop_check_pass(v_cid, p_old) then
    return json_build_object('ok', false, 'message', 'Password saat ini salah.');
  end if;
  if length(coalesce(p_new, '')) < 8 or length(p_new) > 72 then
    return json_build_object('ok', false, 'message', 'Password baru 8–72 karakter.');
  end if;
  update customers set pass_hash = crypt(p_new, gen_salt('bf', 10)), pass_salt = null where id = v_cid;
  delete from shop_sessions
  where customer_id = v_cid and token_hash <> encode(sha256(convert_to(p_token, 'UTF8')), 'hex');
  return json_build_object('ok', true, 'message', 'Password diperbarui. Perangkat lain otomatis keluar.');
end;
$$;

-- ---------- 5. Katalog (hanya produk aktif, + konversi satuan) ----------
create or replace function shop_catalog() returns json
language sql stable security definer set search_path = public
as $$
  with stock as (
    select product_id, balance from (
      select product_id, balance, row_number() over (partition by product_id order by id desc) rn
      from stock_ledger) t where rn = 1
  ),
  px as (
    select product_id, json_object_agg(unit_name, price) as prices from (
      select distinct on (product_id, unit_name) product_id, unit_name, price
      from selling_prices where active = true
      order by product_id, unit_name, effective_at desc nulls last) t
    group by product_id
  ),
  pu as (
    select product_id, json_agg(unit_name order by conversion_rate, unit_name) as units,
           json_object_agg(unit_name, conversion_rate) as conv
    from product_units group by product_id
  )
  select coalesce(json_agg(json_build_object(
    'id', p.id, 'name', p.name, 'category', coalesce(p.category, ''), 'barcode', coalesce(p.barcode, ''),
    'baseUnit', p.base_unit, 'units', coalesce(pu.units, json_build_array(p.base_unit)),
    'conv', coalesce(pu.conv, json_build_object(p.base_unit, 1)),
    'prices', coalesce(px.prices, '{}'::json),
    'stock', coalesce(s.balance, 0), 'imageUrl', p.image_url
  ) order by p.category, p.name), '[]'::json)
  from products p
  left join stock s on s.product_id = p.id
  left join px on px.product_id = p.id
  left join pu on pu.product_id = p.id
  where p.active = true;
$$;

-- ---------- 6. Buat order (signature 10 parameter TIDAK berubah) ----------
create or replace function shop_create_order(p_token text, p_items json, p_note text default '', p_name text default '',
  p_fulfillment text default 'pickup', p_address text default '',
  p_lat double precision default null, p_lng double precision default null,
  p_delivery_date date default null, p_delivery_slot text default '')
returns json
language plpgsql security definer set search_path = public
as $$
declare
  v_cid text := _shop_auth(p_token);
  v_today date := (now() at time zone 'Asia/Jakarta')::date;
  v_jkt time := (now() at time zone 'Asia/Jakarta')::time;
  v_oid text; v_total numeric := 0; v_it json; v_pid text; v_unit text; v_qty numeric;
  v_price numeric; v_conv numeric; v_stock numeric; v_n int;
  v_rows jsonb := '[]'::jsonb; v_need jsonb := '{}'::jsonb; k record;
  v_name text := left(btrim(coalesce(p_name, '')), 80);
  v_slot text := left(btrim(coalesce(p_delivery_slot, '')), 40);
begin
  if v_cid is null then
    return json_build_object('ok', false, 'message', 'Sesi tidak valid. Login ulang.');
  end if;
  if p_items is null or json_typeof(p_items) <> 'array' or json_array_length(p_items) = 0 then
    return json_build_object('ok', false, 'message', 'Keranjang kosong.');
  end if;
  if json_array_length(p_items) > 60 then
    return json_build_object('ok', false, 'message', 'Maksimal 60 baris item per pesanan.');
  end if;
  if p_fulfillment not in ('pickup', 'delivery') then
    return json_build_object('ok', false, 'message', 'Metode pengambilan tidak valid.');
  end if;
  select count(*) into v_n from orders where customer_id = v_cid and status = 'pending' and created_at > now() - interval '1 day';
  if v_n >= 5 then
    return json_build_object('ok', false, 'message', 'Ada 5 pesanan menunggu pembayaran. Selesaikan atau batalkan dulu.');
  end if;

  if p_fulfillment = 'delivery' then
    if coalesce(btrim(p_address), '') = '' then
      return json_build_object('ok', false, 'message', 'Alamat lengkap wajib diisi untuk pengiriman.');
    end if;
    if p_delivery_date is null then
      return json_build_object('ok', false, 'message', 'Pilih jadwal pengiriman.');
    end if;
    if p_delivery_date < v_today then
      return json_build_object('ok', false, 'message', 'Jadwal pengiriman tidak boleh di masa lalu.');
    end if;
    if p_delivery_date > v_today + 14 then
      return json_build_object('ok', false, 'message', 'Jadwal pengiriman maksimal 14 hari ke depan.');
    end if;
    if v_slot = 'langsung' and not (v_jkt >= '06:00' and v_jkt < '21:00') then
      return json_build_object('ok', false, 'message', 'Toko sedang tutup (06.00–21.00 WIB). Pilih jadwal pengiriman besok.');
    end if;
  end if;

  -- Validasi tiap baris; harga SELALU dari server
  for v_it in select * from json_array_elements(p_items) loop
    v_pid := v_it ->> 'productId';
    v_unit := v_it ->> 'unit';
    if v_pid is null or v_unit is null or coalesce(v_it ->> 'qty', '') !~ '^[0-9]{1,3}(\.[0-9]{1,2})?$' then
      return json_build_object('ok', false, 'message', 'Data keranjang tidak valid.');
    end if;
    v_qty := (v_it ->> 'qty')::numeric;
    if v_qty <= 0 then
      return json_build_object('ok', false, 'message', 'Jumlah harus lebih dari 0.');
    end if;
    select pu.conversion_rate into v_conv
    from product_units pu join products p on p.id = pu.product_id
    where pu.product_id = v_pid and pu.unit_name = v_unit and p.active = true;
    if v_conv is null then
      return json_build_object('ok', false, 'message', 'Produk atau satuan tidak tersedia: ' || v_pid || '/' || v_unit);
    end if;
    select sp.price into v_price from selling_prices sp
    where sp.product_id = v_pid and sp.unit_name = v_unit and sp.active = true
    order by sp.effective_at desc nulls last limit 1;
    if v_price is null or v_price <= 0 then
      return json_build_object('ok', false, 'message', 'Harga belum tersedia untuk ' || v_pid || '/' || v_unit);
    end if;
    v_need := jsonb_set(v_need, array[v_pid], to_jsonb(coalesce((v_need ->> v_pid)::numeric, 0) + v_qty * v_conv));
    v_rows := v_rows || jsonb_build_object('pid', v_pid, 'unit', v_unit, 'qty', v_qty, 'price', v_price);
    v_total := v_total + v_price * v_qty;
  end loop;

  -- Cek stok dalam satuan dasar, diagregasi per produk
  for k in select key, value::numeric as need from jsonb_each_text(v_need) loop
    select balance into v_stock from stock_ledger where product_id = k.key order by id desc limit 1;
    if coalesce(v_stock, 0) < k.need then
      return json_build_object('ok', false, 'message',
        'Stok tidak cukup untuk ' || coalesce((select name from products where id = k.key), k.key) ||
        ' (tersisa ' || coalesce(v_stock, 0) || ').');
    end if;
  end loop;
  if v_total <= 0 then
    return json_build_object('ok', false, 'message', 'Keranjang kosong.');
  end if;

  loop
    v_oid := 'ORD-' || to_char(now() at time zone 'Asia/Jakarta', 'YYMMDD') || '-' ||
             lpad((floor(random() * 900000) + 100000)::bigint::text, 6, '0');
    exit when not exists (select 1 from orders where id = v_oid);
  end loop;

  insert into orders (id, customer_id, total, note, fulfillment, address, location_lat, location_lng, delivery_date, delivery_slot)
  values (v_oid, v_cid, v_total, left(coalesce(p_note, ''), 300), p_fulfillment,
    case when p_fulfillment = 'delivery' then left(btrim(p_address), 400) else '' end,
    case when p_lat between -90 and 90 then p_lat end,
    case when p_lng between -180 and 180 then p_lng end,
    case when p_fulfillment = 'delivery' then p_delivery_date end,
    case when p_fulfillment = 'delivery' then v_slot else '' end);

  insert into order_items (order_id, product_id, unit_name, qty, price_snapshot, subtotal)
  select v_oid, r ->> 'pid', r ->> 'unit', (r ->> 'qty')::numeric, (r ->> 'price')::numeric,
         (r ->> 'price')::numeric * (r ->> 'qty')::numeric
  from jsonb_array_elements(v_rows) r;

  if v_name <> '' then update customers set name = v_name where id = v_cid; end if;
  return json_build_object('ok', true, 'orderId', v_oid, 'total', v_total, 'fulfillment', p_fulfillment);
end;
$$;

-- ---------- 7. Pembayaran ----------
-- Demo payment dihapus (celah "bayar gratis"). OTP demo dihapus (OTP bocor di respons).
do $$
declare r record;
begin
  for r in select p.oid::regprocedure as sig from pg_proc p
           where p.pronamespace = 'public'::regnamespace
             and p.proname in ('shop_pay_demo', 'shop_request_otp', 'shop_verify_otp', 'shop_create_payment')
  loop
    execute 'drop function ' || r.sig;
  end loop;
end $$;

-- COD saja lewat RPC publik. Pembayaran online dibuat oleh Edge Function wijayapay-create.
create or replace function shop_create_payment(p_token text, p_order_id text, p_method text default 'cod')
returns json
language plpgsql security definer set search_path = public
as $$
declare v_cid text := _shop_auth(p_token); o record; v_pid text;
begin
  if v_cid is null then return json_build_object('ok', false, 'message', 'Sesi tidak valid.'); end if;
  if coalesce(p_method, '') <> 'cod' then
    return json_build_object('ok', false, 'message', 'Gunakan pembayaran online (QRIS) atau pilih COD.');
  end if;
  select * into o from orders where id = p_order_id and customer_id = v_cid for update;
  if not found then return json_build_object('ok', false, 'message', 'Order tidak ditemukan.'); end if;
  if o.status <> 'pending' then return json_build_object('ok', false, 'message', 'Order sudah diproses.'); end if;
  v_pid := 'PAY-' || to_char(now() at time zone 'Asia/Jakarta', 'YYMMDDHH24MISS') || '-' ||
           lpad((floor(random() * 900000) + 100000)::bigint::text, 6, '0');
  insert into payments (id, order_id, provider, method, amount, status)
  values (v_pid, o.id, 'cod', 'cod', o.total, 'initiated');
  update orders set status = 'paid', payment_method = 'cod', updated_at = now() where id = o.id;
  return json_build_object('ok', true, 'paymentId', v_pid, 'method', 'cod', 'amount', o.total);
end;
$$;

-- Dipanggil HANYA oleh Edge Function webhook (service role).
create or replace function shop_confirm_gateway_payment(
  p_ref_id text, p_paid_amount numeric default null, p_trx text default null,
  p_verified boolean default false)
returns json
language plpgsql security definer set search_path = public
as $$
declare pm record; o record; v_fail boolean := false; v_note text;
begin
  select * into pm from payments where gateway_ref = p_ref_id and provider = 'wijayapay';
  if not found then return json_build_object('ok', false, 'message', 'Transaksi tidak dikenal.'); end if;
  select * into o from orders where id = pm.order_id for update;
  if not found then return json_build_object('ok', false, 'message', 'Order tidak ditemukan.'); end if;
  if pm.status = 'paid' then return json_build_object('ok', true, 'message', 'Sudah diproses.', 'orderId', o.id); end if;

  if p_paid_amount is null and not p_verified then
    return json_build_object('ok', false, 'message', 'Nominal pembayaran tidak terverifikasi.');
  end if;
  if p_paid_amount is not null and p_paid_amount < o.total then
    update orders set note = coalesce(note, '') || ' [⚠ PEMBAYARAN KURANG: diterima Rp' || p_paid_amount::bigint || ' dari Rp' || o.total::bigint || ']',
      updated_at = now() where id = o.id;
    return json_build_object('ok', false, 'message', 'Nominal kurang dari total order.');
  end if;

  if o.status = 'pending' then
    begin
      perform _shop_fulfill_order_stock(o.id, 'WP-' || pm.id);
    exception when others then
      v_fail := true;
    end;
    v_note := case when v_fail then ' [⚠ STOK KURANG saat pembayaran masuk — cek stok / refund]' else '' end;
    update orders set status = 'paid', payment_method = 'qris', note = coalesce(note, '') || v_note, updated_at = now()
    where id = o.id;
  elsif o.status = 'cancelled' then
    -- uang masuk setelah order dibatalkan/kedaluwarsa
    update orders set note = coalesce(note, '') || ' [⚠ PERLU REFUND: pembayaran Rp' || o.total::bigint || ' masuk setelah order dibatalkan]',
      updated_at = now() where id = o.id;
    update payments set needs_refund = true where id = pm.id;
  end if;
  update payments set status = 'paid', paid_at = now(), gateway_trx = coalesce(p_trx, gateway_trx), ref = 'WP-' || coalesce(p_trx, '')
  where id = pm.id;
  return json_build_object('ok', true, 'orderId', o.id, 'message', 'Pembayaran dikonfirmasi.');
end;
$$;

-- ---------- 8. Daftar order & lanjutkan pembayaran ----------
create or replace function shop_my_orders(p_token text) returns json
language plpgsql security definer set search_path = public
as $$
declare v_cid text := _shop_auth(p_token); v_orders json; v_items json; v_pays json;
begin
  if v_cid is null then return json_build_object('ok', false, 'message', 'Sesi tidak valid.'); end if;

  -- kedaluwarsa otomatis untuk pembayaran online yang tidak dibayar
  with ex as (
    update payments pm set status = 'expired'
    from orders o
    where pm.order_id = o.id and o.customer_id = v_cid and o.status = 'pending'
      and pm.provider = 'wijayapay' and pm.status = 'initiated'
      and coalesce(pm.expires_at, pm.created_at + interval '1 hour') < now()
    returning o.id)
  update orders set status = 'cancelled', updated_at = now() where id in (select id from ex);

  select coalesce(json_agg(o order by o.created_at desc), '[]'::json) into v_orders
  from orders o where o.customer_id = v_cid;
  select coalesce(json_agg(json_build_object(
      'order_id', oi.order_id, 'product_id', oi.product_id, 'name', coalesce(p.name, oi.product_id),
      'unit_name', oi.unit_name, 'qty', oi.qty, 'price_snapshot', oi.price_snapshot, 'subtotal', oi.subtotal)), '[]'::json)
  into v_items
  from order_items oi join orders o2 on o2.id = oi.order_id left join products p on p.id = oi.product_id
  where o2.customer_id = v_cid;
  select coalesce(json_agg(json_build_object(
      'id', pm.id, 'order_id', pm.order_id, 'provider', pm.provider, 'method', pm.method, 'status', pm.status,
      'amount', coalesce(pm.amount_due, pm.amount), 'pay_url', pm.pay_url, 'qr_image', pm.qr_image,
      'qr_string', pm.qr_string, 'expires_at', pm.expires_at, 'created_at', pm.created_at)), '[]'::json)
  into v_pays
  from payments pm join orders o3 on o3.id = pm.order_id
  where o3.customer_id = v_cid and pm.provider = 'wijayapay';
  return json_build_object('ok', true, 'orders', v_orders, 'items', v_items, 'payments', v_pays);
end;
$$;

create or replace function shop_resume_payment(p_token text, p_order_id text) returns json
language plpgsql security definer set search_path = public
as $$
declare v_cid text := _shop_auth(p_token); o record; pm record;
begin
  if v_cid is null then return json_build_object('ok', false, 'message', 'Sesi tidak valid.'); end if;
  select * into o from orders where id = p_order_id and customer_id = v_cid;
  if not found then return json_build_object('ok', false, 'message', 'Order tidak ditemukan.'); end if;
  if o.status <> 'pending' then
    return json_build_object('ok', false, 'message', 'Order ini sudah tidak menunggu pembayaran.');
  end if;
  select * into pm from payments where order_id = o.id and provider = 'wijayapay' order by created_at desc limit 1;
  if found then
    if pm.status = 'paid' then
      return json_build_object('ok', false, 'message', 'Pembayaran sudah diterima.');
    end if;
    if coalesce(pm.expires_at, pm.created_at + interval '1 hour') <= now() then
      update payments set status = 'expired' where id = pm.id and status = 'initiated';
      update orders set status = 'cancelled', updated_at = now() where id = o.id;
      return json_build_object('ok', false, 'expired', true, 'message', 'Waktu pembayaran habis. Silakan buat pesanan baru.');
    end if;
    return json_build_object('ok', true, 'resume', true, 'paymentId', pm.id, 'method', pm.method,
      'amount', coalesce(pm.amount_due, pm.amount), 'payUrl', pm.pay_url, 'qrImage', pm.qr_image,
      'qrString', pm.qr_string, 'expiresAt', pm.expires_at);
  end if;
  return json_build_object('ok', true, 'needCreate', true, 'amount', o.total);
end;
$$;

-- ---------- 9. Fungsi admin (dipakai /pos) — bentuk respons tetap sama ----------
create or replace function shop_admin_orders(p_admin_pin text) returns json
language plpgsql security definer set search_path = public
as $$
declare v_ids text[]; v_orders json; v_items json; v_custs json; v_pays json;
begin
  if not _admin_pin_ok(p_admin_pin) then
    return json_build_object('ok', false, 'message', 'PIN admin salah.');
  end if;
  select coalesce(array_agg(id), '{}') into v_ids from orders
  where created_at > now() - interval '90 days' or status in ('pending', 'paid', 'processing', 'ready', 'shipping');

  select coalesce(json_agg(o order by o.created_at desc), '[]'::json) into v_orders from orders o where o.id = any(v_ids);
  select coalesce(json_agg(oi), '[]'::json) into v_items from order_items oi where oi.order_id = any(v_ids);
  -- TIDAK mengirim pass_hash / pass_salt / otp_*; nomor kontak asli menggantikan placeholder EMAIL-xxx
  select coalesce(json_agg(json_build_object(
      'id', c.id, 'name', c.name, 'email', c.email,
      'phone', coalesce(nullif(c.contact_phone, ''), c.phone), 'created_at', c.created_at)
    order by c.created_at desc), '[]'::json)
  into v_custs from customers c
  where c.id in (select o2.customer_id from orders o2 where o2.id = any(v_ids));
  select coalesce(json_agg(json_build_object('id', pm.id, 'order_id', pm.order_id, 'provider', pm.provider,
      'method', pm.method, 'status', pm.status, 'amount', pm.amount, 'needs_refund', pm.needs_refund, 'paid_at', pm.paid_at)), '[]'::json)
  into v_pays from payments pm where pm.order_id = any(v_ids);
  return json_build_object('ok', true, 'orders', v_orders, 'items', v_items, 'customers', v_custs, 'payments', v_pays);
end;
$$;

create or replace function shop_admin_set_status(p_admin_pin text, p_order_id text, p_status text) returns json
language plpgsql security definer set search_path = public
as $$
declare o record;
begin
  if not _admin_pin_ok(p_admin_pin) then
    return json_build_object('ok', false, 'message', 'PIN admin salah.');
  end if;
  if p_status not in ('pending','paid','processing','ready','shipping','completed','cancelled') then
    return json_build_object('ok', false, 'message', 'Status tidak valid.');
  end if;
  select * into o from orders where id = p_order_id for update;
  if not found then return json_build_object('ok', false, 'message', 'Order tidak ditemukan.'); end if;
  if o.status = p_status then return json_build_object('ok', true, 'message', 'Status tidak berubah.'); end if;
  if o.status in ('cancelled', 'completed') then
    return json_build_object('ok', false, 'message', 'Order berstatus ' || o.status || ' tidak bisa diubah lagi.');
  end if;

  -- COD: stok & penjualan dicatat saat selesai
  if p_status = 'completed' and o.payment_method = 'cod' then
    perform _shop_fulfill_order_stock(o.id, 'COD-' || o.id);
  end if;
  -- Konfirmasi manual order online (mis. transfer dicek admin): potong stok sekarang
  if p_status = 'paid' and o.status = 'pending' and coalesce(o.payment_method, '') <> 'cod' then
    perform _shop_fulfill_order_stock(o.id, 'MANUAL-' || o.id);
    update payments set status = 'paid', paid_at = now(), ref = 'MANUAL-ADMIN'
    where order_id = o.id and status = 'initiated';
  end if;

  update orders set status = p_status, updated_at = now() where id = o.id;
  return json_build_object('ok', true, 'message', 'Status order ' || o.id || ' -> ' || p_status);
end;
$$;

-- ---------- 10. Hak akses ----------
revoke execute on function _shop_auth(text), _shop_new_session(text), _shop_check_pass(text, text),
  _shop_pass_hash(text, text) from public, anon, authenticated;
revoke execute on function shop_confirm_gateway_payment(text, numeric, text, boolean) from public, anon, authenticated;
grant execute on function shop_confirm_gateway_payment(text, numeric, text, boolean) to service_role;
grant execute on function _shop_auth(text) to service_role;

grant execute on function
  shop_register_email(text, text, text),
  shop_login_email(text, text),
  shop_logout(text),
  shop_get_profile(text),
  shop_update_profile(text, text, text, text),
  shop_change_password(text, text, text),
  shop_catalog(),
  shop_create_order(text, json, text, text, text, text, double precision, double precision, date, text),
  shop_create_payment(text, text, text),
  shop_my_orders(text),
  shop_resume_payment(text, text),
  shop_cancel_order(text, text),
  shop_admin_orders(text),
  shop_admin_set_status(text, text, text)
to anon;

commit;
