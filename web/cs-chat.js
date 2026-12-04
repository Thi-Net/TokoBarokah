// ============================================================
// CS Chat widget — dipakai di landing.html dan /shop (index.html)
// Pola JS lama (tanpa ?? / ?.), aman WebView lama.
// ============================================================
var CS_ENDPOINT = 'https://zosdcuiulgpjevgbyquw.supabase.co/functions/v1/cs-chat';
var CS_OPEN = false;
var CS_BUSY = false;
var CS_HISTORY = []; // {role:'user'|'assistant', content}
try { CS_HISTORY = JSON.parse(localStorage.getItem('cs_chat_history') || '[]') || []; } catch (e) { CS_HISTORY = []; }
if (CS_HISTORY.length > 30) CS_HISTORY = CS_HISTORY.slice(-30);

function csEscape(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/\*\*([^*]+)\*\*/g, '<b>$1</b>')
    .replace(/\n/g, '<br>');
}

function csShellHtml() {
  return '' +
  '<div class="fixed inset-0 z-[70] hidden items-end sm:items-center justify-center bg-slate-900/55 backdrop-blur-sm p-0 sm:p-4" id="cs-ov">' +
    '<div class="bg-white w-full sm:max-w-md rounded-t-3xl sm:rounded-3xl shadow-2xl flex flex-col" style="max-height:88vh">' +
      '<div class="flex items-center justify-between px-5 py-4 border-b border-slate-100">' +
        '<div class="flex items-center gap-3">' +
          '<span class="w-10 h-10 rounded-full bg-emerald-600 text-white grid place-items-center"><i class="fa-solid fa-headset"></i></span>' +
          '<div><h3 class="font-bold text-slate-800 leading-tight">Customer Service</h3>' +
          '<p class="text-xs text-slate-400">Toko Barokah · biasanya balas cepat</p></div>' +
        '</div>' +
        '<button id="cs-close" class="w-9 h-9 rounded-full bg-slate-100 hover:bg-slate-200 text-slate-500" aria-label="Tutup chat"><i class="fa-solid fa-xmark"></i></button>' +
      '</div>' +
      '<div id="cs-body" class="flex-1 overflow-y-auto px-4 py-3 space-y-2.5 text-sm" style="min-height:16rem"></div>' +
      '<div class="px-3 pb-2 pt-1 flex flex-wrap gap-1.5 border-t border-slate-100" id="cs-chips"></div>' +
      '<div class="p-3 border-t border-slate-100 flex items-center gap-2">' +
        '<input id="cs-input" type="text" class="flex-1 border border-slate-300 focus:border-emerald-500 rounded-full px-4 py-2.5 text-sm text-slate-800 bg-white outline-none" style="color:#1e293b;background:#fff" placeholder="Tulis pertanyaan…" maxlength="500" autocomplete="off">' +
        '<button id="cs-send" class="w-10 h-10 shrink-0 rounded-full bg-emerald-600 hover:bg-emerald-700 text-white grid place-items-center disabled:opacity-50" aria-label="Kirim"><i class="fa-solid fa-paper-plane text-sm"></i></button>' +
      '</div>' +
    '</div>' +
  '</div>';
}

function csBubble(role, text, source) {
  var wrap = document.createElement('div');
  var mine = role === 'user';
  wrap.className = 'flex ' + (mine ? 'justify-end' : 'justify-start');
  var inner = document.createElement('div');
  inner.className = 'max-w-[85%] rounded-2xl px-3.5 py-2.5 leading-snug break-words ' +
    (mine ? 'bg-emerald-600 text-white rounded-br-md' : 'bg-slate-100 text-slate-800 rounded-bl-md');
  inner.innerHTML = csEscape(text) +
    (!mine && source ? '<div class="mt-1 text-[10px] text-slate-400">' + (source === 'llm' ? '' : 'jawaban otomatis') + '</div>' : '');
  wrap.appendChild(inner);
  return wrap;
}

function csTyping() {
  var wrap = document.createElement('div');
  wrap.id = 'cs-typing';
  wrap.className = 'flex justify-start';
  wrap.innerHTML = '<div class="bg-slate-100 rounded-2xl rounded-bl-md px-4 py-3 text-slate-400 text-sm"><i class="fa-solid fa-circle-notch fa-spin mr-1"></i>mengetik…</div>';
  return wrap;
}

function csRenderChips() {
  var box = document.getElementById('cs-chips');
  if (!box) return;
  var chips = ['Jam buka', 'Metode bayar', 'Bisa kirim?', 'Produk populer'];
  box.innerHTML = '';
  chips.forEach(function (c) {
    var b = document.createElement('button');
    b.type = 'button';
    b.className = 'text-xs font-semibold text-emerald-700 bg-emerald-50 hover:bg-emerald-100 rounded-full px-3 py-1.5';
    b.textContent = c;
    b.onclick = function () { csAsk(c); };
    box.appendChild(b);
  });
}

function csScroll() {
  var b = document.getElementById('cs-body');
  if (b) b.scrollTop = b.scrollHeight;
}

function csRenderAll() {
  var b = document.getElementById('cs-body');
  if (!b) return;
  b.innerHTML = '';
  if (!CS_HISTORY.length) {
    CS_HISTORY.push({ role: 'assistant', content: 'Halo! 👋 Aku CS Toko Barokah. Tanya apa aja: produk, harga, stok, pembayaran (QRIS/COD), atau pengiriman.' });
  }
  CS_HISTORY.forEach(function (h) {
    b.appendChild(csBubble(h.role, h.content, h.role === 'assistant' ? (h.source || 'template') : null));
  });
  csScroll();
}

function csOpen() {
  var ov = document.getElementById('cs-ov');
  if (!ov) {
    document.body.insertAdjacentHTML('beforeend', csShellHtml());
    ov = document.getElementById('cs-ov');
    document.getElementById('cs-close').onclick = csClose;
    document.getElementById('cs-send').onclick = function () { csSend(); };
    document.getElementById('cs-input').addEventListener('keydown', function (e) { if (e.key === 'Enter') csSend(); });
  }
  ov.classList.remove('hidden');
  ov.classList.add('flex');
  CS_OPEN = true;
  csRenderAll();
  csRenderChips();
  setTimeout(function () { var i = document.getElementById('cs-input'); if (i) i.focus(); }, 80);
}

function csClose() {
  var ov = document.getElementById('cs-ov');
  if (ov) { ov.classList.add('hidden'); ov.classList.remove('flex'); }
  CS_OPEN = false;
}

function csSave() {
  try { localStorage.setItem('cs_chat_history', JSON.stringify(CS_HISTORY.slice(-30))); } catch (e) { /* storage penuh */ }
}

function csAsk(text) {
  var i = document.getElementById('cs-input');
  if (i) { i.value = text; csSend(); }
}

function csSend() {
  if (CS_BUSY) return;
  var input = document.getElementById('cs-input');
  var msg = ((input && input.value) || '').trim();
  if (!msg) return;
  input.value = '';
  CS_HISTORY.push({ role: 'user', content: msg });
  var b = document.getElementById('cs-body');
  if (b) { b.appendChild(csBubble('user', msg, null)); csScroll(); b.appendChild(csTyping()); csScroll(); }
  CS_BUSY = true;
  var btn = document.getElementById('cs-send');
  if (btn) btn.disabled = true;
  var session = null;
  try { session = JSON.parse(localStorage.getItem('shop_session') || 'null'); } catch (e) { session = null; }
  var body = { message: msg, history: CS_HISTORY.slice(-9, -1) };
  fetch(CS_ENDPOINT, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body)
  }).then(function (r) { return r.json(); }).then(function (res) {
    CS_BUSY = false;
    if (btn) btn.disabled = false;
    var t = document.getElementById('cs-typing');
    if (t) t.remove();
    var reply = (res && res.ok && res.reply) ? res.reply : 'Maaf, koneksi ke CS bermasalah. Coba lagi sebentar ya.';
    var srcTag = (res && res.source) || 'template';
    CS_HISTORY.push({ role: 'assistant', content: reply, source: srcTag });
    csSave();
    if (b) { b.appendChild(csBubble('assistant', reply, srcTag)); csScroll(); }
  }).catch(function () {
    CS_BUSY = false;
    if (btn) btn.disabled = false;
    var t = document.getElementById('cs-typing');
    if (t) t.remove();
    CS_HISTORY.push({ role: 'assistant', content: 'Maaf, koneksi bermasalah. Coba lagi sebentar ya.', source: 'template' });
    if (b) { b.appendChild(csBubble('assistant', 'Maaf, koneksi bermasalah. Coba lagi sebentar ya.', 'template')); csScroll(); }
  });
}

// C1 (N6): hapus riwayat chat CS saat logout
window.csClear = function () {
  try { localStorage.removeItem('cs_chat_history'); } catch (e) {}
  CS_HISTORY = [];
  var b = document.getElementById('cs-log');
  if (b) b.innerHTML = '';
};
