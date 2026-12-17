'use strict';
(() => {
  const $ = s => document.querySelector(s);
  const fmt = n => (Math.round(n * 100) / 100) + '$';
  const esc = s => String(s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const PRIZE = { line: 'خط', corners: '٤ زوايا', full: 'ورقة كاملة' };
  const STATUS = { pending: '⏳ ناطر', approved: '✅ مؤكّد', rejected: '❌ مرفوض', expired: '⌛ انتهى' };
  const dt = t => t ? new Date(t).toLocaleString('ar-LB', { dateStyle: 'short', timeStyle: 'short' }) : '—';
  let token = sessionStorage.getItem('gingo_admin') || '';
  let data = null, tab = 'orders';

  function toast(m) { const t = $('#toast'); t.textContent = m; t.classList.add('show'); clearTimeout(toast.t); toast.t = setTimeout(() => t.classList.remove('show'), 3000); }

  async function api(path, body) {
    const r = await fetch('/api/admin/' + path, {
      method: body ? 'POST' : 'GET',
      headers: { 'Content-Type': 'application/json', 'x-admin-token': token },
      body: body ? JSON.stringify(body) : undefined,
    });
    const d = await r.json().catch(() => ({}));
    if (r.status === 401) { logout(); throw new Error(d.error || 'unauthorized'); }
    if (!r.ok) { toast(d.error || 'خطأ'); throw new Error(d.error); }
    return d;
  }

  function logout() { token = ''; sessionStorage.removeItem('gingo_admin'); $('#app').hidden = true; $('#loginBox').hidden = false; }
  $('#logout').onclick = logout;

  $('#loginForm').onsubmit = async e => {
    e.preventDefault();
    const r = await fetch('/api/admin/login', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ email: $('#em').value, password: $('#pw').value }) });
    const d = await r.json();
    if (!r.ok) { $('#loginErr').textContent = d.error; return; }
    token = d.token; sessionStorage.setItem('gingo_admin', token);
    boot();
  };

  // ------------------------------------------------ new order alerts
  let seenPending = null; // ids of pending orders already alerted
  let reg = null;
  if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js').then(r => { reg = r; }).catch(() => {});
  const notifOK = () => 'Notification' in window && Notification.permission === 'granted';
  const b64ToBytes = b64 => { const p = '='.repeat((4 - b64.length % 4) % 4); const r = atob((b64 + p).replace(/-/g, '+').replace(/_/g, '/')); return Uint8Array.from(r, c => c.charCodeAt(0)); };
  const pushOK = () => 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
  async function mySub() { try { const r = reg || await navigator.serviceWorker.ready; return r && await r.pushManager.getSubscription(); } catch { return null; } }
  async function notifLabel() {
    const b = $('#notifBtn'), t = $('#notifTest');
    if (!('Notification' in window)) { b.hidden = true; t.hidden = true; return; }
    const sub = pushOK() ? await mySub() : null;
    b.textContent = sub && notifOK() ? '🔕 طفّي الإشعارات' : Notification.permission === 'denied' ? '🔕 الإشعارات مسكّرة' : '🔔 شغّل الإشعارات';
    t.hidden = !(sub && notifOK());
  }
  $('#notifBtn').onclick = async () => {
    if (!('Notification' in window)) return;
    if (Notification.permission === 'denied') return toast('الإشعارات مسكّرة من إعدادات التلفون لهالموقع. فتّحها وارجع.');
    const old = pushOK() ? await mySub() : null;
    if (old && notifOK()) {   // turn off
      await api('push-remove', { endpoint: old.endpoint }).catch(() => {});
      await old.unsubscribe().catch(() => {});
      toast('انطفت الإشعارات'); return notifLabel();
    }
    beep();
    const perm = await Notification.requestPermission().catch(() => 'default');
    if (perm !== 'granted') { toast('لازم تكبس Allow'); return notifLabel(); }
    if (!pushOK() || !window.GINGO_VAPID) { toast('الإشعار رح يجيك بس والصفحة مفتوحة (ما في VAPID key بـ config.js)'); return notifLabel(); }
    try {
      const r = reg || await navigator.serviceWorker.ready;
      const sub = await r.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: b64ToBytes(window.GINGO_VAPID) });
      await api('push-save', { sub: sub.toJSON() });
      toast('تمام ✓ رح يجيك إشعار مع كل طلب، حتى والتطبيق مسكّر');
    } catch (e) { toast('ما زبط: ' + (e.message || e)); }
    notifLabel();
  };
  $('#notifTest').onclick = async e => {
    e.target.disabled = true;
    try { const r = await api('push-test', {}); toast(r && r.sent ? `انبعت إشعار تجربة لـ ${r.sent} ${r.sent > 1 ? 'أجهزة' : 'جهاز'} ✓` : 'انبعت، بس ما في جهاز مسجّل'); } catch {}
    e.target.disabled = false;
  };
  let actx = null;
  function beep() {
    try {
      actx = actx || new (window.AudioContext || window.webkitAudioContext)();
      [0, .22, .44].forEach((t, i) => {
        const o = actx.createOscillator(), g = actx.createGain();
        o.frequency.value = [880, 1175, 1568][i]; o.connect(g); g.connect(actx.destination);
        const t0 = actx.currentTime + t;
        g.gain.setValueAtTime(.0001, t0); g.gain.exponentialRampToValueAtTime(.35, t0 + .02); g.gain.exponentialRampToValueAtTime(.0001, t0 + .2);
        o.start(t0); o.stop(t0 + .22);
      });
    } catch {}
  }
  let titleT = null; const baseTitle = document.title;
  function flashTitle(n) {
    clearInterval(titleT); let on = false;
    titleT = setInterval(() => { document.title = (on = !on) ? `🔔 (${n}) طلب جديد` : baseTitle; }, 900);
  }
  document.addEventListener('visibilitychange', () => { if (!document.hidden) { clearInterval(titleT); document.title = baseTitle; } });
  function checkNewOrders() {
    const pend = data.orders.filter(o => o.gameNo === data.state.gameNo && o.status === 'pending');
    const bar = $('#newBar');
    bar.hidden = !pend.length;
    if (pend.length) $('#newBarText').textContent = `🔔 في ${pend.length} ${pend.length > 1 ? 'طلبات ناطرة' : 'طلب ناطر'} · شوف الـ Whish وأكّد`;
    if (seenPending === null) { seenPending = new Set(pend.map(o => o.id)); return; } // first load: no alert for old ones
    const fresh = pend.filter(o => !seenPending.has(o.id));
    pend.forEach(o => seenPending.add(o.id));
    if (!fresh.length) return;
    beep();
    if (navigator.vibrate) navigator.vibrate([200, 100, 200]);
    if (document.hidden) flashTitle(pend.length);
    const o = fresh[fresh.length - 1];
    const body = fresh.length > 1 ? `${fresh.length} طلبات جديدة · آخرها ${o.name} · ${fmt(o.total)}`
      : `${o.name} طلب ${o.count} ${o.count > 1 ? 'أوراق' : 'ورقة'} · ${fmt(o.total)} · شوف الـ Whish وأكّد`;
    toast('🔔 ' + body);
    if (notifOK()) {
      const opts = { body, tag: 'gingo-order', renotify: true, icon: 'icons/icon-192.png', badge: 'icons/favicon-32.png', vibrate: [200, 100, 200] };
      try { if (reg && reg.showNotification) reg.showNotification('GINGO · طلب ورقة جديد', opts); else new Notification('GINGO · طلب ورقة جديد', opts); } catch {}
    }
  }
  $('#newBarBtn').onclick = () => { tab = 'orders'; $('#q').value = ''; renderTab(); $('#tabs').scrollIntoView({ behavior: 'smooth' }); };

  async function refresh() {
    try { data = await api('data'); render(); checkNewOrders(); } catch {}
  }
  let rt; const refreshSoon = () => { clearTimeout(rt); rt = setTimeout(refresh, 250); };

  function render() {
    const s = data.state, p = s.prizes, g = s.status;
    $('#gameTitle').textContent = `اللعبة #${s.gameNo} · ` + (g === 'open' ? '🟢 البيع مفتوح' : g === 'running' ? '🎡 السحب شغّال' : '🏁 خلصت');
    $('#sCards').textContent = p.cards; $('#sPool').textContent = fmt(p.pool);
    $('#sLine').textContent = fmt(p.line); $('#sCorners').textContent = fmt(p.corners); $('#sFull').textContent = fmt(p.full);
    $('#sHouse').textContent = fmt(p.house); $('#sDrawn').textContent = s.drawn.length;
    const pend = data.orders.filter(o => o.gameNo === s.gameNo && o.status === 'pending');
    $('#sPending').textContent = pend.length;
    $('#startBtn').disabled = g !== 'open';
    $('#drawBtn').disabled = g !== 'running';
    $('#autoSel').value = String(data.settings.autoSeconds || 0);
    $('#ctlHint').textContent = g === 'open'
      ? (pend.length ? `⚠ في ${pend.length} طلب ناطر تأكيد. إذا بلّشت هلّق ما بيدخلوا اللعبة.` : 'أكّد كل الطلبات المدفوعة قبل ما تبلّش السحب. الجوائز بتتثبّت لحظة البداية.')
      : g === 'running' ? 'السحب شغّال. خلّي 10 ثواني عالأقل بين كل رقم حتى يلحق الدولاب يلفّ.' : 'اللعبة خلصت. اكبس «لعبة جديدة» حتى يفتح البيع.';
    $('#whishWarn').hidden = !!data.settings.whish;
    if (document.activeElement !== $('#whish')) $('#whish').value = data.settings.whish || '';
    if (document.activeElement !== $('#whishName')) $('#whishName').value = data.settings.whishName || '';

    $('#curWinners').innerHTML = data.winnersFull.length ? data.winnersFull.map(w => `
      <div class="wbox"><b>${PRIZE[w.prize]}</b> · ${fmt(w.total)} · بالرقم ${w.number} (سحبة ${w.drawIndex})
      ${w.cards.map(c => `<div>🏆 ${esc(c.name)} · <span class="ltr">${esc(c.phone)}</span> · ورقة #${c.cardId} · <span class="won">${fmt(w.share)}</span></div>`).join('')}</div>`).join('')
      : '<p class="muted">بعد ما حدا ربح.</p>';
    renderTab();
  }

  function renderTab() {
    document.querySelectorAll('#tabs button').forEach(b => b.classList.toggle('on', b.dataset.tab === tab));
    const body = $('#tabBody');
    if (tab === 'orders') {
      const cur = data.state.gameNo, canEdit = data.state.status === 'open';
      const q = ($('#q').value || '').trim().toLowerCase();
      const rows = data.orders.filter(o => !q || [o.name, o.phone].some(v => String(v).toLowerCase().includes(q))).sort((a, b) => (a.status === 'pending' ? -1 : 0) - (b.status === 'pending' ? -1 : 0));
      body.innerHTML = rows.length ? `<table class="t"><thead><tr><th>اللعبة</th><th>الاسم</th><th>الخليوي</th><th>أوراق</th><th>المبلغ</th><th>الحالة</th><th>الوقت</th><th></th></tr></thead><tbody>` +
        rows.map(o => `<tr class="${o.status}"><td>#${o.gameNo}</td><td>${esc(o.name)}</td>
          <td><a class="ltr" style="color:var(--gold)" href="tel:${esc(o.phone)}">${esc(o.phone)}</a></td><td>${o.count} <small class="muted">${o.cardIds.map(i => '#' + i).join(' ')}</small></td>
          <td>${fmt(o.total)}</td><td>${STATUS[o.status]}</td><td>${dt(o.createdAt)}</td>
          <td style="white-space:nowrap">${canEdit && o.gameNo === cur && o.status !== 'approved' ? `<button class="btn btn-gold btn-sm" data-approve="${o.id}">تأكيد</button>` : ''}
          ${canEdit && o.gameNo === cur && o.status === 'pending' ? `<button class="btn btn-ghost btn-sm" data-reject="${o.id}">رفض</button>` : ''}
          ${canEdit && o.gameNo === cur && o.status === 'approved' ? `<button class="btn btn-ghost btn-sm" data-reject="${o.id}">إلغاء</button>` : ''}</td></tr>`).join('') + '</tbody></table>'
        : '<p class="muted">ما في طلبات بعد.</p>';
    } else if (tab === 'players') {
      const q2 = ($('#q').value || '').trim().toLowerCase();
      const players = data.players.filter(p => !q2 || [p.name, p.phone].some(v => String(v).toLowerCase().includes(q2)));
      body.innerHTML = players.length ? `<table class="t"><thead><tr><th>الاسم</th><th>الخليوي</th><th>طلبات</th><th>أوراق مدفوعة</th><th>دفع</th><th>ربح</th><th>تفاصيل الربح</th></tr></thead><tbody>` +
        players.map(p => `<tr><td>${esc(p.name)}</td><td class="ltr">${esc(p.phone)}</td><td>${p.orders}</td><td>${p.cards}</td><td>${fmt(p.paid)}</td>
          <td class="${p.won ? 'won' : ''}">${fmt(p.won)}</td>
          <td>${p.wins.map(w => `لعبة #${w.gameNo}: ${PRIZE[w.prize]} ${fmt(w.amount)} (ورقة #${w.cardId})`).join('<br>') || '—'}</td></tr>`).join('') + '</tbody></table>'
        : '<p class="muted">ما في لاعبين بعد.</p>';
    } else {
      body.innerHTML = data.history.length ? `<table class="t"><thead><tr><th>اللعبة</th><th>بلّشت</th><th>أوراق</th><th>المبيع</th><th>ربحك</th><th>سحبات</th><th>الرابحين</th></tr></thead><tbody>` +
        data.history.map(g => `<tr><td>#${g.no}</td><td>${dt(g.startedAt)}</td><td>${g.prizes ? g.prizes.cards : 0}</td><td>${g.prizes ? fmt(g.prizes.pool) : '—'}</td>
          <td>${g.prizes ? fmt(g.prizes.house) : '—'}</td><td>${g.draws}</td>
          <td>${g.winners.map(w => `${PRIZE[w.prize]}: ${w.names.map(esc).join(' و ')} (${fmt(w.share)})`).join('<br>') || '—'}</td></tr>`).join('') + '</tbody></table>'
        : '<p class="muted">ما في ألعاب سابقة.</p>';
    }
  }

  $('#q').oninput = () => renderTab();
  $('#tabs').onclick = e => { const b = e.target.closest('button'); if (!b) return; tab = b.dataset.tab; renderTab(); };
  $('#tabBody').onclick = async e => {
    const a = e.target.closest('[data-approve]'), r = e.target.closest('[data-reject]');
    if (a) { await api('approve', { orderId: a.dataset.approve }).catch(() => {}); toast('تأكّد الطلب ✓'); }
    if (r) { if (!confirm('أكيد؟')) return; await api('reject', { orderId: r.dataset.reject }).catch(() => {}); }
    refresh();
  };
  $('#startBtn').onclick = async () => {
    const pend = data.orders.filter(o => o.gameNo === data.state.gameNo && o.status === 'pending').length;
    const msg = `رح يسكّر البيع وتتثبّت الجوائز عَ ${data.state.prizes.cards} ورقة.` + (pend ? `\n⚠ ${pend} طلب ناطر ما رح يدخلوا.` : '') + '\nكمّل؟';
    if (!confirm(msg)) return;
    await api('start', {}).catch(() => {}); refresh();
  };
  $('#drawBtn').onclick = async () => {
    const b = $('#drawBtn'); b.disabled = true;
    await api('draw', {}).catch(() => {});
    setTimeout(() => { b.disabled = data.state.status !== 'running'; }, 8000); // let the wheel finish on screens
    refresh();
  };
  $('#autoSel').onchange = async e => { await api('auto', { seconds: +e.target.value }).catch(() => {}); refresh(); };
  $('#newBtn').onclick = async () => {
    const running = data.state.status === 'running';
    if (!confirm(running ? '⚠ اللعبة بعدها شغّالة! أكيد بدك توقفها وتبلّش جديدة؟' : 'تبلّش لعبة جديدة؟')) return;
    await api('newgame', { force: running }).catch(() => {}); refresh();
  };
  $('#setForm').onsubmit = async e => {
    e.preventDefault();
    await api('settings', { whish: $('#whish').value.trim(), whishName: $('#whishName').value.trim() }).catch(() => {});
    toast('انحفظ ✓'); refresh();
  };

  function boot() {
    $('#loginBox').hidden = true; $('#app').hidden = false;
    notifLabel();
    refresh();
    setInterval(refresh, 30000); // in case a live message was missed
    const es = new EventSource('/events');
    es.addEventListener('admin', refreshSoon);
    es.addEventListener('state', refreshSoon);
    es.addEventListener('draw', refreshSoon);
  }
  if (token) boot();
})();
