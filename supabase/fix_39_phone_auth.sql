-- fix_39_phone_auth.sql
-- Registrasi & login: nomor HP WAJIB, email opsional; login pakai email ATAU nomor HP.
-- Plus gate server-side: order tidak bisa dibuat sebelum nomor HP diisi.

-- ---------- 0. Bersihkan signature lama agar tidak ambigu ----------
drop function if exists shop_register_email(text, text, text);

-- ---------- 1. Register: nomor HP wajib, email opsional ----------
create or replace function shop_register_email(p_email text, p_phone text, p_password text, p_name text default '')
returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_phone text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  v_name text := left(btrim(coalesce(p_name, '')), 80);
  v_ip text := _req_ip();
  v_id text; v_hash text; v_n int;
begin
  if v_phone like '0%' then v_phone := '62' || substr(v_phone, 2);
  elsif v_phone like '8%' then v_phone := '62' || v_phone; end if;
  if v_phone !~ '^62[0-9]{8,13}$' then
    return json_build_object('ok', false, 'message', 'Nomor HP wajib diisi dan harus valid (contoh: 08123456789).');
  end if;
  if v_email <> '' then
    if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' or length(v_email) > 120 then
      return json_build_object('ok', false, 'message', 'Format email tidak valid.');
    end if;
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
  insert into shop_login_attempts (kind, email, ip, ok) values ('register', coalesce(nullif(v_email,''), v_phone), v_ip, false);

  select id, pass_hash into v_id, v_hash from customers
  where phone = v_phone or (v_email <> '' and lower(email) = v_email)
  limit 1;
  if v_id is not null and v_hash is not null then
    return json_build_object('ok', false, 'message', 'Nomor HP atau email sudah terdaftar. Silakan masuk.');
  end if;
  if v_id is null then
    loop
      v_id := 'CUS-' || to_char(now() at time zone 'Asia/Jakarta', 'YYMMDD') || '-' ||
              lpad((floor(random() * 900000) + 100000)::bigint::text, 6, '0');
      exit when not exists (select 1 from customers where id = v_id);
    end loop;
    insert into customers (id, phone, name, email) values (v_id, v_phone, v_name, nullif(v_email, ''));
  else
    -- akun lama tanpa nomor (EMAIL-xxx): isi nomor & emailnya
    update customers set phone = v_phone, email = coalesce(nullif(v_email, ''), email) where id = v_id;
  end if;
  update customers
  set pass_hash = crypt(p_password, gen_salt('bf', 10)), pass_salt = null,
      name = case when v_name <> '' then v_name else name end
  where id = v_id;
  return json_build_object('ok', true, 'customerId', v_id,
    'name', (select name from customers where id = v_id),
    'email', coalesce((select email from customers where id = v_id), ''),
    'phone', (select phone from customers where id = v_id),
    'token', _shop_new_session(v_id));
end;
$$;

-- ---------- 2. Login: email ATAU nomor HP ----------
create or replace function shop_login_email(p_email text, p_password text)
returns json
language plpgsql security definer set search_path = public, extensions
as $$
declare
  v_ident text := lower(btrim(coalesce(p_email, '')));
  v_phone text;
  v_ip text := _req_ip();
  v_id text; v_by_ident int; v_by_ip int;
begin
  if v_ident = '' then
    return json_build_object('ok', false, 'message', 'Email atau nomor HP wajib diisi.');
  end if;
  if position('@' in v_ident) = 0 then
    v_phone := regexp_replace(v_ident, '[^0-9]', '', 'g');
    if v_phone like '0%' then v_phone := '62' || substr(v_phone, 2);
    elsif v_phone like '8%' then v_phone := '62' || v_phone; end if;
  end if;

  select count(*) filter (where email = v_ident),
         count(*) filter (where ip = v_ip)
  into v_by_ident, v_by_ip
  from shop_login_attempts
  where kind = 'login' and ok = false and at > now() - interval '15 minutes';
  if v_by_ident >= 8 or v_by_ip >= 30 then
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
$$;

-- ---------- 3. Profil: status nomor HP ----------
create or replace function shop_get_profile(p_token text) returns json
language plpgsql security definer set search_path = public
as $$
declare v_cid text := _shop_auth(p_token); c record; v_n int; v_sum numeric;
begin
  if v_cid is null then return json_build_object('ok', false, 'message', 'Sesi tidak valid.'); end if;
  select id, name, email, phone, contact_phone, default_address, created_at into c from customers where id = v_cid;
  select count(*), coalesce(sum(total) filter (where status in ('paid','processing','ready','shipping','completed')), 0)
  into v_n, v_sum from orders where customer_id = v_cid and status <> 'cancelled';
  return json_build_object('ok', true,
    'profile', json_build_object('id', c.id, 'name', c.name, 'email', coalesce(c.email, ''),
      'loginPhone', case when c.phone like 'EMAIL-%' then '' else coalesce(c.phone, '') end,
      'contactPhone', coalesce(c.contact_phone, ''),
      'defaultAddress', coalesce(c.default_address, ''),
      'phoneStatus', case when (c.phone like 'EMAIL-%' or coalesce(c.phone, '') = '') and coalesce(c.contact_phone, '') = ''
                          then 'missing' else 'ok' end,
      'createdAt', c.created_at),
    'stats', json_build_object('orders', v_n, 'spent', v_sum));
end;
$$;

-- ---------- 4. Helper: apakah customer punya nomor HP ----------
create or replace function shop_require_phone(p_token text) returns boolean
language plpgsql security definer set search_path = public
as $$
declare v_cid text := _shop_auth(p_token); v_phone text; v_contact text;
begin
  if v_cid is null then return false; end if;
  select phone, contact_phone into v_phone, v_contact from customers where id = v_cid;
  return not ((coalesce(v_phone, '') like 'EMAIL-%' or coalesce(v_phone, '') = '') and coalesce(v_contact, '') = '');
end;
$$;

-- ---------- 5. shop_create_order: guard nomor HP + delegasi ke implementasi lama ----------
create or replace function shop_create_order(p_token text, p_items json, p_note text default '', p_name text default '',
  p_fulfillment text default 'pickup', p_address text default '',
  p_lat double precision default null, p_lng double precision default null,
  p_delivery_date date default null, p_delivery_slot text default '')
returns json
language plpgsql security definer set search_path = public
as $$
begin
  if not shop_require_phone(p_token) then
    return json_build_object('ok', false, 'code', 'NO_PHONE',
      'message', 'Lengkapi nomor HP di menu Profil dulu, lalu lanjutkan pesanan.');
  end if;
  return _shop_create_order_impl(p_token, p_items, p_note, p_name, p_fulfillment, p_address, p_lat, p_lng, p_delivery_date, p_delivery_slot);
end;
$$;

-- ---------- 6. Implementasi asli (dari fix_38, hanya nama fungsi diubah) ----------
create or replace function _shop_create_order_impl(p_token text, p_items json, p_note text default '', p_name text default '',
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

-- ---------- 7. Grants ----------
grant execute on function
  shop_register_email(text, text, text, text),
  shop_login_email(text, text),
  shop_get_profile(text),
  shop_create_order(text, json, text, text, text, text, double precision, double precision, date, text)
to anon, authenticated;
revoke execute on function _shop_create_order_impl(text, json, text, text, text, text, double precision, double precision, date, text) from anon, authenticated;

-- ---------- 8. resume payment: kirim orderTotal untuk rincian biaya admin QRIS ----------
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
      'amount', coalesce(pm.amount_due, pm.amount), 'orderTotal', o.total,
      'payUrl', pm.pay_url, 'qrImage', pm.qr_image,
      'qrString', pm.qr_string, 'expiresAt', pm.expires_at);
  end if;
  return json_build_object('ok', true, 'needCreate', true, 'amount', o.total);
end;
$$;
