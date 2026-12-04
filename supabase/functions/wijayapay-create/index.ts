// Membuat invoice pembayaran Wijayapay (QRIS) untuk sebuah order.
// Auth: token sesi pelanggan (divalidasi lewat _shop_auth). Total diambil dari DB, bukan dari klien.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { createHash } from 'node:crypto'

const SB_URL = Deno.env.get('SUPABASE_URL')!
const SERVICE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
const MERCHANT = Deno.env.get('WIJAYAPAY_CODE_MERCHANT') ?? ''
const API_KEY = Deno.env.get('WIJAYAPAY_API_KEY') ?? ''
const BASE = (Deno.env.get('WIJAYAPAY_BASE_URL') ?? 'https://gateway.wijayapay.com/api').replace(/\/+$/, '')
const CALLBACK = Deno.env.get('WIJAYAPAY_CALLBACK_URL') ?? `${SB_URL}/functions/v1/wijayapay-webhook`
const ORIGINS = (Deno.env.get('ALLOWED_ORIGINS') ?? 'https://tokobarokahonline.my.id,https://tokobarokah-two.vercel.app,https://tokobarokah.vercel.app')
  .split(',').map((s) => s.trim()).filter(Boolean)
const METHODS = (Deno.env.get('WIJAYAPAY_ALLOWED_METHODS') ?? 'QRIS').split(',').map((s) => s.trim().toUpperCase())
const EXPIRE_MIN = Number(Deno.env.get('WIJAYAPAY_EXPIRE_MINUTES') ?? 60)

const db = createClient(SB_URL, SERVICE_KEY, { auth: { persistSession: false } })

function cors(req: Request) {
  const o = req.headers.get('origin') ?? ''
  return {
    'Access-Control-Allow-Origin': ORIGINS.includes(o) ? o : ORIGINS[0],
    'Access-Control-Allow-Headers': 'content-type, authorization, apikey, x-client-info',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Vary': 'Origin',
  }
}
const json = (req: Request, body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors(req), 'Content-Type': 'application/json' } })

// eslint-disable-next-line @typescript-eslint/no-explicit-any
const pick = (d: any, keys: string[]) => {
  for (const k of keys) if (d && d[k] !== undefined && d[k] !== null && d[k] !== '') return d[k]
  return undefined
}

function parseExpiry(v: unknown): Date | null {
  if (!v) return null
  const s = String(v).trim()
  if (/^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}(:\d{2})?$/.test(s)) {
    const d = new Date(s.replace(' ', 'T') + '+07:00') // API Wijayapay memakai WIB
    return isNaN(d.getTime()) ? null : d
  }
  const d = new Date(s)
  return isNaN(d.getTime()) ? null : d
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors(req) })
  if (req.method !== 'POST') return json(req, { ok: false, message: 'Method not allowed' }, 405)
  if (!MERCHANT || !API_KEY) {
    console.error('WIJAYAPAY_CODE_MERCHANT / WIJAYAPAY_API_KEY belum diset')
    return json(req, { ok: false, message: 'Pembayaran online belum dikonfigurasi.' }, 503)
  }

  let body: { token?: string; orderId?: string; method?: string }
  try { body = await req.json() } catch { return json(req, { ok: false, message: 'Body tidak valid.' }, 400) }
  const token = String(body.token ?? '')
  const orderId = String(body.orderId ?? '')
  const method = String(body.method ?? 'QRIS').toUpperCase()
  if (!token || !orderId) return json(req, { ok: false, message: 'Data tidak lengkap.' }, 400)
  if (!METHODS.includes(method)) return json(req, { ok: false, message: 'Metode pembayaran tidak tersedia.' }, 400)

  // 1) Auth pelanggan
  const { data: cid } = await db.rpc('_shop_auth', { p_token: token })
  if (!cid) return json(req, { ok: false, message: 'Sesi tidak valid. Login ulang.' }, 401)

  // 2) Order milik pelanggan & masih pending
  const { data: order } = await db.from('orders').select('id,total,status,customer_id').eq('id', orderId).maybeSingle()
  if (!order || order.customer_id !== cid) return json(req, { ok: false, message: 'Order tidak ditemukan.' }, 404)
  if (order.status !== 'pending') return json(req, { ok: false, message: 'Order ini sudah tidak menunggu pembayaran.' }, 409)
  const nominal = Math.round(Number(order.total))
  if (!(nominal >= 1000)) return json(req, { ok: false, message: 'Nominal order tidak valid.' }, 400)

  const view = (p: Record<string, unknown>) => ({
    ok: true, paymentId: p.id, method: p.method, amount: p.amount_due ?? p.amount,
    payUrl: p.pay_url || null, qrImage: p.qr_image || null, qrString: p.qr_string || null, expiresAt: p.expires_at || null,
  })

  // 3) Idempoten: pakai invoice yang masih berlaku
  const { data: existing } = await db.from('payments').select('*')
    .eq('order_id', orderId).eq('provider', 'wijayapay').order('created_at', { ascending: false }).limit(1).maybeSingle()
  if (existing) {
    if (existing.status === 'paid') return json(req, { ok: false, message: 'Pembayaran sudah diterima.' }, 409)
    const exp = existing.expires_at ? new Date(existing.expires_at).getTime() : new Date(existing.created_at).getTime() + 3600_000
    if (existing.status === 'initiated' && exp > Date.now()) return json(req, view(existing))
    return json(req, { ok: false, message: 'Waktu pembayaran habis. Silakan buat pesanan baru.' }, 410)
  }

  // 4) Buat transaksi di Wijayapay (ref_id = id order, idempoten di sisi gateway)
  const signature = createHash('md5').update(MERCHANT + API_KEY + orderId).digest('hex')
  const form = new URLSearchParams({
    code_merchant: MERCHANT, api_key: API_KEY, ref_id: orderId,
    code_payment: method, nominal: String(nominal), callback_url: CALLBACK,
  })
  let gw: any
  try {
    const res = await fetch(`${BASE}/transaction/create`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'Accept': 'application/json', 'X-Signature': signature },
      body: form,
      signal: AbortSignal.timeout(15000),
    })
    const text = await res.text()
    try { gw = JSON.parse(text) } catch { gw = null }
    if (!res.ok || !gw) {
      console.error('wijayapay create gagal', res.status, text.slice(0, 500))
      return json(req, { ok: false, message: 'Gateway pembayaran sedang bermasalah. Coba lagi sebentar.' }, 502)
    }
  } catch (e) {
    console.error('wijayapay create error', e)
    return json(req, { ok: false, message: 'Tidak dapat menghubungi gateway pembayaran.' }, 502)
  }

  const d = gw.data ?? gw
  if (gw.status === false || gw.success === false) {
    console.error('wijayapay menolak', JSON.stringify(gw).slice(0, 500))
    return json(req, { ok: false, message: 'Gateway menolak pembuatan pembayaran.' }, 502)
  }
  const qrString = pick(d, ['qris_string', 'qr_string', 'qris', 'qr_content'])
  const qrImage = pick(d, ['qr_image', 'qr_url', 'qris_url', 'qr_code_url'])
  const payUrl = pick(d, ['checkout_url', 'payment_url', 'pay_url', 'url', 'link'])
  if (!qrString && !qrImage && !payUrl) {
    console.error('respons wijayapay tidak dikenali', JSON.stringify(gw).slice(0, 800))
    return json(req, { ok: false, message: 'Respons gateway tidak dikenali. Hubungi admin toko.' }, 502)
  }
  const due = Number(pick(d, ['total_bayar', 'total_dibayar', 'total', 'nominal', 'amount']))
  const amountDue = Number.isFinite(due) && due >= nominal ? Math.round(due) : nominal
  const expires = parseExpiry(pick(d, ['expired_at', 'expired', 'expire_at'])) ?? new Date(Date.now() + EXPIRE_MIN * 60_000)
  const trx = pick(d, ['trx_reference', 'trx_id', 'reference', 'transaction_id'])

  const paymentId = `PAY-${Date.now().toString(36).toUpperCase()}-${crypto.randomUUID().slice(0, 6).toUpperCase()}`
  const row = {
    id: paymentId, order_id: orderId, provider: 'wijayapay', method: method.toLowerCase(),
    amount: nominal, amount_due: amountDue, status: 'initiated',
    gateway_ref: orderId, gateway_trx: trx ? String(trx) : null,
    qr_string: qrString ? String(qrString) : null, qr_image: qrImage ? String(qrImage) : null,
    pay_url: payUrl ? String(payUrl) : null, expires_at: expires.toISOString(),
  }
  const { error } = await db.from('payments').insert(row)
  if (error) {
    // balapan: request lain sudah menyimpan invoice yang sama
    const { data: again } = await db.from('payments').select('*').eq('gateway_ref', orderId).maybeSingle()
    if (again) return json(req, view(again))
    console.error('simpan payment gagal', error)
    return json(req, { ok: false, message: 'Gagal menyimpan pembayaran.' }, 500)
  }
  return json(req, view(row))
})
