import { createRequire } from "module"; const require = createRequire(import.meta.url);

function clean(s, n = 80) {
  return String(s ?? '').replace(/[\u0000-\u001f\u007f<>{}`]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, n)
}
function safeReply(t) {
  const out = t.replace(/<think>[\s\S]*?<\/think>/gi, '').trim().slice(0, 800)
  const urls = out.match(/https?:\/\/[^\s)]+/gi) ?? []
  if (urls.some((u) => !/^https:\/\/tokobarokahonline\.my\.id(\/|$)/i.test(u))) return null
  if (/\d{10,}/.test(out)) return null
  return out || null
}
const assert = require('assert')
// clean
assert.strictEqual(clean('<b>Halo</b>  dunia\n'), 'b Halo /b dunia')
assert.strictEqual(clean('x'.repeat(200), 10), 'x'.repeat(10))
assert.strictEqual(clean(undefined), '')
// safeReply: think tags dibuang
assert.strictEqual(safeReply('<think>rahasia</think>Halo kak'), 'Halo kak')
// URL asing -> null
assert.strictEqual(safeReply('lihat https://evil.example/x ya'), null)
// URL resmi diterima
assert.strictEqual(safeReply('buka https://tokobarokahonline.my.id/shop'), 'buka https://tokobarokahonline.my.id/shop')
// nomor rekening panjang -> null
assert.strictEqual(safeReply('transfer ke 1234567890123 a.n X'), null)
// kosong -> null
assert.strictEqual(safeReply('   '), null)
console.log('TEST safeReply/clean: PASS')
