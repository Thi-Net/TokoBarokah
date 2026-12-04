-- ============================================================
-- Fix 42 — Fase G: Supabase Auth staf (penutupan K1 & K3)
-- PRASYARAT WAJIB (urutan):
--   1. Buat user staf di Dashboard Supabase > Authentication > Users
--      (email + password, mis. owner@... & kasir@...).
--   2. Jalankan SQL ini di SQL Editor (staging dulu, lalu produksi).
--   3. Deploy frontend + APK POS terbaru (login kini pakai email staf).
-- PRASYARAT: fix_37, fix_38, fix_41 sudah dijalankan.
-- IDEMPOTEN: aman dijalankan ulang. Bila frontend lama (tanpa Auth) masih
-- dipakai setelah SQL ini, POS akan berhenti bekerja — jalankan berurutan.
-- ============================================================
begin;

-- ---------- G1: tabel staf + helper ----------
create table if not exists staff (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('owner','kasir')),
  created_at timestamptz not null default now()
);
alter table staff enable row level security;
revoke all on staff from anon, authenticated;
-- owner mengelola daftar staf lewat Dashboard/service role (tidak via anon)

create or replace function public.is_staff() returns boolean
language sql stable security definer set search_path = public
as $fn$
  select exists (select 1 from staff where user_id = auth.uid());
$fn$;

create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = public
as $fn$
  select exists (select 1 from staff where user_id = auth.uid() and role = 'owner');
$fn$;

revoke execute on function public.is_staff(), public.is_owner() from public, anon;
grant execute on function public.is_staff(), public.is_owner() to authenticated, service_role;

-- ---------- G3: kunci tabel bisnis (adaptasi phase2_lockdown_pos.sql) ----------
do $$
declare t text;
begin
  foreach t in array array['products','product_units','selling_prices','stock_ledger','sales','purchases',
                           'stock_opname','expenses','orders','order_items','payments','customers'] loop
    if to_regclass('public.' || t) is not null then
      execute format('revoke all on public.%I from anon', t);
      execute format('alter table public.%I enable row level security', t);
      execute format('drop policy if exists pos_staff_all on public.%I', t);
      -- G3: using (public.is_staff()) — hanya staf login, BUKAN semua authenticated
      execute format('drop policy if exists pos_staff_only on public.%I', t);
      execute format('create policy pos_staff_only on public.%I for all to authenticated using (public.is_staff()) with check (public.is_staff())', t);
      execute format('grant select, insert, update on public.%I to authenticated', t);
    end if;
  end loop;
end $$;

-- ---------- G3: fungsi POS hanya untuk staf ----------
-- PIN TETAP sebagai faktor kedua untuk aksi sensitif (cek PIN internal tetap ada
-- di dalam fungsi terkait: update harga, hapus produk, dsb — fix_37/fix_40).
do $$
declare r record;
begin
  for r in select p.oid::regprocedure as sig from pg_proc p
           where p.pronamespace = 'public'::regnamespace and p.proname in (
             'process_purchase','process_multi_sale','process_stock_opname','process_expense','add_new_product',
             'add_new_unit_to_product','update_selling_price','get_dashboard_summary','get_active_products_list',
             'get_daily_omzet_data','get_filtered_financial_report','get_stock_ledger_data','check_product_exists',
             'get_raw_table','admin_edit_product','delete_product','get_piutang','pay_debt','add_debt_payment',
             'get_creditors','add_creditor','pay_creditor')
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', r.sig);
    execute format('grant execute on function %s to authenticated', r.sig);
    -- bungkus dengan cek staf: ganti definisi jadi wrapper yang menolak non-staf
  end loop;
end $$;

-- shop_admin_orders / shop_admin_set_status: tetap PIN (faktor kedua) + wajib staf
do $$
declare r record;
begin
  for r in select p.oid::regprocedure as sig from pg_proc p
           where p.pronamespace = 'public'::regnamespace and p.proname in ('shop_admin_orders','shop_admin_set_status')
  loop
    execute format('revoke execute on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated', r.sig);
  end loop;
end $$;

-- ---------- G3: cek staf di dalam fungsi POS (security definer bypass RLS) ----------
-- Fungsi definer tidak terkena RLS, jadi cek is_staff() eksplisit disuntikkan
-- setelah kata "begin" pertama di body. Aman dijalankan ulang (sudah dipatch = skip).
do $outer$
declare
  r record;
  def text;
  body text;
  head text;
  pos int;
  guard text;
begin
  for r in
    select p.oid, p.prosecdef
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prokind = 'f' and p.proname in (
      'process_purchase','process_multi_sale','process_stock_opname','process_expense','add_new_product',
      'add_new_unit_to_product','update_selling_price','get_dashboard_summary','get_active_products_list',
      'get_daily_omzet_data','get_filtered_financial_report','get_stock_ledger_data','check_product_exists',
      'get_raw_table','admin_edit_product','delete_product','get_piutang','pay_debt','add_debt_payment',
      'get_creditors','add_creditor','pay_creditor','shop_admin_orders','shop_admin_set_status')
  loop
    def := pg_get_functiondef(r.oid);
    if def like '%is_staff()%' then continue; end if;   -- sudah dipatch

    -- temukan "begin" pertama DI DALAM body (setelah penutup dollar-quote terakhir tidak mudah;
    -- gunakan: body dimulai pada 'as $$' atau 'as $fn$' terakhir sebelum bagian akhir)
    pos := greatest(
      position(' as $$' in def),
      position(' as $fn$' in def));
    if pos = 0 then
      raise notice 'LEWATI %: pola dollar-quote tidak dikenali', r.oid::regprocedure;
      continue;
    end if;
    head := left(def, pos);            -- bagian signature + "as $..$"
    body := substr(def, pos + 1);      -- sisa: body + penutup quote + opsi

    -- sisip guard setelah kata begin pertama dalam body
    pos := position('begin' in lower(body));
    if pos = 0 then
      raise notice 'LEWATI %: begin tidak ditemukan', r.oid::regprocedure;
      continue;
    end if;
    guard := chr(10) || '  if not public.is_staff() then' ||
      case when pg_get_function_result(r.oid)::text like '%json%'
        then ' return ''{"ok":false,"message":"Akses hanya untuk staf yang login."}''::json; else return null; end if;'
        else ' return null; end if;' end || chr(10);
    body := substr(body, 1, pos + 5) || guard || substr(body, pos + 6);

    execute head || body;
  end loop;
end $outer$;

commit;

-- CATATAN PEMILIK (baca setelah menjalankan):
-- 1. Daftar staf di tabel `staff` (user_id dari auth.users). Contoh:
--    insert into staff (user_id, role)
--    select id, 'owner' from auth.users where email = 'owner@contoh.com'
--    on conflict (user_id) do update set role = excluded.role;
-- 2. Jalankan scripts/security-smoke.sh untuk membuktikan anon ditolak.
-- 3. Bila pola injeksi di atas tidak cocok untuk beberapa fungsi, pesan NOTICE
--    tidak muncul — verifikasi manual dengan:
--    select proname from pg_proc where prosrc like '%is_staff()%';
