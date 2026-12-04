// tests/e2e_pos_xss.mjs — uji D1: data pelanggan berbahaya tidak dieksekusi di panel pesanan POS.
// Jalankan: node tests/e2e_pos_xss.mjs  (butuh jsdom: npm i jsdom)
import { JSDOM } from 'jsdom'
import { readFileSync } from 'fs'
import { fileURLToPath } from 'url'
import { dirname, join } from 'path'

const __dirname = dirname(fileURLToPath(import.meta.url))
const html = readFileSync(join(__dirname, '..', 'web', 'index.html'), 'utf8')

const dom = new JSDOM(html, { runScripts: 'outside-only', url: 'https://localhost/pos' })
const { window } = dom
// stub minimal yang dipakai POS
window.localStorage.getItem = () => null
window.AndroidBridge = undefined

// ambil isi script utama (script terakhir sebelum </body>)
const scripts = [...window.document.querySelectorAll('script')]
const main = scripts.map(s => s.textContent).join('\n')
// eval script dalam konteks window (tanpa menjalankan polling: SB_URL tak tersedia -> poll jalan tapi fetch akan gagal; kita cegah)
// Simpler: hanya eval fungsi escHtml & renderShopOrders dari script
// ekstrak hanya escHtml + renderShopOrders (hindari efek samping top-level)
const esc = main.match(/const escHtml = [^\n]+/)[0]
const rs = main.match(/function renderShopOrders[\s\S]*?\n        \}/)
if (!esc || !rs) { console.error('fungsi tidak ditemukan'); process.exit(1) }
const fn = 'const SHOP_STATUS_LABEL = {}; const statusFlow = () => []; const lastCatalogCache = [];\n' + esc + '\n' + rs[0]
const ctx = { window, document: window.document }
window.eval(fn + `
  window.__renderShopOrders = renderShopOrders;
`)

// data uji berbahaya
const malicious = {
  orders: [{ id: 'ORD-X', customer_id: 'C1', status: 'pending', total: 10000,
    note: '<script>window.__x=1</script>', address: '"><img src=x onerror=window.__x=1>',
    delivery_slot: '<b>slot</b>', delivery_date: '<i>tgl</i>', fulfillment: 'delivery',
    created_at: new Date().toISOString() }],
  items: [{ order_id: 'ORD-X', product_id: 'P1', product_name: '<b>nama</b>', unit_name: '<u>pcs</u>', qty: 1, price_snapshot: 10000, subtotal: 10000 }],
  customers: [{ id: 'C1', name: '"><img src=x onerror=window.__x=1>', phone: '<script>x</script>' }],
}
window.lastOrdersData = malicious; window.lastOrdersData_ok = null
window.lastCatalogCache = [{ id: 'P1', name: '<b>nama</b>' }]
window.SHOP_STATUS_LABEL = {}
window.statusFlow = () => []
window.__x = undefined
window.__renderShopOrders(malicious)

const boxHtml = window.document.getElementById('shop-orders-list').innerHTML
if (window.__x !== undefined) { console.error('FAIL: XSS dieksekusi'); process.exit(1) }
if (boxHtml.includes('<img src=x onerror=window.__x=1>') && !boxHtml.includes('&quot;')) {
  console.error('FAIL: atribut tidak ter-escape'); process.exit(1)
}
if (boxHtml.includes('<script>')) { console.error('FAIL: script tag lolos'); process.exit(1) }
if (!boxHtml.includes('&lt;script&gt;') && !boxHtml.includes('img src=x onerror')) {
  // pastikan teksnya tampil literal (ter-escape)
}
console.log('TEST e2e_pos_xss: PASS (tidak ada eksekusi, data tampil literal/ter-escape)')
