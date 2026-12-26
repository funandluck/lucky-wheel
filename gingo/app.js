'use strict';
(() => {
  const $ = s => document.querySelector(s);
  const COLORS = ['#e23b4a', '#f39b1f', '#2fa86b', '#2f80d1', '#8a4fd3'];
  const LETTERS = ['G', 'I', 'N', 'G', 'O'];
  const PRIZE_NAME = { line: 'خط واحد', corners: '٤ زوايا', full: 'الورقة كاملة' };
  const colOf = n => Math.floor((n - 1) / 15);
  const fmt = n => (Math.round(n * 100) / 100) + '$';
  const sleep = ms => new Promise(r => setTimeout(r, ms));
  const esc = s => String(s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

  // ------------------------------------------------ storage
  const TOK_KEY = 'gingo_tokens';
  function getTokens() { try { return JSON.parse(localStorage.getItem(TOK_KEY)) || []; } catch { return []; } }
  function addToken(t) { const a = getTokens(); a.push(t); try { localStorage.setItem(TOK_KEY, JSON.stringify(a.slice(-50))); } catch {} }

  // ------------------------------------------------ view state
  let view = null;          // state currently shown on screen
  let latest = null;        // newest state from server
  let myOrders = [];
  const queue = [];
  let busy = false;
  let freshNumber = null;

  // ------------------------------------------------ ambient
  (function ambient() {
    const snow = $('#snow');
    if (snow) {
    const flakes = ['❄', '❅', '❆', '•'];
    for (let i = 0; i < 46; i++) {
      const f = document.createElement('span');
      f.className = 'flake';
      f.textContent = flakes[i % flakes.length];
      f.style.left = Math.random() * 100 + 'vw';
      f.style.fontSize = (8 + Math.random() * 16) + 'px';
      f.style.animationDuration = (8 + Math.random() * 14) + 's';
      f.style.animationDelay = (-Math.random() * 20) + 's';
      f.style.opacity = (.35 + Math.random() * .6).toFixed(2);
      snow.appendChild(f);
    }
    }
    const lights = $('#lights');   // Christmas lights removed from the page
    if (lights) lights.innerHTML = '<li></li>'.repeat(Math.max(12, Math.floor(window.innerWidth / 42)));
    $('#year').textContent = new Date().getFullYear();
  })();

  // ------------------------------------------------ toast
  let toastT;
  function toast(msg) {
    const t = $('#toast');
    t.textContent = msg; t.classList.add('show');
    clearTimeout(toastT); toastT = setTimeout(() => t.classList.remove('show'), 3200);
  }

  // ------------------------------------------------ wheel
  const canvas = $('#wheel');
  const ctx = canvas.getContext('2d');
  let wheelNums = [];
  let rot = 0;

  function drawWheel() {
    const W = canvas.width, R = W / 2;
    ctx.clearRect(0, 0, W, W);
    ctx.save();
    ctx.translate(R, R);
    const n = wheelNums.length;
    if (!n) {
      ctx.fillStyle = '#0d3a26'; ctx.beginPath(); ctx.arc(0, 0, R, 0, Math.PI * 2); ctx.fill();
      ctx.fillStyle = '#f4c542'; ctx.font = '800 28px Cairo'; ctx.textAlign = 'center';
      ctx.fillText('خلصوا الأرقام', 0, -R / 2);
      ctx.restore(); return;
    }
    const seg = Math.PI * 2 / n;
    ctx.rotate(rot);
    for (let i = 0; i < n; i++) {
      const num = wheelNums[i];
      const a0 = i * seg, a1 = a0 + seg;
      ctx.beginPath(); ctx.moveTo(0, 0); ctx.arc(0, 0, R - 2, a0, a1); ctx.closePath();
      ctx.fillStyle = COLORS[colOf(num)];
      ctx.fill();
      if (i % 2) { ctx.fillStyle = 'rgba(0,0,0,.18)'; ctx.fill(); }
      ctx.strokeStyle = 'rgba(255,246,224,.55)'; ctx.lineWidth = 1; ctx.stroke();
      ctx.save();
      ctx.rotate(a0 + seg / 2);
      ctx.textAlign = 'right'; ctx.textBaseline = 'middle';
      ctx.fillStyle = '#fff';
      const fs = Math.max(11, Math.min(26, seg * R * 0.62));
      ctx.font = `800 ${fs}px Cairo, sans-serif`;
      ctx.shadowColor = 'rgba(0,0,0,.5)'; ctx.shadowBlur = 3;
      ctx.fillText(String(num), R - 14, 1);
      ctx.restore();
    }
    // inner gold ring
    ctx.beginPath(); ctx.arc(0, 0, R * 0.2, 0, Math.PI * 2);
    ctx.fillStyle = '#3a2600'; ctx.fill();
    // outer bulbs
    for (let i = 0; i < 36; i++) {
      const a = i * Math.PI * 2 / 36;
      ctx.beginPath(); ctx.arc(Math.cos(a) * (R - 6), Math.sin(a) * (R - 6), 3.2, 0, Math.PI * 2);
      ctx.fillStyle = i % 2 ? '#fff3c4' : '#f4c542'; ctx.fill();
    }
    ctx.restore();
  }

  function setWheelFromDrawn(drawn) {
    const s = new Set(drawn);
    wheelNums = [];
    for (let i = 1; i <= 75; i++) if (!s.has(i)) wheelNums.push(i);
    drawWheel();
  }

  function spinTo(number) {
    return new Promise(resolve => {
      const idx = wheelNums.indexOf(number);
      if (idx < 0) return resolve();
      const n = wheelNums.length, seg = Math.PI * 2 / n;
      const jitter = (Math.random() - .5) * seg * 0.6;
      const target = -Math.PI / 2 - (idx + .5) * seg + jitter;
      let base = (target - rot) % (Math.PI * 2);
      if (base < 0) base += Math.PI * 2;
      const from = rot, to = rot + base + Math.PI * 2 * 6;
      const dur = matchMedia('(prefers-reduced-motion: reduce)').matches ? 300 : 5200;
      const t0 = performance.now();
      const ease = t => 1 - Math.pow(1 - t, 4);
      (function frame(now) {
        const t = Math.min(1, (now - t0) / dur);
        rot = from + (to - from) * ease(t);
        drawWheel();
        if (t < 1) requestAnimationFrame(frame);
        else { rot = to % (Math.PI * 2); resolve(); }
      })(t0);
    });
  }

  // ------------------------------------------------ rendering
  function renderCalled() {
    const drawn = view ? view.drawn : [];
    const s = new Set(drawn);
    const last = drawn[drawn.length - 1];
    let html = '';
    for (let c = 0; c < 5; c++) {
      html += `<div class="cb-col"><div class="cb-head" style="background:${COLORS[c]}">${LETTERS[c]}</div>`;
      for (let n = c * 15 + 1; n <= c * 15 + 15; n++) {
        html += `<div class="cb-n${s.has(n) ? ' on' : ''}${n === last ? ' newest' : ''}">${n}</div>`;
      }
      html += '</div>';
    }
    $('#calledBoard').innerHTML = html;
    const lb = $('#lastBall');
    lb.textContent = last || '—';
    lb.style.setProperty('--c', last ? COLORS[colOf(last)] : 'var(--gold)');
    $('#drawCount').textContent = drawn.length;
  }

  function renderStatus() {
    const pill = $('#statusPill');
    const st = view.status;
    pill.className = 'status-pill ' + st;
    pill.textContent = st === 'open' ? `🟢 اللعبة #${view.gameNo} · البيع مفتوح`
      : st === 'running' ? `🎡 اللعبة #${view.gameNo} · السحب شغّال`
      : `🏁 اللعبة #${view.gameNo} خلصت`;
    const btn = $('#playBtn');
    btn.disabled = st !== 'open';
    btn.textContent = st === 'open' ? '🎟️ العب الآن' : st === 'running' ? '⏳ البيع مسكّر' : '⏳ استنّى اللعبة الجاية';
  }

  let lastCount = -1;
  function renderPrizes() {
    const p = view.prizes;
    const num = $('#cardsSold');
    if (lastCount !== -1 && p.cards !== lastCount) { num.classList.remove('bump'); void num.offsetWidth; num.classList.add('bump'); }
    lastCount = p.cards;
    num.textContent = p.cards;
    $('#pool').textContent = fmt(p.pool);
    for (const k of ['line', 'corners', 'full']) {
      $('#amt-' + k).textContent = fmt(p[k]);
      document.querySelector(`tr[data-prize="${k}"]`).classList.toggle('won', view.awarded.includes(k));
    }
  }

  function renderWinners() {
    const list = $('#winnersList');
    if (!view.winners.length) { list.innerHTML = '<div class="empty">بعد ما حدا ربح… ممكن تكون إنت الأول ✨</div>'; return; }
    list.innerHTML = view.winners.slice().reverse().map((w, i) => {
      const names = w.winners.map(x => `<bdi>${esc(x.name)}</bdi>`).join(' و ');
      const split = w.winners.length > 1 ? `<span class="split">مقسومة عَ ${w.winners.length} · كل واحد ${fmt(w.share)}</span>` : '';
      const verb = w.winners.length > 1 ? 'ربحوا' : 'ربح';
      return `<div class="wcard${i === 0 ? ' first' : ''}">
        <span class="wprize">${PRIZE_NAME[w.prize]}</span>
        <div class="wnames">${names}</div>
        <div class="wline">${verb} ${PRIZE_NAME[w.prize]} · <b>${fmt(w.total)}</b> ${split}</div>
        <div class="wmeta">بالرقم ${w.number} · السحبة رقم ${w.drawIndex} · ورقة ${w.winners.map(x => '#' + x.cardId).join('، ')}</div>
      </div>`;
    }).join('');
  }

  function myWinsByCard() {
    const m = new Map();
    if (!view) return m;
    const myIds = new Set(myOrders.filter(o => o.current).flatMap(o => o.cards.map(c => c.id)));
    for (const w of view.winners) for (const x of w.winners) if (myIds.has(x.cardId)) {
      if (!m.has(x.cardId)) m.set(x.cardId, []);
      m.get(x.cardId).push({ prize: w.prize, share: w.share, pattern: x.pattern });
    }
    return m;
  }

  function cardHTML(card, drawnSet, wins = [], fresh = null) {
    const patt = new Set();
    for (const w of wins) {
      if (w.pattern === 'all') { for (let r = 0; r < 5; r++) for (let c = 0; c < 5; c++) patt.add(r + ',' + c); }
      else if (Array.isArray(w.pattern)) w.pattern.forEach(([r, c]) => patt.add(r + ',' + c));
    }
    let h = `<div class="card${wins.length ? ' winner' : ''}"><span class="card-id">#${card.id}</span>`;
    if (wins.length) h += `<div class="card-wins">${wins.map(w => `<span>${PRIZE_NAME[w.prize]} ${fmt(w.share)}</span>`).join('')}</div>`;
    h += '<table><thead><tr>' + LETTERS.map(l => `<th>${l}</th>`).join('') + '</tr></thead><tbody>';
    for (let r = 0; r < 5; r++) {
      h += '<tr>';
      for (let c = 0; c < 5; c++) {
        const n = card.rows[r][c];
        const cls = [];
        if (n === 0) cls.push('free');
        else if (drawnSet.has(n)) cls.push('mark');
        if (patt.has(r + ',' + c)) cls.push('patt');
        if (fresh && n === fresh) cls.push('fresh');
        h += `<td class="${cls.join(' ')}">${n === 0 ? '★FREE' : n}</td>`;
      }
      h += '</tr>';
    }
    return h + '</tbody></table></div>';
  }

  function renderMine() {
    const cur = myOrders.filter(o => o.current);
    const sec = $('#mySection');
    if (!cur.length) { sec.hidden = true; return; }
    sec.hidden = false;
    const drawnSet = new Set(view ? view.drawn : []);
    const wins = myWinsByCard();
    const label = { pending: 'ناطر تأكيد الدفع', approved: 'مؤكّد ✓', rejected: 'مرفوض', expired: 'ما تأكّد بالوقت' };
    $('#myOrders').innerHTML = cur.map(o => `
      <div class="order">
        <div class="order-head">
          <span>طلب · ${o.count} ${o.count > 1 ? 'أوراق' : 'ورقة'} · ${fmt(o.total)}</span>
          <span class="badge ${o.status}">${label[o.status] || o.status}</span>
        </div>
        ${o.status === 'pending' ? `<p class="pending-note">حوّل ${fmt(o.total)} عَ Whish${view && view.whish ? ` لـ <b dir="ltr">${esc(view.whish)}</b>` : ''} من رقم <b dir="ltr">${esc(o.phone || '')}</b>. أوراقك بتطلع هون أول ما يتأكّد الدفع.</p>` : ''}
        ${o.status === 'expired' ? '<p class="pending-note">الدفع ما تأكّد قبل ما يبلّش السحب. تواصل مع الأدمن.</p>' : ''}
        <div class="cards-grid">${o.cards.map(c => cardHTML(c, drawnSet, wins.get(c.id) || [], freshNumber)).join('')}</div>
      </div>`).join('');
  }

  function renderAll() {
    if (!view) return;
    renderStatus(); renderPrizes(); renderWinners(); renderCalled(); renderMine();
  }

  // ------------------------------------------------ my orders
  let myT;
  async function loadMine() {
    const t = getTokens();
    if (!t.length) return;
    try {
      const r = await fetch('/api/my?tokens=' + encodeURIComponent(t.join(',')));
      const d = await r.json();
      myOrders = d.orders || [];
      if (!busy) renderMine();
    } catch {}
  }
  function loadMineSoon() { clearTimeout(myT); myT = setTimeout(loadMine, 300); }
  setInterval(() => { if (myOrders.some(o => o.current && o.status === 'pending')) loadMine(); }, 20000);

  // ------------------------------------------------ popups
  function showFor(el, ms) {
    el.hidden = false;
    return new Promise(res => {
      const done = () => { el.hidden = true; el.removeEventListener('click', done); clearTimeout(t); res(); };
      const t = setTimeout(done, ms);
      el.addEventListener('click', done);
    });
  }

  function confetti(id = 'confetti', n = 70) {
    const box = $('#' + id); box.innerHTML = '';
    const cs = ['#f4c542', '#e23b4a', '#2fa86b', '#2f80d1', '#fff'];
    for (let i = 0; i < n; i++) {
      const p = document.createElement('i');
      p.style.left = Math.random() * 100 + '%';
      p.style.background = cs[i % cs.length];
      p.style.animationDelay = Math.random() * .8 + 's';
      p.style.animationDuration = (1.6 + Math.random() * 1.4) + 's';
      box.appendChild(p);
    }
  }

  function closablePop(el, btnSel, ms) {
    el.hidden = false;
    return new Promise(res => {
      const btn = el.querySelector(btnSel);
      const done = () => { el.hidden = true; clearTimeout(t); btn.onclick = null; res(); };
      const t = setTimeout(done, ms);
      btn.onclick = done;
    });
  }

  function myCardIds() { return new Set(myOrders.filter(o => o.current).flatMap(o => o.cards.map(c => c.id))); }

  // full card: a big BINGO popup with the amount, for everyone
  function bingoPopup(w) {
    const mine = w.winners.filter(x => myCardIds().has(x.cardId));
    const names = w.winners.map(x => `<bdi>${esc(x.name)}</bdi>`).join(' و ');
    if (mine.length) {
      $('#bingoSub').textContent = '🏆 مبروك! ربحت الورقة كاملة';
      $('#bingoAmt').textContent = fmt(w.share * mine.length);
      $('#bingoNames').innerHTML = `بالورقة ${mine.map(x => '#' + x.cardId).join('، ')}` +
        (w.winners.length > 1 ? `<small>الجايزة ${fmt(w.total)} انقسمت عَ ${w.winners.length} أوراق</small>` : '') +
        '<small>الأدمن رح يتواصل معك عَ رقمك</small>';
    } else {
      $('#bingoSub').textContent = 'الورقة كاملة!';
      $('#bingoAmt').textContent = fmt(w.total);
      $('#bingoNames').innerHTML = `${names} ${w.winners.length > 1 ? 'ربحوا' : 'ربح'}` +
        (w.winners.length > 1 ? `<small>مقسومة بالتساوي · كل واحد ${fmt(w.share)}</small>` : '');
    }
    confetti('confetti2', 120);
    if (navigator.vibrate) navigator.vibrate([300, 120, 300, 120, 500]);
    return closablePop($('#bingoPop'), '[data-closebingo]', 12000);
  }

  // line or 4 corners: a popup for everyone, so all players know it was won
  function winPopup(w) {
    if (w.prize === 'full') return bingoPopup(w);
    const mine = w.winners.filter(x => myCardIds().has(x.cardId));
    const names = w.winners.map(x => `<bdi>${esc(x.name)}</bdi>`).join(' و ');
    const left = ['line', 'corners', 'full'].filter(k => !(view && view.awarded.includes(k)));
    if (mine.length) {
      $('#winTitle').innerHTML = `<div class="win-kicker">🏆 مبروك!</div>ربحت ${PRIZE_NAME[w.prize]}`;
      $('#winBody').innerHTML = `بالورقة ${mine.map(x => '#' + x.cardId).join('، ')}<br>جايزتك <b>${fmt(w.share * mine.length)}</b>` +
        (w.winners.length > 1 ? `<br><small>الجايزة ${fmt(w.total)} انقسمت عَ ${w.winners.length} أوراق</small>` : '') +
        '<br><small>الأدمن رح يتواصل معك عَ رقمك</small>';
    } else {
      $('#winTitle').innerHTML = `<div class="win-kicker">📣 في رابح!</div>${w.prize === 'line' ? '🎉 خط واحد!' : '🎉 ٤ زوايا!'}`;
      $('#winBody').innerHTML = `${names} ${w.winners.length > 1 ? 'ربحوا' : 'ربح'} ${PRIZE_NAME[w.prize]} · <b>${fmt(w.total)}</b>` +
        (w.winners.length > 1 ? `<br><small>مقسومة بالتساوي · كل واحد ${fmt(w.share)}</small>` : '') +
        (left.length ? `<br><small>بعد في: ${left.map(k => PRIZE_NAME[k]).join(' و ')} · كمّلوا!</small>` : '');
    }
    confetti();
    if (navigator.vibrate) navigator.vibrate([200, 100, 200]);
    return closablePop($('#winPop'), '[data-closepop]', 8000);
  }

  // ------------------------------------------------ draw processing
  async function processQueue() {
    if (busy) return;
    busy = true;
    while (queue.length) {
      const ev = queue.shift();
      if (view && view.drawn.includes(ev.number)) continue;
      // make sure the wheel matches what was shown before this draw
      await spinTo(ev.number);
      // big number popup
      const ball = $('#popBall');
      ball.textContent = ev.number;
      ball.style.setProperty('--c', COLORS[colOf(ev.number)]);
      $('#popCol').textContent = `${LETTERS[colOf(ev.number)]} · ${ev.number}`;
      await showFor($('#numPop'), 2600);
      // apply new state (number removed from wheel, marked on board)
      view = Object.assign({}, ev.state, { winners: view ? view.winners : [], awarded: view ? view.awarded : [] });
      view.drawn = ev.state.drawn.slice(0, ev.drawIndex);
      freshNumber = ev.number;
      setWheelFromDrawn(view.drawn);
      renderStatus(); renderPrizes(); renderCalled(); renderMine();
      // is it on one of my approved cards?
      const mineCards = myOrders.filter(o => o.current && o.status === 'approved').flatMap(o => o.cards).filter(c => c.rows.flat().includes(ev.number));
      if (mineCards.length) {
        $('#mineNum').textContent = ev.number;
        const ds = new Set(view.drawn);
        $('#mineCards').innerHTML = mineCards.map(c => cardHTML(c, ds, [], ev.number)).join('');
        await showFor($('#minePop'), 3200);
      }
      // winners
      view.winners = ev.state.winners.filter(w => w.drawIndex <= ev.drawIndex);
      view.awarded = view.winners.map(w => w.prize);
      renderPrizes(); renderWinners(); renderMine();
      for (const w of ev.newWinners) await winPopup(w);
      await sleep(200);
    }
    busy = false;
    freshNumber = null;
    if (latest) applyState(latest);
  }

  function applyState(s) {
    latest = s;
    if (busy) return;
    const prevGame = view && view.gameNo;
    view = s;
    if (prevGame !== s.gameNo || wheelNums.length + s.drawn.length !== 75) setWheelFromDrawn(s.drawn);
    renderAll();
    if (prevGame && prevGame !== s.gameNo) { myOrders = myOrders.filter(o => o.gameNo === s.gameNo); loadMine(); }
  }

  // ------------------------------------------------ realtime
  function connect() {
    const es = new EventSource('/events');
    es.addEventListener('state', e => { applyState(JSON.parse(e.data)); loadMineSoon(); });
    es.addEventListener('draw', e => {
      const d = JSON.parse(e.data);
      latest = d.state;
      queue.push(d);
      processQueue();
    });
    es.addEventListener('admin', () => loadMineSoon());
    es.onerror = () => { es.close(); setTimeout(connect, 3000); };
  }

  // ------------------------------------------------ join flow
  const modal = $('#joinModal');
  let count = 1;
  function step(n) { modal.querySelectorAll('.step').forEach(s => { s.hidden = s.dataset.step !== String(n); }); }
  function openJoin() {
    if (!view || view.status !== 'open') return toast('البيع مسكّر هلّق، استنّى اللعبة الجاية');
    $('#agree').checked = false; $('#toStep2').disabled = true; $('#formErr').textContent = '';
    step(1); modal.hidden = false;
  }
  $('#playBtn').addEventListener('click', openJoin);
  modal.addEventListener('click', e => {
    if (e.target === modal || e.target.closest('[data-close]')) modal.hidden = true;
    const b = e.target.closest('[data-back]'); if (b) step(b.dataset.back);
  });
  document.addEventListener('keydown', e => { if (e.key === 'Escape') modal.hidden = true; });
  $('#agree').addEventListener('change', e => { $('#toStep2').disabled = !e.target.checked; });
  $('#toStep2').addEventListener('click', () => { renderPicker(); step(2); });
  function renderPicker() {
    const max = view ? view.maxCards : 5, price = view ? view.price : 1;
    $('#picker').innerHTML = Array.from({ length: max }, (_, i) => i + 1)
      .map(n => `<button type="button" class="pick${n === count ? ' on' : ''}" data-n="${n}">${n}<small>${n > 1 ? 'أوراق' : 'ورقة'}</small></button>`).join('');
    $('#totalPrice').textContent = fmt(count * price);
  }
  $('#picker').addEventListener('click', e => { const b = e.target.closest('.pick'); if (!b) return; count = +b.dataset.n; renderPicker(); });
  $('#toStep3').addEventListener('click', () => { step(3); setTimeout(() => $('#fName').focus(), 50); });
  ['#fName', '#fPhone'].forEach(s => $(s).addEventListener('input', () => { $('#formErr').textContent = ''; }));

  $('#buyForm').addEventListener('submit', async e => {
    e.preventDefault();
    const name = $('#fName').value.trim();
    const phone = $('#fPhone').value.replace(/[^\d+]/g, '');
    if (name.length < 2) { $('#formErr').textContent = 'اكتب اسمك الكامل'; return $('#fName').focus(); }
    if (!/^\+?\d{7,15}$/.test(phone)) { $('#formErr').textContent = 'اكتب رقم خليوي صحيح'; return $('#fPhone').focus(); }
    const btn = $('#submitBtn'); btn.disabled = true; btn.textContent = '…';
    try {
      const r = await fetch('/api/order', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ name, phone, count, agree: true }) });
      const d = await r.json();
      if (!r.ok) { $('#formErr').textContent = d.error || 'صار في خطأ'; return; }
      addToken(d.token);
      $('#payTotal').textContent = fmt(d.total);
      $('#payNum').textContent = d.whish || 'الأدمن رح يبعتلك الرقم';
      $('#payName').textContent = d.whishName || '';
      step(4);
      loadMine();
    } catch { $('#formErr').textContent = 'مشكلة بالاتصال، جرّب كمان مرة'; }
    finally { btn.disabled = false; btn.textContent = 'اطلب الأوراق'; }
  });

  // ------------------------------------------------ install as app (PWA)
  if ('serviceWorker' in navigator) { const regSW = () => navigator.serviceWorker.register('sw.js').catch(() => {}); if (document.readyState === 'complete') regSW(); else window.addEventListener('load', regSW); }
  const installBtn = $('#installBtn');
  const standalone = matchMedia('(display-mode: standalone)').matches || navigator.standalone;
  const isIOS = /iphone|ipad|ipod/i.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  let deferredPrompt = null;
  window.addEventListener('beforeinstallprompt', e => { e.preventDefault(); deferredPrompt = e; if (!standalone) installBtn.hidden = false; });
  window.addEventListener('appinstalled', () => { installBtn.hidden = true; toast('GINGO انزل عَ جهازك 🎉'); });
  if (isIOS && !standalone) installBtn.hidden = false;
  installBtn.addEventListener('click', async () => {
    if (deferredPrompt) { deferredPrompt.prompt(); await deferredPrompt.userChoice.catch(() => {}); deferredPrompt = null; installBtn.hidden = true; }
    else if (isIOS) $('#iosModal').hidden = false;
  });
  $('#iosModal').addEventListener('click', e => { if (e.target.id === 'iosModal' || e.target.closest('[data-close]')) $('#iosModal').hidden = true; });

  // ------------------------------------------------ boot
  drawWheel();
  fetch('/api/state').then(r => r.json()).then(s => { applyState(s); loadMine(); }).catch(() => {});
  connect();
})();
