-- ============================================================
-- Fix 37 — Security hardening (kompatibel dengan /pos yang belum diubah)
-- Jalankan di Supabase SQL Editor SETELAH fix_01..fix_36.
-- Aman dijalankan ulang (idempotent). Baca output paling akhir:
-- bila PIN admin lama lemah, PIN baru dibuat otomatis dan ditampilkan SEKALI.
-- ============================================================
begin;

-- ---------- 0. Kunci tabel internal ----------
create table if not exists app_settings (key text primary key, value text not null);

do $$
declare t text;
begin
  foreach t in array array['app_settings','creditors','debts','debt_payments'] loop
    if to_regclass('public.' || t) is not null then
      execute format('alter table public.%I enable row level security', t);
      execute format('revoke all on public.%I from anon, authenticated', t);
    end if;
  end loop;
end $$;

-- ---------- 1. PIN admin: helper terpusat + lockout ----------
create table if not exists admin_pin_attempts (
  id bigserial primary key,
  ip text not null,
  at timestamptz not null default now()
);
create index if not exists idx_admin_pin_attempts_ip on admin_pin_attempts (ip, at desc);
create index if not exists idx_admin_pin_attempts_at on admin_pin_attempts (at);
alter table admin_pin_attempts enable row level security;
revoke all on admin_pin_attempts from anon, authenticated;

-- IP klien dari header PostgREST. cf-connecting-ip diisi Cloudflare (tidak bisa dipalsukan klien).
create or replace function _req_ip() returns text
language sql stable
as $$
  select coalesce(
    nullif(nullif(current_setting('request.headers', true), '')::json ->> 'cf-connecting-ip', ''),
    nullif(nullif(current_setting('request.headers', true), '')::json ->> 'x-real-ip', ''),
    'unknown');
$$;

create or replace function _admin_pin_ok(p_pin text) returns boolean
language plpgsql security definer set search_path = public
as $$
declare v_ip text := _req_ip(); v_fail int; v_stored text;
begin
  select count(*) into v_fail from admin_pin_attempts where ip = v_ip and at > now() - interval '15 minutes';
  if v_fail >= 8 then return false; end if;           -- terkunci 15 menit
  select value into v_stored from app_settings where key = 'admin_pin';
  if v_stored is not null and p_pin is not null and p_pin = v_stored then
    delete from admin_pin_attempts where ip = v_ip;
    return true;
  end if;
  insert into admin_pin_attempts (ip) values (v_ip);
  delete from admin_pin_attempts where at < now() - interval '2 days';
  return false;
end;
$$;

create or replace function admin_change_pin(p_old text, p_new text) returns json
language plpgsql security definer set search_path = public
as $$
begin
  if not _admin_pin_ok(p_old) then
    return json_build_object('ok', false, 'message', 'PIN lama salah atau terlalu banyak percobaan.');
  end if;
  if p_new is null or p_new !~ '^[0-9]{8,12}$' then
    return json_build_object('ok', false, 'message', 'PIN baru harus 8–12 digit angka.');
  end if;
  if p_new ~ '^(\d)\1+$' or p_new in ('12345678','123456789','1234567890','87654321','0123456789') then
    return json_build_object('ok', false, 'message', 'PIN terlalu mudah ditebak.');
  end if;
  insert into app_settings (key, value) values ('admin_pin', p_new)
  on conflict (key) do update set value = excluded.value;
  return json_build_object('ok', true, 'message', 'PIN admin diperbarui.');
end;
$$;

-- Rotasi paksa bila PIN sekarang lemah / bocor (mis. 1234 yang pernah ada di repo)
create temp table _pin_rotation (pin text) on commit drop;
do $$
declare v_cur text; v_new text;
begin
  select value into v_cur from app_settings where key = 'admin_pin';
  if v_cur is null or v_cur !~ '^[0-9]{8,12}$' or v_cur ~ '^(\d)\1+$' or v_cur in ('12345678','123456789','1234567890') then
    v_new := lpad((floor(random() * 9000000000) + 1000000000)::bigint::text, 10, '0');
    insert into app_settings (key, value) values ('admin_pin', v_new)
    on conflict (key) do update set value = excluded.value;
    insert into _pin_rotation values (v_new);
  end if;
end $$;

-- ---------- 2. Tambal fungsi POS yang sudah ada (tanpa mengubah signature) ----------
-- (a) semua pengecekan PIN -> _admin_pin_ok (lockout terpusat)
-- (b) ID acak 2–4 digit -> 6 digit (kurangi tabrakan primary key)
-- (c) buang fallback PIN bawaan di admin_edit_product
-- (d) fungsi invoker yang memanggil record_stock_ledger -> security definer
do $$
declare r record; def text; newdef text;
begin
  for r in
    select p.oid, p.prosecdef, p.prosrc
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prokind = 'f'
      and p.proname not in ('_admin_pin_ok', 'admin_change_pin')
      and (p.prosrc ~ 'app_settings' or p.prosrc ~ 'floor\(random\(\)' or p.prosrc ~ 'record_stock_ledger')
  loop
    def := pg_get_functiondef(r.oid);
    newdef := def;
    newdef := regexp_replace(newdef,
      'select value into (\w+) from app_settings where key = ''admin_pin'';\s*if \1 is null or p_pin is null or p_pin <> \1 then',
      'if not _admin_pin_ok(p_pin) then', 'g');
    newdef := regexp_replace(newdef,
      'p_pin is distinct from \(select value from app_settings where key=''admin_pin''\)',
      'not _admin_pin_ok(p_pin)', 'g');
    newdef := regexp_replace(newdef,
      'floor\(random\(\)\*(9000\+1000|900\+100|90\+10)\)::int',
      'floor(random()*900000+100000)::int', 'g');
    newdef := replace(newdef, '''251104''', '''CHANGE_ME_BEFORE_USE''');
    if newdef is distinct from def then
      execute newdef;
    end if;
    if not r.prosecdef and r.prosrc ~ 'record_stock_ledger' then
      execute format('alter function %s security definer set search_path = public', r.oid::regprocedure);
    end if;
  end loop;
end $$;

-- ---------- 3. record_stock_ledger: lock per produk + ID tahan tabrakan ----------
-- Logika HPP identik dengan schema.sql; yang ditambah: kunci baris produk
-- (cegah dua transaksi bersamaan membaca saldo yang sama) & ledger_id acak panjang.
create or replace function record_stock_ledger(
  p_product_id text,
  p_ref_type text,
  p_ref_id text,
  p_qty_in numeric,
  p_qty_out numeric,
  p_incoming_unit_hpp numeric default 0
) returns numeric
language plpgsql security definer set search_path = public
as $$
declare
  v_last_balance numeric;
  v_last_hpp numeric;
  v_new_balance numeric;
  v_new_hpp numeric;
begin
  perform 1 from products where id = p_product_id for update;

  select balance, hpp_avg into v_last_balance, v_last_hpp
  from stock_ledger where product_id = p_product_id order by id desc limit 1;

  v_last_balance := coalesce(v_last_balance, 0);
  v_last_hpp := coalesce(v_last_hpp, 0);

  v_new_balance := v_last_balance + p_qty_in - p_qty_out;
  if v_new_balance < 0 then
    raise exception 'Stok tidak cukup untuk %: sisa %, diminta %', p_product_id, v_last_balance, p_qty_out;
  end if;

  if p_qty_in > 0 and p_incoming_unit_hpp > 0 then
    v_new_hpp := p_incoming_unit_hpp;
  elsif v_new_balance = 0 then
    v_new_hpp := 0;
  else
    v_new_hpp := v_last_hpp;
  end if;

  insert into stock_ledger (ledger_id, product_id, ref_type, ref_id, qty_in, qty_out, balance, hpp_avg, inventory_value)
  values (
    'LDG-' || to_char(now(),'YYMMDD') || '-' || substr(md5(random()::text || clock_timestamp()::text), 1, 10),
    p_product_id, p_ref_type, p_ref_id, p_qty_in, p_qty_out,
    v_new_balance, v_new_hpp, v_new_balance * v_new_hpp
  );

  return v_new_hpp;
end;
$$;

-- ---------- 4. delete_product -> nonaktifkan (soft delete), riwayat aman ----------
create or replace function delete_product(p_product_id text) returns json
language plpgsql security definer set search_path = public
as $$
declare v_name text;
begin
  select name into v_name from products where id = p_product_id;
  if not found then
    return json_build_object('status', 'error', 'message', 'Produk tidak ditemukan.');
  end if;
  update products set active = false where id = p_product_id;
  return json_build_object('status', 'success',
    'message', 'Produk "' || v_name || '" dinonaktifkan. Riwayat transaksi & stok tetap tersimpan.');
end;
$$;
grant execute on function delete_product(text) to anon;

-- ---------- 5. Cabut akses fungsi internal dari publik ----------
revoke execute on function record_stock_ledger(text, text, text, numeric, numeric, numeric) from public, anon, authenticated;
revoke execute on function _admin_pin_ok(text) from public, anon, authenticated;
revoke execute on function _req_ip() from public, anon, authenticated;
grant execute on function admin_change_pin(text, text) to anon;

do $$
begin
  if to_regprocedure('_shop_fulfill_order_stock(text,text)') is not null then
    execute 'revoke execute on function _shop_fulfill_order_stock(text,text) from public, anon, authenticated';
  end if;
end $$;

-- ---------- Hasil ----------
select coalesce(
  (select 'PIN ADMIN BARU (catat sekarang, hanya tampil sekali): ' || pin from _pin_rotation limit 1),
  'PIN admin sudah kuat — tidak diubah.') as hasil;

commit;
