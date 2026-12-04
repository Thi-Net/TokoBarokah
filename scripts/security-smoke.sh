#!/usr/bin/env bash
# scripts/security-smoke.sh — cek postur keamanan dengan KUNCI ANON saja.
# Semua aksi hanya-baca/berbahaya-untuk-penyerang: HARUS ditolak (401/403/permission denied).
# Pakai: SB=https://... KEY=<kunci anon> bash scripts/security-smoke.sh
set -u
SB="${SB:?set SB=https://<ref>.supabase.co}"
KEY="${KEY:?set KEY=<kunci anon/publishable>}"
FAIL=0

check() { # name, expected_reject(1) / expected_ok(0)
  local name="$1" expect="$2" out code
  shift 2
  out=$(curl -s -w "\n%{http_code}" "$@")
  code=$(echo "$out" | tail -1)
  if [ "$expect" = "reject" ]; then
    case "$code" in 401|403|404) echo "PASS  ($code) $name";; *) echo "FAIL  $name -> HTTP $code (BOCOR)"; FAIL=1;; esac
  else
    case "$code" in 200) echo "PASS  $name";; *) echo "FAIL  $name -> HTTP $code (harusnya 200)"; FAIL=1;; esac
  fi
}

check "rpc/update_selling_price (anon)" reject -X POST "$SB/rest/v1/rpc/update_selling_price" -H "apikey: $KEY" -H "Content-Type: application/json" -d '{"p_product_id":"ZZZ-SMOKE","p_unit_name":"pcs","p_new_price":1}'
check "tabel selling_prices" reject "$SB/rest/v1/selling_prices?select=*&limit=1" -H "apikey: $KEY"
check "tabel stock_ledger" reject "$SB/rest/v1/stock_ledger?select=*&limit=1" -H "apikey: $KEY"
check "rpc/get_raw_table" reject -X POST "$SB/rest/v1/rpc/get_raw_table" -H "apikey: $KEY" -H "Content-Type: application/json" -d '{"p_table":"SALES"}'
check "rpc/shop_pay_demo (sudah dihapus)" reject -X POST "$SB/rest/v1/rpc/shop_pay_demo" -H "apikey: $KEY" -H "Content-Type: application/json" -d '{}'
check "app_settings" reject "$SB/rest/v1/app_settings?select=*" -H "apikey: $KEY"
check "customers.pass_hash" reject "$SB/rest/v1/customers?select=pass_hash&limit=1" -H "apikey: $KEY"
# fungsi publik HARUS tetap hidup
code=$(curl -s -o /tmp/smoke_cat.json -w "%{http_code}" "$SB/rest/v1/rpc/shop_catalog" -H "apikey: $KEY" -H "Content-Type: application/json" -d '{}')
if [ "$code" = "200" ]; then echo "PASS  rpc/shop_catalog (publik)"; else echo "FAIL  rpc/shop_catalog -> HTTP $code"; FAIL=1; fi

if [ "$FAIL" = "0" ]; then echo "SMOKE: ALL PASS"; else echo "SMOKE: ADA KEBOCORAN"; exit 1; fi
