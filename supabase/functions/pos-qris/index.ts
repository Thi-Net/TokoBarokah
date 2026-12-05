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

// eslint-disable-next-line @typescript-eslint/no-explicit-any
const pick = (d: any, keys: string[]) => {
  for (const k of keys) if (d && d[k] !== undefined && d[k] !== null && d[k] !== '') return d[k]
  return undefined
}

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

  // 4) Panggil gateway Wijayapay — endpoint & format sama dengan wijayapay-create (terbukti jalan)
  const ref: string = inv.ref
  const total: number = amountOverride > 0 && amountOverride >= Number(inv.total) ? amountOverride : Number(inv.total)
  const sig = createHash('md5').update(MERCHANT + API_KEY + ref).digest('hex')
  const form = new URLSearchParams({
    code_merchant: MERCHANT, api_key: API_KEY, ref_id: ref,
    code_payment: 'QRIS', nominal: String(total), callback_url: CALLBACK,
  })
  let gj: { status?: boolean | string; success?: boolean; data?: Record<string, unknown>; message?: string }
  try {
    const res = await fetch(`${BASE}/transaction/create`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'Accept': 'application/json', 'X-Signature': sig },
      body: form,
      signal: AbortSignal.timeout(15000),
    })
    const text = await res.text()
    try { gj = JSON.parse(text) } catch { gj = null as unknown as typeof gj }
    if (!res.ok || !gj) {
      console.error('pos-qris gateway gagal', res.status, text.slice(0, 500))
      await db.from('pos_qris_invoices').update({ status: 'cancelled' }).eq('id', ref)
      return json(req, { ok: false, message: 'Gateway menolak (HTTP ' + res.status + '). Invoice dibatalkan.' }, 502)
    }
  } catch (e) {
    console.error('gateway error', e)
    await db.from('pos_qris_invoices').update({ status: 'cancelled' }).eq('id', ref)
    return json(req, { ok: false, message: 'Gagal menghubungi gateway. Invoice dibatalkan.' }, 502)
  }
  const d = (gj?.data ?? gj) as Record<string, unknown>
  if (gj?.status === false || (gj as { success?: boolean })?.success === false) {
    console.error('wijayapay menolak', JSON.stringify(gj).slice(0, 500))
    await db.from('pos_qris_invoices').update({ status: 'cancelled' }).eq('id', ref)
    return json(req, { ok: false, message: 'Gateway menolak pembuatan QRIS. Invoice dibatalkan.' }, 502)
  }
  // Biaya admin gateway: selisih total_bayar vs nominal (pola sama dengan /shop: amount_due)
  const dueRaw = Number(pick(d, ['total_bayar', 'total_dibayar', 'total', 'nominal', 'amount']))
  const amountDue = Number.isFinite(dueRaw) && dueRaw >= total ? Math.round(dueRaw) : total
  const qrString = String(pick(d, ['qris_string', 'qr_string', 'qris', 'qr_content']) ?? '') || null
  const qrImage = String(pick(d, ['qr_image', 'qr_url', 'qris_url', 'qr_code_url', 'qr_image_url']) ?? '') || null
  const payUrl = String(pick(d, ['checkout_url', 'payment_url', 'pay_url', 'url', 'link']) ?? '') || null
  if (!qrString && !qrImage && !payUrl) {
    console.error('gateway tidak memberi QR', gj)
    await db.from('pos_qris_invoices').update({ status: 'cancelled' }).eq('id', ref)
    return json(req, { ok: false, message: 'Gateway tidak mengembalikan QR. Invoice dibatalkan.' }, 502)
  }
  await db.from('pos_qris_invoices').update({ qr_string: qrString, qr_image: qrImage, pay_url: payUrl }).eq('id', ref)
  return json(req, { ok: true, ref, total, amountDue: Math.round(amountDue), qrString, qrImage, payUrl })
})
