// Callback dari Wijayapay -> konfirmasi pembayaran (idempoten).
// Deploy dengan --no-verify-jwt (lihat supabase/config.toml).
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { createHash } from 'node:crypto'

const SB_URL = Deno.env.get('SUPABASE_URL')!
const SERVICE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
const MERCHANT = Deno.env.get('WIJAYAPAY_CODE_MERCHANT') ?? ''
const API_KEY = Deno.env.get('WIJAYAPAY_API_KEY') ?? ''
const BASE = (Deno.env.get('WIJAYAPAY_BASE_URL') ?? 'https://gateway.wijayapay.com/api').replace(/\/+$/, '')
const ALLOWED_IPS = (Deno.env.get('WIJAYAPAY_CALLBACK_IPS') ?? '').split(',').map((s) => s.trim()).filter(Boolean)
const VERIFY = (Deno.env.get('WIJAYAPAY_VERIFY_STATUS') ?? 'true') !== 'false'
const PAID = ['paid', 'success', 'settlement', 'completed', 'berhasil', 'sukses']

const db = createClient(SB_URL, SERVICE_KEY, { auth: { persistSession: false } })
const ok = () => new Response(JSON.stringify({ status: true }), { headers: { 'Content-Type': 'application/json' } })
const fail = (status: number, msg: string) =>
  new Response(JSON.stringify({ status: false, message: msg }), { status, headers: { 'Content-Type': 'application/json' } })

function safeEq(a: string, b: string) {
  const enc = new TextEncoder()
  const x = enc.encode(a), y = enc.encode(b)
  if (x.length !== y.length) return false
  let diff = 0
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i]
  return diff === 0
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return fail(405, 'Method not allowed')
  if (!MERCHANT || !API_KEY) return fail(503, 'Not configured')

  if (ALLOWED_IPS.length) {
    const ip = (req.headers.get('cf-connecting-ip') ?? req.headers.get('x-forwarded-for') ?? '').split(',')[0].trim()
    if (!ALLOWED_IPS.includes(ip)) { console.warn('callback dari IP tidak diizinkan:', ip); return fail(403, 'Forbidden') }
  }

  // deno-lint-ignore no-explicit-any
  let payload: any
  try { payload = await req.json() } catch { return fail(400, 'Bad JSON') }
  const d = payload?.data ?? payload
  const refId = String(d?.ref_id ?? payload?.ref_id ?? '')
  if (!refId) return fail(400, 'ref_id kosong')

  // Signature: md5(code_merchant + api_key + ref_id)
  const expected = createHash('md5').update(MERCHANT + API_KEY + refId).digest('hex')
  const got = String(req.headers.get('x-signature') ?? '').toLowerCase()
  if (!got || !safeEq(got, expected)) { console.warn('signature salah untuk', refId); return fail(401, 'Invalid signature') }

  const status = String(payload?.status ?? d?.status ?? '').toLowerCase()
  if (!PAID.includes(status)) { console.log('callback non-paid diabaikan', refId, status); return ok() }

  // Verifikasi silang ke API status (lapis kedua)
  let verified = false
  if (VERIFY) {
    try {
      const qs = new URLSearchParams({ code_merchant: MERCHANT, api_key: API_KEY, ref_id: refId })
      const res = await fetch(`${BASE}/get-status?${qs}`, {
        headers: { 'Accept': 'application/json', 'X-Signature': expected }, signal: AbortSignal.timeout(8000),
      })
      const j = await res.json().catch(() => null)
      const st = String(j?.data?.status ?? j?.status ?? '').toLowerCase()
      if (PAID.includes(st)) verified = true
      else if (st && st !== 'true' && st !== 'false') {
        console.warn('get-status menolak', refId, st)
        return fail(409, 'Status belum paid di gateway')
      } else console.warn('get-status tidak mengembalikan status yang dikenali', refId)
    } catch (e) {
      console.error('get-status error', e)
      return fail(502, 'Verifikasi gagal, coba lagi') // gateway akan retry
    }
  }

  const rawAmount = Number(d?.total_dibayar ?? d?.total_bayar ?? d?.amount ?? d?.nominal ?? d?.total)
  const paid = Number.isFinite(rawAmount) && rawAmount > 0 ? rawAmount : null
  const trx = d?.trx_reference ?? d?.trx_id ?? null

  // Invoice QRIS kasir (POS) vs order toko online: beda alur konfirmasi
  if (refId.startsWith('POS-')) {
    const { data: posRes, error: posErr } = await db.rpc('pos_confirm_gateway_payment', {
      p_ref_id: refId, p_paid_amount: paid, p_trx: trx ? String(trx) : null, p_verified: verified,
    })
    if (posErr) { console.error('pos confirm error', posErr); return fail(500, 'Gagal memproses') }
    if (posRes && posRes.ok === false) console.warn('pos confirm ditolak', refId, posRes.message)
    return ok()
  }

  const { data, error } = await db.rpc('shop_confirm_gateway_payment', {
    p_ref_id: refId, p_paid_amount: paid, p_trx: trx ? String(trx) : null, p_verified: verified,
  })
  if (error) { console.error('confirm error', error); return fail(500, 'Gagal memproses') }
  if (data && data.ok === false) console.warn('confirm ditolak', refId, data.message)
  return ok()
})
