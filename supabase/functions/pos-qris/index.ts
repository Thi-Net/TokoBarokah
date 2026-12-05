// Edge Function: pos-qris — buat invoice QRIS untuk transaksi kasir (POS).
// Auth: token staf Supabase (Authorization: Bearer <access_token>) + cek tabel staff via RPC is_staff().
// Body: { pin, items: [{productId, unitName, qty}], note? }
// Alur: validasi+total via RPC pos_qris_create -> panggil API Wijayapay (ref POS-...) ->
// simpan qr_string/qr_image/pay_url ke pos_qris_invoices -> kembalikan QR ke kasir.
import { createClient, type Json } from 'https://esm.sh/@supabase/supabase-js@2'
import { createHash } from 'node:crypto'

const SB_URL = Deno.env.get('SUPABASE_URL')!
const SERVICE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
const MERCHANT = Deno.env.get('WIJAYAPAY_CODE_MERCHANT') ?? ''
const API_KEY = Deno.env.get('WIJAYAPAY_API_KEY') ?? ''
const BASE = (Deno.env.get('WIJAYAPAY_BASE_URL') ?? 'https://gateway.wijayapay.com/api').replace(/\/+$/, '')
const CALLBACK = Deno.env.get('WIJAYAPAY_CALLBACK_URL') ?? `${SB_URL}/functions/v1/wijayapay-webhook`
const ORIGINS = (Deno.env.get('ALLOWED_ORIGINS') ?? 'https://tokobarokahonline.my.id,https://tokobarokah-two.vercel.app,https://tokobarokah.vercel.app')
  .split(',').map((s) => s.trim()).filter(Boolean)
const EXPIRE_MIN = Number(Deno.env.get('WIJAYAPAY_EXPIRE_MINUTES') ?? 60)

const db = createClient(SB_URL, SERVICE_KEY, { auth: { persistSession: false } })
// Klien atas nama staf: JWT staf dikirim sebagai header global sehingga auth.uid() & RLS aktif
function userDb(token: string) {
  return createClient(SB_URL, Deno.env.get('SUPABASE_ANON_KEY')!, {
    auth: { persistSession: false },
    global: { headers: { Authorization: "Bearer " + token } },
  })
}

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

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors(req) })
  if (req.method !== 'POST') return json(req, { ok: false, message: 'Method not allowed' }, 405)
  if (!MERCHANT || !API_KEY) {
    console.error('WIJAYAPAY_CODE_MERCHANT / WIJAYAPAY_API_KEY belum diset')
    return json(req, { ok: false, message: 'Pembayaran online belum dikonfigurasi.' }, 503)
  }

  // 1) Auth staf (token Supabase Auth)
  const auth = req.headers.get('authorization') ?? ''
  const token = auth.startsWith('Bearer ') ? auth.slice(7).trim() : ''
  if (!token) return json(req, { ok: false, message: 'Login staf diperlukan.' }, 401)
  const { data: userData, error: userErr } = await db.auth.getUser(token)
  if (userErr || !userData?.user) return json(req, { ok: false, message: 'Sesi tidak valid. Login ulang.' }, 401)
  // Cek staf langsung dari tabel staff (auth.uid() tidak ada di konteks service-role)
  const { data: staffRow, error: staffErr } = await db
    .from('staff')
    .select('user_id')
    .eq('user_id', userData.user.id)
    .maybeSingle()
  if (staffErr) { console.error('staff check error', staffErr); return json(req, { ok: false, message: 'Gagal memeriksa staf.' }, 500) }
  if (!staffRow) return json(req, { ok: false, message: 'Akses hanya untuk staf terdaftar.' }, 403)

  // 2) Body
  let body: { pin?: string; items?: unknown; note?: string; amount?: number }
  try { body = await req.json() } catch { return json(req, { ok: false, message: 'Body tidak valid.' }, 400) }
  const pin = String(body.pin ?? '')
  const items = body.items
  const note = String(body.note ?? '')
  const amountOverride = Number(body.amount ?? 0)
  if (!pin || !Array.isArray(items) || items.length === 0) {
    return json(req, { ok: false, message: 'Data tidak lengkap (PIN & item wajib).' }, 400)
  }

  // 3) Buat invoice (validasi stok/harga + PIN, di server)
  const { data: inv, error: invErr } = await userDb(token).rpc('pos_qris_create', {
    p_pin: pin, p_items: items as unknown as Json, p_note: note || null,
  })
  if (invErr || !inv?.ok) {
    return json(req, { ok: false, message: (inv as { message?: string })?.message ?? invErr?.message ?? 'Gagal membuat invoice.' }, 400)
  }

  // 4) Panggil gateway Wijayapay
  const ref: string = inv.ref
  const total: number = amountOverride > 0 && amountOverride >= Number(inv.total) ? amountOverride : Number(inv.total)
  const sig = createHash('md5').update(MERCHANT + API_KEY + ref).digest('hex')
  const payload = {
    code_merchant: MERCHANT,
    api_key: API_KEY,
    ref_id: ref,
    amount: total,
    expired: new Date(Date.now() + EXPIRE_MIN * 60000)
      .toLocaleString('sv-SE', { timeZone: 'Asia/Jakarta' }).replace('T', ' '),
    callback_url: CALLBACK,
    payment_method: 'QRIS',
    description: 'Pembayaran kasir Toko Barokah' + (note ? ` (${note})` : ''),
  }
  let gj: { status?: boolean | string; qr_string?: string; qr_image?: string; qr_url?: string; pay_url?: string; data?: Record<string, unknown>; message?: string }
  try {
    const res = await fetch(`${BASE}/create-transaction`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Signature': sig, 'Accept': 'application/json' },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(15000),
    })
    gj = await res.json().catch(() => null)
    if (!res.ok) {
      console.error('gateway HTTP', res.status, gj)
      await db.from('pos_qris_invoices').update({ status: 'cancelled' }).eq('id', ref)
      return json(req, { ok: false, message: 'Gateway menolak (HTTP ' + res.status + '). Invoice dibatalkan.' }, 502)
    }
  } catch (e) {
    console.error('gateway error', e)
    await db.from('pos_qris_invoices').update({ status: 'cancelled' }).eq('id', ref)
    return json(req, { ok: false, message: 'Gagal menghubungi gateway. Invoice dibatalkan.' }, 502)
  }
  const d = (gj?.data ?? gj) as Record<string, unknown>
  const qrString = String(d?.qr_string ?? d?.qris_string ?? d?.qr_content ?? '') || null
  const qrImage = String(d?.qr_image ?? d?.qr_image_url ?? d?.qr_url ?? '') || null
  const payUrl = String(d?.pay_url ?? d?.payment_url ?? '') || null
  if (!qrString && !qrImage && !payUrl) {
    console.error('gateway tidak memberi QR', gj)
    await db.from('pos_qris_invoices').update({ status: 'cancelled' }).eq('id', ref)
    return json(req, { ok: false, message: 'Gateway tidak mengembalikan QR. Invoice dibatalkan.' }, 502)
  }
  await db.from('pos_qris_invoices').update({ qr_string: qrString, qr_image: qrImage, pay_url: payUrl }).eq('id', ref)
  return json(req, { ok: true, ref, total, qrString, qrImage, payUrl })
})
