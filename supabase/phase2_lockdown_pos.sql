-- ============================================================
-- PHASE 2 — Kunci total akses POS (JANGAN dijalankan sekarang)
-- ============================================================
-- Prasyarat WAJIB: /pos (dan aplikasi Android POS) sudah login memakai
-- Supabase Auth (role "authenticated") dan mengirim access token user.
-- Bila dijalankan sebelum itu, /pos akan berhenti bekerja.
--
-- Tujuan: setelah ini kunci publik (anon) hanya bisa memanggil fungsi toko
-- online (shop_*). Semua tabel bisnis & fungsi POS hanya untuk staf login.
-- Review daftar fungsi di bawah dengan:  select proname from pg_proc where pronamespace='public'::regnamespace;
-- ============================================================
begin;

do $$
declare t text;
begin
  foreach t in array array['products','product_units','selling_prices','stock_ledger','sales','purchases',
                           'stock_opname','expenses','orders','order_items','payments','customers'] loop
    if to_regclass('public.' || t) is not null then
      execute format('revoke all on public.%I from anon', t);
      execute format('alter table public.%I enable row level security', t);
      execute format('drop policy if exists pos_staff_all on public.%I', t);
      execute format('create policy pos_staff_all on public.%I for all to authenticated using (true) with check (true)', t);
      execute format('grant select, insert, update on public.%I to authenticated', t);
    end if;
  end loop;
end $$;

-- Hapus policy lama yang terbuka untuk anon (nama bisa berbeda; cek di Dashboard > Auth > Policies)
-- drop policy if exists "<nama policy lama>" on public.<tabel>;

do $$
declare r record;
begin
  for r in select p.oid::regprocedure as sig from pg_proc p
           where p.pronamespace = 'public'::regnamespace and p.proname in (
             'process_purchase','process_multi_sale','process_stock_opname','process_expense','add_new_product',
             'add_new_unit_to_product','update_selling_price','get_dashboard_summary','get_active_products_list',
             'get_daily_omzet_data','get_filtered_financial_report','get_stock_ledger_data','check_product_exists',
             'get_raw_table','admin_edit_product','delete_product','get_piutang','pay_debt','add_debt_payment',
             'get_creditors','add_creditor','pay_creditor','shop_admin_orders','shop_admin_set_status')
  loop
    execute format('revoke execute on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated', r.sig);
  end loop;
end $$;

commit;
