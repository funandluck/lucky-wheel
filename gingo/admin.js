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

  async function refresh() {
    try { data = await api('data'); render(); } catch {}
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
    refresh();
    const es = new EventSource('/events');
    es.addEventListener('admin', refreshSoon);
    es.addEventListener('state', refreshSoon);
    es.addEventListener('draw', refreshSoon);
  }
  if (token) boot();
})();
