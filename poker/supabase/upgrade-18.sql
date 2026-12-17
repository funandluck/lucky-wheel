-- Update 18 (POKER project, after upgrade-17.sql). Safe to run again.
-- Solde Carré double up fixes:
--  1. Real deck: a card already on the table in this double up can't come out again
--     (no more K♣ K♣ K♣ ... and no more Four of a kind made of copies).
--  2. "Same card" no longer repeats forever: when nothing on the picked side can lose
--     (for example K + SMALL, 2 + BIG, or an A on the table) the next card is simply a random card from the deck.
--  3. Change card: up to 2 times for EACH card (it starts again at 2 after every SMALL / BIG).
--     A changed card is an easy card (2, 3, Q, K or A) 10 times out of 100, otherwise 4 to J.
--  4. After 2 changes the player may Collect, even on the first card.
--  Overall the player still wins about 30 times out of 100 (as written on the screen).

alter table public.games add column if not exists sc_chg int not null default 0;

-- the cards still in the deck for this double up
create or replace function public.solde_deck(used int[]) returns int[]
language sql volatile set search_path = public as $$
  select coalesce(
    (select array_agg(v order by random()) from (select r*10+s v from generate_series(2,14) r, generate_series(0,3) s) t
      where not (v = any(coalesce(used, '{}')))),
    (select array_agg(r*10+s order by random()) from generate_series(2,14) r, generate_series(0,3) s)) $$;

create or replace function public.solde_pick_card2(base int, p_pick text, used int[]) returns int
language plpgsql volatile set search_path = public as $$
declare rb int := base / 10; d int[] := solde_deck(used); winset int[]; loseset int[]; tieset int[]; x float := random();
begin
  select array_agg(v) into winset from unnest(d) v
   where v/10 = 14 or rb = 14 or (v/10 <> rb and ((p_pick = 'big' and v/10 > rb) or (p_pick = 'small' and v/10 < rb)));
  select array_agg(v) into tieset from unnest(d) v where v/10 = rb and rb <> 14;
  select array_agg(v) into loseset from unnest(d) v
   where v/10 <> 14 and rb <> 14 and v/10 <> rb and not ((p_pick = 'big' and v/10 > rb) or (p_pick = 'small' and v/10 < rb));
  if loseset is null then return d[1]; end if;                       -- nothing can lose: a real random card
  if x < 0.05 and winset is not null then return winset[1]; end if;  -- the sets are already shuffled
  if x < 0.05 + coalesce(array_length(tieset, 1), 0)::float / array_length(d, 1) and tieset is not null then return tieset[1]; end if;
  return loseset[1];
end $$;
revoke all on function public.solde_deck(int[]), public.solde_pick_card2(int, text, int[]) from public, anon, authenticated;

create or replace function public.solde_must_open(g public.games) returns boolean
language sql stable security definer set search_path = public as $$
  select g.sc_base is not null and coalesce(array_length(g.sc_cards, 1), 0) < 2 and not solde_full(g) and coalesce(g.sc_chg, 0) < 2 $$;

create or replace function public.solde_state(g public.games) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('base', g.sc_base, 'cards', to_jsonb(coalesce(g.sc_cards, '{}')), 'stake', g.sc_stake,
    'score', my_score('solde'), 'can_next', g.sc_base is not null and not solde_full(g),
    'can_collect', g.sc_base is not null and not solde_must_open(g),
    'changes_left', greatest(0, 2 - coalesce(g.sc_chg, 0)),
    'bonus', (select jsonb_build_object('fh', fh, 'foak', foak) from bonus where id = 1)) $$;

create or replace function public.solde_change() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; d int[]; c int; n int;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null or g.game <> 'solde' then raise exception 'no_double'; end if;
  if coalesce(g.sc_chg, 0) >= 2 then raise exception 'no_changes_left'; end if;
  d := solde_deck(coalesce(g.sc_cards, '{}') || g.sc_base);
  if random() < 0.10 then
    c := (select v from unnest(d) v where v/10 in (2,3,12,13,14) limit 1);
  else
    c := (select v from unnest(d) v where v/10 between 4 and 11 limit 1);
  end if;
  c := coalesce(c, d[1]);
  n := coalesce(array_length(g.sc_cards, 1), 1);
  update games set sc_base = c,
                   sc_cards = coalesce(g.sc_cards[1:n-1], '{}') || c,
                   sc_chg = coalesce(g.sc_chg, 0) + 1
   where user_id = g.user_id returning * into g;
  return solde_state(g) || jsonb_build_object('changed', c);
end $$;
revoke all on function public.solde_change() from public, anon;
grant execute on function public.solde_change() to authenticated;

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
  update games set sc_base = b, sc_cards = array[b], sc_stake = g.last_win, sc_paid = '{}', sc_chg = 0, last_win = 0
   where user_id = g.user_id returning * into g;
  return solde_state(g);
end $$;

create or replace function public.solde_next(p_pick text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; c int; rb int; rc int; res text; cards int[]; rk int; paid text[]; won_bonus numeric := 0; kind text; amt numeric; st jsonb;
begin
  if p_pick not in ('small', 'big') then raise exception 'bad_pick'; end if;
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null or g.game <> 'solde' then raise exception 'no_double'; end if;
  if solde_full(g) then raise exception 'collect_first'; end if;
  c := solde_pick_card2(g.sc_base, p_pick, coalesce(g.sc_cards, '{}') || g.sc_base);
  rb := g.sc_base / 10;
  rc := c / 10;
  if rb = 14 or rc = 14 then res := 'win';
  elsif rc = rb then res := 'tie';
  elsif (p_pick = 'big' and rc > rb) or (p_pick = 'small' and rc < rb) then res := 'win';
  else res := 'lose'; end if;

  if res = 'lose' then
    update bonus set fh = fh + g.sc_stake * bonus_rate(), foak = foak + g.sc_stake * bonus_rate() where id = 1;
    update games set sc_base = null, sc_cards = null, sc_stake = 0, sc_paid = '{}', sc_chg = 0, last_win = 0 where user_id = g.user_id returning * into g;
    st := solde_state(g);
    return st || jsonb_build_object('result', 'lose', 'card', c, 'pick', p_pick, 'lost', true);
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
  update games set sc_base = c, sc_cards = cards, sc_paid = paid, sc_chg = 0,
                   sc_stake = case when res = 'win' then sc_stake * 2 else sc_stake end
   where user_id = g.user_id returning * into g;
  st := solde_state(g);
  return st || jsonb_build_object('result', res, 'card', c, 'pick', p_pick, 'bonus_won', won_bonus, 'bonus_kind', kind);
end $$;
