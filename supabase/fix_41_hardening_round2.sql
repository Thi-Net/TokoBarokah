-- ============================================================
-- Fix 41 — Hardening round 2 (temuan audit 2026-12-04)
-- Jalankan di Supabase SQL Editor SETELAH fix_37, fix_38, fix_39, fix_40.
-- Idempotent (create or replace / if not exists). Tidak destruktif.
-- CATATAN: dokumen audit menyebut nama file fix_39; di repo fix_39 sudah
-- terpakai (phone auth), maka hardening ini bernomor fix_41.
-- ============================================================
begin;

-- ============ A1 — Lockout PIN hanya menghitung PIN BERBEDA (N1, S1, S5) ============
alter table admin_pin_attempts add column if not exists pin_hash text;

create or replace function _req_ip() returns text
language sql stable
as $fnip$
  select coalesce(
    nullif(nullif(current_setting('request.headers', true)::json ->> 'cf-connecting-ip', ''), ''),
    nullif(nullif(current_setting('request.headers', true)::json ->> 'x-real-ip', ''), ''),
    nullif(btrim((string_to_array(nullif(current_setting('request.headers', true)::json ->> 'x-forwarded-for', ''), ','))[array_length(string_to_array(nullif(current_setting('request.headers', true)::json ->> 'x-forwarded-for', ''), ','), 1)]), ''),
    'unknown');
$fnip$;

-- Versi 2 argumen: p_ip opsional (dipakai Edge Function agar IP klien asli yang dihitung)
create or replace function _admin_pin_ok(p_pin text, p_ip text) returns boolean
language plpgsql security definer set search_path = public
as $fn$
declare v_ip text := coalesce(nullif(p_ip, ''), _req_ip()); v_stored text; v_fail int; v_h text;
begin
  select value into v_stored from app_settings where key = 'admin_pin';
  select count(distinct coalesce(pin_hash, id::text)) into v_fail
  from admin_pin_attempts where ip = v_ip and at > now() - interval '15 minutes';
  if v_fail >= 8 then return false; end if;                       -- 8 tebakan BERBEDA / 15 menit
  if v_stored is not null and p_pin is not null and p_pin = v_stored then
    delete from admin_pin_attempts where ip = v_ip;
    return true;
  end if;
  -- hash diberi "garam" PIN asli: PIN basi yang sama berulang => 1 hash; tabel bocor tak membuka tebakan
  v_h := encode(sha256(convert_to(coalesce(p_pin, '') || ':' || coalesce(v_stored, ''), 'UTF8')), 'hex');
  if not exists (select 1 from admin_pin_attempts where ip = v_ip and pin_hash = v_h and at > now() - interval '15 minutes') then
    insert into admin_pin_attempts (ip, pin_hash) values (v_ip, v_h);
  end if;
  delete from admin_pin_attempts where at < now() - interval '2 days';
  return false;
end;
$fn$;

-- Versi 1 argumen dipertahankan (dipanggil fungsi POS hasil patch fix_37/fix_40)
create or replace function _admin_pin_ok(p_pin text) returns boolean
language plpgsql security definer set search_path = public
as $fn$ begin return _admin_pin_ok(p_pin, null); end; $fn$;

-- Untuk Edge Function (service_role saja)
create or replace function admin_verify_pin(p_pin text, p_ip text) returns boolean
language plpgsql security definer set search_path = public
as $fn$ begin return _admin_pin_ok(p_pin, p_ip); end; $fn$;

revoke execute on function _admin_pin_ok(text, text), _admin_pin_ok(text), admin_verify_pin(text, text)
  from public, anon, authenticated;
grant execute on function admin_verify_pin(text, text) to service_role;

-- ============ A2 — Buang < dan > dari field pelanggan (K2, lapis ke-2) ============
create or replace function _strip_angle() returns trigger language plpgsql as $fn$
begin
  if TG_TABLE_NAME = 'customers' then
    NEW.name := regexp_replace(NEW.name, '[<>]', '', 'g');
    NEW.default_address := regexp_replace(coalesce(NEW.default_address, ''), '[<>]', '', 'g');
  elsif TG_TABLE_NAME = 'orders' then
    NEW.note := regexp_replace(coalesce(NEW.note, ''), '[<>]', '', 'g');
    NEW.address := regexp_replace(coalesce(NEW.address, ''), '[<>]', '', 'g');
    NEW.delivery_slot := regexp_replace(coalesce(NEW.delivery_slot, ''), '[<>]', '', 'g');
  end if;
  return NEW;
end; $fn$;

drop trigger if exists trg_strip_angle on customers;
create trigger trg_strip_angle before insert or update on customers for each row execute function _strip_angle();
drop trigger if exists trg_strip_angle on orders;
create trigger trg_strip_angle before insert or update on orders for each row execute function _strip_angle();

-- bersihkan data lama sekali (no-op rewrite memicu trigger)
update customers set name = name;
update orders set note = note;

-- ============ A3 — Kedaluwarsa order pending tanpa invoice (T5) ============
create or replace function _shop_expire_stale(p_cid text) returns void
language plpgsql security definer set search_path = public
as $fn$
begin
  update payments pm set status = 'expired'
  from orders o
  where pm.order_id = o.id and o.customer_id = p_cid and o.status = 'pending'
    and pm.provider = 'wijayapay' and pm.status = 'initiated'
    and coalesce(pm.expires_at, pm.created_at + interval '1 hour') < now();

  update orders o set status = 'cancelled', updated_at = now()
  where o.customer_id = p_cid and o.status = 'pending' and (
    exists (select 1 from payments pm where pm.order_id = o.id and pm.provider = 'wijayapay' and pm.status = 'expired')
    or (not exists (select 1 from payments pm where pm.order_id = o.id and pm.provider = 'wijayapay' and pm.status in ('initiated', 'paid'))
        and o.created_at < now() - interval '1 hour'));
end; $fn$;

revoke execute on function _shop_expire_stale(text) from public, anon, authenticated;

-- shop_my_orders didefinisi ulang (signature & perilaku fix_38 sama; CTE kedaluwarsa -> _shop_expire_stale)
create or replace function shop_my_orders(p_token text) returns json
language plpgsql security definer set search_path = public
as $$
declare v_cid text := _shop_auth(p_token); v_orders json; v_items json; v_pays json;
begin
  if v_cid is null then return json_build_object('ok', false, 'message', 'Sesi tidak valid.'); end if;

  -- kedaluwarsa otomatis (order pending tanpa invoice pun ikut dibatalkan)
  perform _shop_expire_stale(v_cid);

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

-- shop_create_order didefinisi ulang (signature & perilaku fix_38 sama; panggil _shop_expire_stale di awal)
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
  perform _shop_expire_stale(v_cid);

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

-- ============ A4 — Rate limit cs-chat (N3) ============
create table if not exists cs_rate_limit (id bigserial primary key, ip text not null, at timestamptz not null default now());
create index if not exists idx_cs_rate_limit on cs_rate_limit (ip, at desc);
alter table cs_rate_limit enable row level security;
revoke all on cs_rate_limit from anon, authenticated;

create or replace function cs_rate_check(p_ip text, p_limit int default 12, p_window_sec int default 600, p_global int default 600)
returns boolean language plpgsql security definer set search_path = public
as $fn$
declare v_n int; v_g int;
begin
  select count(*) into v_n from cs_rate_limit where ip = p_ip and at > now() - make_interval(secs => p_window_sec);
  select count(*) into v_g from cs_rate_limit where at > now() - interval '1 hour';
  if v_n >= p_limit or v_g >= p_global then return false; end if;   -- p_global = kill-switch biaya per jam
  insert into cs_rate_limit (ip) values (p_ip);
  delete from cs_rate_limit where at < now() - interval '1 day';
  return true;
end; $fn$;

revoke execute on function cs_rate_check(text, int, int, int) from public, anon, authenticated;
grant execute on function cs_rate_check(text, int, int, int) to service_role;

-- ============ A5 — Lockout login per (email, IP) (S3) ============
-- Terkunci jika gagal(email AND ip) >= 8 ATAU gagal(email, semua IP) >= 60 ATAU gagal(ip) >= 30 / 15 menit.
create or replace function shop_login_email(p_email text, p_password text)
returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_ip text := _req_ip();
  v_id text; v_by_email int; v_by_email_all int; v_by_ip int;
begin
  select count(*) filter (where email = v_email and ip = v_ip),
         count(*) filter (where email = v_email),
         count(*) filter (where ip = v_ip)
  into v_by_email, v_by_email_all, v_by_ip
  from shop_login_attempts
  where kind = 'login' and ok = false and at > now() - interval '15 minutes';
  if v_by_email >= 8 or v_by_email_all >= 60 or v_by_ip >= 30 then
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

-- ============ A6 — Kembalikan stok saat order dibatalkan (S4) ============
alter table orders add column if not exists stock_restored boolean not null default false;

create or replace function _shop_restore_order_stock(p_order_id text) returns void
language plpgsql security definer set search_path = public
as $fn$
declare
  v_item record;
  v_conv numeric;
  v_qty_base numeric;
  v_hpp numeric;
  v_stock numeric;
  v_id text;
  v_total_sale numeric;
  v_total_hpp numeric;
  v_profit numeric;
begin
  if (select stock_restored from orders where id = p_order_id) then return; end if;  -- idempoten

  for v_item in
    select oi.product_id, oi.unit_name, oi.qty, oi.price_snapshot
    from order_items oi where oi.order_id = p_order_id
  loop
    select conversion_rate into v_conv from product_units
    where product_id = v_item.product_id and unit_name = v_item.unit_name;
    if v_conv is null then v_conv := 1; end if;
    v_qty_base := v_item.qty * v_conv;

    select hpp_avg into v_hpp from stock_ledger
    where product_id = v_item.product_id order by id desc limit 1;
    v_hpp := coalesce(v_hpp, 0);

    v_id := 'SLS-' || to_char(now(),'YYMMDD') || '-' || floor(random()*9000+1000)::int;
    v_total_sale := v_item.qty * v_item.price_snapshot;
    v_total_hpp := v_qty_base * v_hpp;
    v_profit := v_total_sale - v_total_hpp;

    -- stok masuk kembali (ledger REFUND) + baris sales NEGATIF (koreksi laporan laba, data tidak dihapus)
    perform record_stock_ledger(v_item.product_id, 'REFUND', v_id, v_qty_base, 0, 0);

    insert into sales (id, product_id, unit_name, qty, qty_base, price_snapshot, total_sale, hpp_base_snapshot, total_hpp, gross_profit)
    values (v_id, v_item.product_id, v_item.unit_name, -v_item.qty, -v_qty_base, v_item.price_snapshot, -v_total_sale, v_hpp, -v_total_hpp, -v_profit);
  end loop;

  update orders set stock_restored = true where id = p_order_id;
end;
$fn$;

revoke execute on function _shop_restore_order_stock(text) from public, anon, authenticated;

create or replace function shop_admin_set_status(p_admin_pin text, p_order_id text, p_status text) returns json
language plpgsql security definer set search_path = public
as $fss$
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

  -- A6 (S4): order online yang sudah dipotong stoknya dibatalkan -> stok kembali (idempoten)
  if p_status = 'cancelled' and o.status in ('paid','processing','ready','shipping')
     and coalesce(o.payment_method, '') <> 'cod' then
    perform _shop_restore_order_stock(o.id);
  end if;

  update orders set status = p_status, updated_at = now() where id = o.id;
  return json_build_object('ok', true, 'message', 'Status order ' || o.id || ' -> ' || p_status);
end;
$fss$;

commit;
