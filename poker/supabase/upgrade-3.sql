-- =====================================================================
-- Update 3 (run in the POKER Supabase project after upgrade-2games.sql). Safe to run again.
-- • No joker in either game (52-card deck).
-- • Wild Deuce double up: SMALL or BIG. A-6 = small, 8-K = big, 7 = stake back.
-- • Solde Carré: once the double up series starts there is no Collect: the player keeps
--   going until a lower card, or until the stake reaches the max score (420), then it is collected.
--   A on the table, or an A drawn, wins.
-- =====================================================================

-- deal without joker; an open Solde Carré series must be finished first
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
  if found and g.sc_base is not null and g.sc_stake < max_score() then raise exception 'finish_double'; end if;
  if found then perform close_open_double(g); end if;
  sc := my_score(p_game);
  if sc >= max_score() then raise exception 'max_score'; end if;
  if sc < p_bet then raise exception 'not_enough_score'; end if;
  update machines set score = score - p_bet where user_id = me.id and game = p_game;
  d := array(select r*10+s from generate_series(2,14) r, generate_series(0,3) s order by gen_random_uuid());
  h := d[1:5];
  insert into games(user_id, deck, hand, bet, active, game) values (me.id, d[6:52], h, p_bet, true, p_game)
  on conflict (user_id) do update set deck = excluded.deck, hand = excluded.hand, bet = excluded.bet, active = true, game = excluded.game,
    last_win = 0, dbl_dealer = null, dbl_dealer2 = null, dbl_cards = null, dbl_stake = 0, dbl_count = 0,
    sc_base = null, sc_cards = null, sc_stake = 0, sc_paid = '{}';
  return jsonb_build_object('hand', h, 'bet', p_bet, 'rank', eval_hand(h), 'score', sc - p_bet);
end $$;

-- cash out: not in the middle of a Solde Carré series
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
    if g.sc_base is not null and g.sc_stake < max_score() then raise exception 'finish_double'; end if;
    perform close_open_double(g);
  end if;
  select score into sc from machines where user_id = me.id and game = p_game for update;
  if coalesce(sc, 0) <= 0 then raise exception 'nothing_to_cash'; end if;
  update machines set score = 0 where user_id = me.id and game = p_game;
  update profiles set credits = credits + sc where id = me.id;
  insert into credit_log(user_id, delta, reason) values (me.id, sc, 'Cash out from ' || case when p_game = 'wild' then 'Wild Deuce' else 'Solde Carré' end);
  return my_wallet();
end $$;

-- Wild Deuce double up: SMALL or BIG
create or replace function public.double_bet(p_pick text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; sc numeric; c int; r int; side text; res text; won numeric; cnt int;
begin
  if p_pick not in ('small', 'big') then raise exception 'bad_pick'; end if;
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.active or g.game <> 'wild' or g.last_win <= 0 then raise exception 'no_win_to_double'; end if;
  if g.dbl_count >= 5 then raise exception 'double_limit'; end if;
  sc := my_score('wild');
  if sc >= max_score() then raise exception 'max_score'; end if;
  c := rand_card(false);
  r := c / 10;
  side := case when r = 7 then 'seven' when r = 14 or r <= 6 then 'small' else 'big' end;
  if side = 'seven' then res := 'tie'; won := g.last_win;
  elsif side = p_pick then res := 'win'; won := g.last_win * 2;
  else res := 'lose'; won := 0; end if;
  cnt := g.dbl_count + case when res = 'win' then 1 else 0 end;
  update machines set score = score - g.last_win + won where user_id = g.user_id and game = 'wild' returning score into sc;
  update games set dbl_dealer = null, dbl_stake = 0, last_win = won, dbl_count = cnt where user_id = g.user_id;
  return jsonb_build_object('result', res, 'card', c, 'side', side, 'won', won, 'score', sc,
    'can_double', won > 0 and cnt < 5 and sc < max_score());
end $$;

-- Solde Carré: no joker, A wins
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
  b := rand_card(false);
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
  c := rand_card(false);
  rb := g.sc_base / 10;
  rc := c / 10;
  if rb = 14 or rc = 14 then res := 'win';          -- A on the table, or A drawn: win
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

-- collect only when the series reached the max score
create or replace function public.solde_collect() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; s numeric;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null then raise exception 'no_double'; end if;
  if g.sc_stake < max_score() then raise exception 'must_double'; end if;
  s := g.sc_stake;
  update machines set score = score + s where user_id = g.user_id and game = 'solde';
  update games set sc_base = null, sc_cards = null, sc_stake = 0, sc_paid = '{}', last_win = 0 where user_id = g.user_id returning * into g;
  return solde_state(g) || jsonb_build_object('collected', s);
end $$;

-- admin: every player's Total and the chips in each game
create or replace function public.admin_players() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'username', p.username, 'credits', p.credits, 'banned', p.banned, 'created_at', p.created_at,
      'wild', coalesce((select score from machines m where m.user_id = p.id and m.game = 'wild'), 0),
      'solde', coalesce((select score from machines m where m.user_id = p.id and m.game = 'solde'), 0))
    order by p.created_at desc) from (select * from profiles where not is_admin order by created_at desc limit 500) p), '[]'::jsonb);
end $$;

revoke all on function public.double_bet(text), public.admin_players() from public, anon;
grant execute on function public.double_bet(text), public.admin_players() to authenticated;
