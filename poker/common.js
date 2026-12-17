// Shared helpers for the player app and the admin panel
window.WD = (() => {
  const PAY = [
    ['Four deuces + joker', 0], ['Royal flush', 500], ['Four deuces', 0], ['Wild royal flush', 0],
    ['Five of a kind', 0], ['Straight flush', 100], ['Four of a kind', 50], ['Full house', 10],
    ['Flush', 6], ['Straight', 4], ['Three of a kind', 2], ['Two pair', 1]];  // must match pay() in schema.sql
  const SUIT = ['♠', '♥', '♦', '♣'], RN = { 11: 'J', 12: 'Q', 13: 'K', 14: 'A' };
  const coin = '<svg class="coin" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="9" fill="#ffc83d"/><circle cx="10" cy="10" r="9" fill="none" stroke="#b87800" stroke-width="1.4"/><circle cx="10" cy="10" r="5.6" fill="none" stroke="#b87800" stroke-width="1.4"/></svg>';
  const fmt = n => Number(n || 0).toLocaleString('en-US', { maximumFractionDigits: 4 });
  const BETS = [0.25, 0.5, 1, 2];
  const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

  // card number: rank*10 + suit (0♠ 1♥ 2♦ 3♣), 0 = joker, null = face down
  function cardHTML(x, i, anim) {
    if (x == null) return '<div class="card back"></div>';
    const d = anim ? ` style="animation-delay:${i * 70}ms"` : '', cls = anim ? ' deal' : '';
    if (x === 0) return `<div class="card jk${cls}"${d}><span class="c">JOKER</span><div class="big">🃏</div><span class="w">WILD</span></div>`;
    const r = Math.floor(x / 10), s = x % 10, red = s === 1 || s === 2;
    return `<div class="card${red ? ' red' : ''}${cls}"${d}><span class="c">${RN[r] || r}<i>${SUIT[s]}</i></span><div class="big">${SUIT[s]}</div></div>`;
  }

  const cardName = x => x === 0 ? 'Joker' : `${RN[Math.floor(x / 10)] || Math.floor(x / 10)}${SUIT[x % 10]}`;

  // sample hands shown on the demo screen [cards, paytable row]
  const DEMO = [
    [[100, 110, 120, 130, 140], 1], [[51, 61, 71, 81, 91], 5], [[130, 131, 132, 133, 73], 6],
    [[90, 91, 92, 43, 42], 7], [[22, 52, 82, 112, 142], 8], [[60, 71, 82, 93, 100], 9]];

  const MSG = {
    not_enough_credits: 'You need coins to play. Tap + to top up.',
    account_blocked: 'This account is blocked. Contact the admin.',
    amount_too_small: 'The amount is below the minimum.',
    bad_phone: 'Please enter your Whish phone number.',
    too_many_pending: 'You already have 3 requests waiting. Please wait for approval.',
    not_signed_in: 'Please log in again.',
    no_active_hand: 'That hand is finished. Tap Deal.',
    bad_bet: 'Choose a bet of 0.25, 0.5, 1 or 2.',
    no_win_to_double: 'There is no win to double.',
    double_limit: 'Maximum 5 doubles in a row. Collect your win!',
    no_double: 'That double-up is finished.',
    finish_double: 'Finish the double up first.',
    must_double: 'Open the card first, then you can collect.',
    bad_pick: 'Pick Small or Big.',
    slow_net: 'The internet is slow right now. Your game is safe. Try again.', no_changes_left: 'No more changes for this double up.',
    not_enough_total: 'Not enough in your Total. Tap + at the top to add coins.',
    not_enough_score: 'Not enough chips in this game. Tap + Chips.',
    over_max_score: 'Max score is 420. Put fewer chips.',
    max_score: 'Max score 420 reached. Tap Cash out to move it to your Total.',
    finish_hand: 'Finish this hand first.',
    finish_other_game: 'You have a hand open in the other game. Finish it first.',
    nothing_to_cash: 'Nothing to cash out in this game.',
    collect_first: 'Collect your win first.',
    bad_amount: 'Write a valid number of chips.',
    already_decided: 'This request was already handled.',
    not_admin: 'This account is not an admin.',
    'User already registered': 'This username is taken. Try another one.',
    'Invalid login credentials': 'Wrong username or password.'
  };
  const err = e => { const m = (e && e.message) || String(e); for (const k in MSG) if (m.includes(k)) return MSG[k]; return m; };

  function installButton(btn, sheet, close) {
    let deferred = null;
    addEventListener('beforeinstallprompt', e => { e.preventDefault(); deferred = e; btn.style.display = 'block'; });
    btn.onclick = async () => { if (deferred) { deferred.prompt(); await deferred.userChoice; deferred = null; btn.style.display = 'none'; } else sheet.classList.add('show'); };
    close.onclick = () => sheet.classList.remove('show');
    const ios = /iphone|ipad|ipod/i.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
    const standalone = matchMedia('(display-mode: standalone)').matches || navigator.standalone;
    if (ios && !standalone) btn.style.display = 'block';
  }

  try { if ('serviceWorker' in navigator && location.protocol.startsWith('http')) navigator.serviceWorker.register('sw.js').catch(() => {}); } catch (e) {}

  return { PAY, BETS, coin, fmt, esc, cardHTML, cardName, DEMO, err, installButton };
})();
