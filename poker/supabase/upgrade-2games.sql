-- =====================================================================
-- Two games: Wild Deuce + Solde Carré
-- Run in the POKER Supabase project → SQL Editor → Run, after schema.sql.
-- Safe to run again.
--
-- • The account keeps a Total (profiles.credits). To play, the player loads
--   chips from the Total into one game (its Score). Max score 420: at 420 or
--   more no new hand starts; the player cashes the Score back to the Total.
-- • Wild Deuce double up: a dealer card opens, a card flips fast, the player
--   stops it. Higher wins (x2), same card = stake back, lower loses.
-- • Solde Carré double up: a series. Next card higher = x2, same = nothing
--   changes, lower = lost. A or Joker drawn = win; after an open A or Joker the
--   next card always wins. Stop and collect at any time.
--   Bonus: when the last 5 cards of the series make a Full House or a Four of a
--   kind (joker wild), the player wins that shared bonus. Each bonus starts at
--   5 and grows by 2.5% of the chips loaded into Solde Carré and of the stakes
--   lost in its double up.
-- =====================================================================

-- ---------- tables -----------------------------------------------------
create table if not exists public.machines (
  user_id uuid not null references public.profiles on delete cascade,
  game    text not null check (game in ('wild', 'solde')),
  score   numeric(16,4) not null default 0 check (score >= 0),
  primary key (user_id, game)
);
alter table public.machines enable row level security;
drop policy if exists "own or admin" on public.machines;
create policy "own or admin" on public.machines for select using (user_id = auth.uid() or public.is_admin());
revoke insert, update, delete on public.machines from anon, authenticated;
grant select on public.machines to authenticated;

create table if not exists public.bonus (
  id   int primary key default 1 check (id = 1),
  fh   numeric(16,4) not null default 5,     -- Full House bonus
  foak numeric(16,4) not null default 5      -- Four of a kind bonus
);
insert into public.bonus(id) values (1) on conflict do nothing;
alter table public.bonus enable row level security;
drop policy if exists "anyone reads" on public.bonus;
create policy "anyone reads" on public.bonus for select using (true);
revoke insert, update, delete on public.bonus from anon, authenticated;
grant select on public.bonus to anon, authenticated;

alter table public.games add column if not exists game     text not null default 'wild';
alter table public.games add column if not exists sc_base  int;           -- Solde Carré: open card of the series
alter table public.games add column if not exists sc_cards int[];         -- Solde Carré: cards opened in the series
alter table public.games add column if not exists sc_stake numeric(16,4) not null default 0;
alter table public.games add column if not exists sc_paid  text[] not null default '{}';  -- bonuses already won in this series

create or replace function public.max_score() returns numeric language sql immutable as $$ select 420::numeric $$;
create or replace function public.bonus_rate() returns numeric language sql immutable as $$ select 0.025::numeric $$;

-- a random card: 2..14 × 4 suits, joker = 0 when p_joker
create or replace function public.rand_card(p_joker boolean, p_not int default null) returns int
language sql volatile as $$
  select v from unnest(case when p_joker then array[0] else '{}'::int[] end || array(select r*10+s from generate_series(2,14) r, generate_series(0,3) s)) v
  where p_not is null or v <> p_not order by gen_random_uuid() limit 1 $$;

create or replace function public.my_score(p_game text) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select score from machines where user_id = auth.uid() and game = p_game), 0) $$;

-- give back a double-up that was left open (stake goes back to its game's Score)
create or replace function public.close_open_double(g public.games) returns void
language plpgsql security definer set search_path = public as $$
declare s numeric := 0;
begin
  if g.dbl_dealer is not null then s := s + g.dbl_stake; end if;
  if g.sc_base is not null then s := s + g.sc_stake; end if;
  if s > 0 then
    insert into machines(user_id, game, score) values (g.user_id, g.game, s)
    on conflict (user_id, game) do update set score = machines.score + s;
  end if;
  update games set dbl_dealer = null, dbl_dealer2 = null, dbl_cards = null, dbl_stake = 0,
                   sc_base = null, sc_cards = null, sc_stake = 0, sc_paid = '{}' where user_id = g.user_id;
end $$;

-- ---------- Total ↔ Score ----------------------------------------------
create or replace function public.my_wallet() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare me public.profiles; g public.games;
begin
  select * into me from profiles where id = auth.uid();
  if not found then raise exception 'not_signed_in'; end if;
  select * into g from games where user_id = me.id;
  return jsonb_build_object('total', me.credits, 'wild', my_score('wild'), 'solde', my_score('solde'),
    'max', max_score(), 'bonus', (select jsonb_build_object('fh', fh, 'foak', foak) from bonus where id = 1),
    'playing', case when g.user_id is not null and (g.active or g.dbl_dealer is not null or g.sc_base is not null) then g.game end);
end $$;

create or replace function public.load_chips(p_game text, p_amount numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me public.profiles; sc numeric;
begin
  if p_game not in ('wild', 'solde') then raise exception 'bad_game'; end if;
  select * into me from profiles where id = auth.uid() for update;
  if not found then raise exception 'not_signed_in'; end if;
  if me.banned then raise exception 'account_blocked'; end if;
  p_amount := round(coalesce(p_amount, 0), 2);
  if p_amount <= 0 then raise exception 'bad_amount'; end if;
  if me.credits < p_amount then raise exception 'not_enough_total'; end if;
  sc := my_score(p_game);
  if sc + p_amount > max_score() then raise exception 'over_max_score'; end if;
  update profiles set credits = credits - p_amount where id = me.id;
  insert into machines(user_id, game, score) values (me.id, p_game, p_amount)
  on conflict (user_id, game) do update set score = machines.score + p_amount;
  insert into credit_log(user_id, delta, reason) values (me.id, -p_amount, 'Chips into ' || case when p_game = 'wild' then 'Wild Deuce' else 'Solde Carré' end);
  if p_game = 'solde' then
    update bonus set fh = fh + p_amount * bonus_rate(), foak = foak + p_amount * bonus_rate() where id = 1;
  end if;
  return my_wallet();
end $$;

create or replace function public.cash_out(p_game text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me public.profiles; g public.games; sc numeric;
begin
  if p_game not in ('wild', 'solde') then raise exception 'bad_game'; end if;
  select * into me from profiles where id = auth.uid() for update;
  if not found then raise exception 'not_signed_in'; end if;
  select * into g from games where user_id = me.id for update;
  if found and g.game = p_game then
    if g.active then raise exception 'finish_hand'; end if;
    perform close_open_double(g);
  end if;
  select score into sc from machines where user_id = me.id and game = p_game for update;
  if coalesce(sc, 0) <= 0 then raise exception 'nothing_to_cash'; end if;
  update machines set score = 0 where user_id = me.id and game = p_game;
  update profiles set credits = credits + sc where id = me.id;
  insert into credit_log(user_id, delta, reason) values (me.id, sc, 'Cash out from ' || case when p_game = 'wild' then 'Wild Deuce' else 'Solde Carré' end);
  return my_wallet();
end $$;

-- ---------- hands (both games: same deal, same paytable) -----------------
drop function if exists public.deal(numeric);
create or replace function public.deal(p_bet numeric, p_game text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me public.profiles; d int[]; h int[]; g public.games; sc numeric;
begin
  if p_game not in ('wild', 'solde') then raise exception 'bad_game'; end if;
  select * into me from profiles where id = auth.uid() for update;
  if not found then raise exception 'not_signed_in'; end if;
  if me.banned then raise exception 'account_blocked'; end if;
  if p_bet is null or p_bet not in (0.25, 0.5, 1, 2) then raise exception 'bad_bet'; end if;
  select * into g from games where user_id = me.id for update;
  if found and g.active then
    if g.game <> p_game then raise exception 'finish_other_game'; end if;
    return jsonb_build_object('hand', g.hand, 'bet', g.bet, 'rank', eval_hand(g.hand), 'score', my_score(p_game), 'resumed', true);
  end if;
  if found then perform close_open_double(g); end if;
  sc := my_score(p_game);
  if sc >= max_score() then raise exception 'max_score'; end if;
  if sc < p_bet then raise exception 'not_enough_score'; end if;
  update machines set score = score - p_bet where user_id = me.id and game = p_game;
  d := array(select v from unnest(array[0] || array(select r*10+s from generate_series(2,14) r, generate_series(0,3) s)) v order by gen_random_uuid());
  h := d[1:5];
  insert into games(user_id, deck, hand, bet, active, game) values (me.id, d[6:53], h, p_bet, true, p_game)
  on conflict (user_id) do update set deck = excluded.deck, hand = excluded.hand, bet = excluded.bet, active = true, game = excluded.game,
    last_win = 0, dbl_dealer = null, dbl_dealer2 = null, dbl_cards = null, dbl_stake = 0, dbl_count = 0,
    sc_base = null, sc_cards = null, sc_stake = 0, sc_paid = '{}';
  return jsonb_build_object('hand', h, 'bet', p_bet, 'rank', eval_hand(h), 'score', sc - p_bet);
end $$;

create or replace function public.draw(p_held boolean[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; h int[]; i int; k int := 1; rk int; win numeric; sc numeric;
begin
  select * into g from games where user_id = auth.uid() and active for update;
  if not found then raise exception 'no_active_hand'; end if;
  h := g.hand;
  for i in 1..5 loop
    if not coalesce(p_held[i], false) then h[i] := g.deck[k]; k := k + 1; end if;
  end loop;
  rk  := eval_hand(h);
  win := pay(rk) * g.bet;
  update games set active = false, hand = h, last_win = win, dbl_count = 0 where user_id = g.user_id;
  insert into machines(user_id, game, score) values (g.user_id, g.game, win)
  on conflict (user_id, game) do update set score = machines.score + win returning score into sc;
  return jsonb_build_object('hand', h, 'rank', rk, 'win', win, 'score', sc, 'game', g.game);
end $$;

create or replace function public.current_hand() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games;
begin
  select * into g from games where user_id = auth.uid() and active;
  if not found then return null; end if;
  return jsonb_build_object('hand', g.hand, 'bet', g.bet, 'rank', eval_hand(g.hand), 'game', g.game);
end $$;

-- ---------- Wild Deuce double up: stop the flipping card -----------------
drop function if exists public.double_pick(int);
create or replace function public.double_start() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; dc int; sc numeric;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.active or g.game <> 'wild' then raise exception 'no_win_to_double'; end if;
  if g.dbl_dealer is not null then
    return jsonb_build_object('dealer', g.dbl_dealer, 'stake', g.dbl_stake, 'score', my_score('wild'), 'round', g.dbl_count + 1);
  end if;
  if g.last_win <= 0 then raise exception 'no_win_to_double'; end if;
  if g.dbl_count >= 5 then raise exception 'double_limit'; end if;
  sc := my_score('wild');
  if sc >= max_score() then raise exception 'max_score'; end if;
  update machines set score = score - g.last_win where user_id = g.user_id and game = 'wild' and score >= g.last_win returning score into sc;
  if not found then raise exception 'no_win_to_double'; end if;
  dc := rand_card(false);
  update games set dbl_dealer = dc, dbl_dealer2 = null, dbl_cards = null, dbl_stake = g.last_win, last_win = 0 where user_id = g.user_id;
  return jsonb_build_object('dealer', dc, 'stake', g.last_win, 'score', sc, 'round', g.dbl_count + 1);
end $$;

create or replace function public.double_stop() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; pc int; res text; won numeric; sc numeric; cnt int;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.dbl_dealer is null or g.game <> 'wild' then raise exception 'no_double'; end if;
  pc := rand_card(false, g.dbl_dealer);
  if pc / 10 > g.dbl_dealer / 10 then res := 'win'; won := g.dbl_stake * 2;
  elsif pc / 10 = g.dbl_dealer / 10 then res := 'tie'; won := g.dbl_stake;   -- same card: stake back
  else res := 'lose'; won := 0; end if;
  cnt := g.dbl_count + case when res = 'win' then 1 else 0 end;
  update machines set score = score + won where user_id = g.user_id and game = 'wild' returning score into sc;
  update games set dbl_dealer = null, dbl_stake = 0, last_win = won, dbl_count = cnt where user_id = g.user_id;
  return jsonb_build_object('result', res, 'card', pc, 'dealer', g.dbl_dealer, 'won', won, 'score', sc,
    'can_double', won > 0 and cnt < 5 and sc < max_score());
end $$;

-- ---------- Solde Carré double up: the series -----------------------------
create or replace function public.solde_state(g public.games) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('base', g.sc_base, 'cards', to_jsonb(coalesce(g.sc_cards, '{}')), 'stake', g.sc_stake,
    'score', my_score('solde'), 'can_next', g.sc_base is not null and g.sc_stake < max_score(),
    'bonus', (select jsonb_build_object('fh', fh, 'foak', foak) from bonus where id = 1)) $$;

create or replace function public.solde_start() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; b int; sc numeric;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.active or g.game <> 'solde' then raise exception 'no_win_to_double'; end if;
  if g.sc_base is not null then return solde_state(g); end if;
  if g.last_win <= 0 then raise exception 'no_win_to_double'; end if;
  sc := my_score('solde');
  if sc >= max_score() then raise exception 'max_score'; end if;
  update machines set score = score - g.last_win where user_id = g.user_id and game = 'solde' and score >= g.last_win;
  if not found then raise exception 'no_win_to_double'; end if;
  b := rand_card(true);
  update games set sc_base = b, sc_cards = array[b], sc_stake = g.last_win, sc_paid = '{}', last_win = 0
   where user_id = g.user_id returning * into g;
  return solde_state(g);
end $$;

create or replace function public.solde_next() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; c int; rb int; rc int; res text; cards int[]; rk int; paid text[]; won_bonus numeric := 0; kind text; amt numeric; st jsonb;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null or g.game <> 'solde' then raise exception 'no_double'; end if;
  if g.sc_stake >= max_score() then raise exception 'collect_first'; end if;
  c := rand_card(true);
  rb := case when g.sc_base = 0 then 15 else g.sc_base / 10 end;   -- joker counts as the highest
  rc := case when c = 0 then 15 else c / 10 end;
  if rb >= 14 or rc >= 14 then res := 'win';                       -- open A/Joker, or A/Joker drawn: win
  elsif rc > rb then res := 'win';
  elsif rc = rb then res := 'tie';
  else res := 'lose'; end if;

  if res = 'lose' then
    update bonus set fh = fh + g.sc_stake * bonus_rate(), foak = foak + g.sc_stake * bonus_rate() where id = 1;
    update games set sc_base = null, sc_cards = null, sc_stake = 0, sc_paid = '{}', last_win = 0 where user_id = g.user_id returning * into g;
    st := solde_state(g);
    return st || jsonb_build_object('result', 'lose', 'card', c, 'lost', true);
  end if;

  cards := coalesce(g.sc_cards, '{}') || c;
  paid := g.sc_paid;
  if array_length(cards, 1) >= 5 then
    rk := eval_hand(cards[array_length(cards, 1) - 4 : array_length(cards, 1)]);
    kind := case when rk in (0, 2, 4, 6) then 'foak' when rk = 7 then 'fh' end;
    if kind is not null and not (kind = any(paid)) then
      if kind = 'foak' then select foak into amt from bonus where id = 1 for update; update bonus set foak = 5 where id = 1;
      else select fh into amt from bonus where id = 1 for update; update bonus set fh = 5 where id = 1; end if;
      won_bonus := amt; paid := paid || kind;
      update machines set score = score + amt where user_id = g.user_id and game = 'solde';
    end if;
  end if;
  update games set sc_base = c, sc_cards = cards, sc_paid = paid,
                   sc_stake = case when res = 'win' then sc_stake * 2 else sc_stake end
   where user_id = g.user_id returning * into g;
  st := solde_state(g);
  return st || jsonb_build_object('result', res, 'card', c, 'bonus_won', won_bonus, 'bonus_kind', kind);
end $$;

create or replace function public.solde_collect() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; s numeric;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null then raise exception 'no_double'; end if;
  s := g.sc_stake;
  update machines set score = score + s where user_id = g.user_id and game = 'solde';
  update games set sc_base = null, sc_cards = null, sc_stake = 0, sc_paid = '{}', last_win = 0 where user_id = g.user_id returning * into g;
  return solde_state(g) || jsonb_build_object('collected', s);
end $$;

-- the open double up after a reload (either game)
create or replace function public.open_double() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games;
begin
  select * into g from games where user_id = auth.uid();
  if not found then return null; end if;
  if g.game = 'wild' and g.dbl_dealer is not null then
    return jsonb_build_object('game', 'wild', 'dealer', g.dbl_dealer, 'stake', g.dbl_stake, 'round', g.dbl_count + 1);
  end if;
  if g.game = 'solde' and g.sc_base is not null then return solde_state(g) || jsonb_build_object('game', 'solde'); end if;
  return null;
end $$;

-- admin: what the players hold in their games
create or replace function public.admin_stats() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  return jsonb_build_object(
    'players',  (select count(*) from public.profiles where not is_admin),
    'pending',  (select count(*) from public.deposits where status = 'pending'),
    'credits',  (select coalesce(sum(credits),0) from public.profiles where not is_admin)
                + (select coalesce(sum(m.score),0) from public.machines m join public.profiles p on p.id = m.user_id where not p.is_admin),
    'today_usd',(select coalesce(sum(amount),0) from public.deposits where status = 'approved' and decided_at::date = current_date));
end $$;

-- ---------- who may call what -------------------------------------------
revoke all on function public.deal(numeric, text), public.draw(boolean[]), public.current_hand(), public.double_start(), public.double_stop(),
  public.solde_start(), public.solde_next(), public.solde_collect(), public.open_double(), public.my_wallet(),
  public.load_chips(text, numeric), public.cash_out(text), public.my_score(text), public.close_open_double(public.games),
  public.solde_state(public.games), public.rand_card(boolean, int) from public, anon;
revoke all on function public.close_open_double(public.games), public.solde_state(public.games), public.rand_card(boolean, int), public.my_score(text) from authenticated;
grant execute on function public.deal(numeric, text), public.draw(boolean[]), public.current_hand(), public.double_start(), public.double_stop(),
  public.solde_start(), public.solde_next(), public.solde_collect(), public.open_double(), public.my_wallet(),
  public.load_chips(text, numeric), public.cash_out(text) to authenticated;
