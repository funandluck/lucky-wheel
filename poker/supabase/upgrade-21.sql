-- Update 21 (POKER project, after upgrade-20.sql). Safe to run again.
-- Solde Carré double up:
--  1. When the 5 places are full, a new row starts: the last card is shown first and the other 4 are closed again
--     (a new deck for that row). The Full house / Four of a kind bonus is checked on each full row of 5.
--  2. Change card: 2 times for each card in the first row, then 1 time for each card in the next rows.

alter table public.games add column if not exists sc_set int not null default 0;

create or replace function public.solde_state(g public.games) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('base', g.sc_base, 'cards', to_jsonb(coalesce(g.sc_cards, '{}')), 'stake', g.sc_stake,
    'score', my_score('solde'), 'can_next', g.sc_base is not null and not solde_full(g),
    'can_collect', g.sc_base is not null and not solde_must_open(g),
    'changes_left', greatest(0, (case when coalesce(g.sc_set, 0) = 0 then 2 else 1 end) - coalesce(g.sc_chg, 0)), 'row', coalesce(g.sc_set, 0),
    'win_rate', solde_win_rate(solde_easy_rate(solde_loss(g.user_id))),
    'bonus', (select jsonb_build_object('fh', fh, 'foak', foak) from bonus where id = 1)) $$;

create or replace function public.solde_change() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; d int[]; c int; n int; easy float;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null or g.game <> 'solde' then raise exception 'no_double'; end if;
  if coalesce(g.sc_chg, 0) >= (case when coalesce(g.sc_set, 0) = 0 then 2 else 1 end) then raise exception 'no_changes_left'; end if;
  perform solde_touch(g.user_id);
  easy := solde_easy_rate(solde_loss(g.user_id));
  d := solde_deck(coalesce(g.sc_cards, '{}') || g.sc_base);
  if random() < easy then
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
  update games set sc_base = b, sc_cards = array[b], sc_stake = g.last_win, sc_paid = '{}', sc_chg = 0, sc_set = 0, last_win = 0
   where user_id = g.user_id returning * into g;
  return solde_state(g);
end $$;

create or replace function public.solde_next(p_pick text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare full5 int[]; g public.games; c int; rb int; rc int; res text; cards int[]; rk int; paid text[]; won_bonus numeric := 0; kind text; amt numeric; st jsonb;
begin
  if p_pick not in ('small', 'big') then raise exception 'bad_pick'; end if;
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null or g.game <> 'solde' then raise exception 'no_double'; end if;
  if solde_full(g) then raise exception 'collect_first'; end if;
  perform solde_touch(g.user_id);
  c := solde_pick_card2(g.sc_base, p_pick, coalesce(g.sc_cards, '{}') || g.sc_base);
  rb := g.sc_base / 10;
  rc := c / 10;
  if rb = 14 or rc = 14 then res := 'win';
  elsif rc = rb then res := 'tie';
  elsif (p_pick = 'big' and rc > rb) or (p_pick = 'small' and rc < rb) then res := 'win';
  else res := 'lose'; end if;

  if res = 'lose' then
    update bonus set fh = fh + g.sc_stake * bonus_rate(), foak = foak + g.sc_stake * bonus_rate() where id = 1;
    update games set sc_base = null, sc_cards = null, sc_stake = 0, sc_paid = '{}', sc_chg = 0, sc_set = 0, last_win = 0 where user_id = g.user_id returning * into g;
    st := solde_state(g);
    return st || jsonb_build_object('result', 'lose', 'card', c, 'pick', p_pick, 'lost', true);
  end if;

  cards := coalesce(g.sc_cards, '{}') || c;
  paid := g.sc_paid;
  if array_length(cards, 1) >= 5 then
    cards := cards[array_length(cards, 1) - 4 : array_length(cards, 1)];
    full5 := cards;                                   -- the row of 5 is full
    rk := eval_hand(cards);
    kind := case when rk in (0, 2, 4, 6) then 'foak' when rk = 7 then 'fh' end;
    if kind is not null and not (kind = any(paid)) then
      if kind = 'foak' then select foak into amt from bonus where id = 1 for update; update bonus set foak = 5 where id = 1;
      else select fh into amt from bonus where id = 1 for update; update bonus set fh = 5 where id = 1; end if;
      won_bonus := amt; paid := paid || kind;
      update machines set score = score + amt where user_id = g.user_id and game = 'solde';
    end if;
  end if;
  if full5 is not null then cards := array[c]; end if;   -- new row: this card first, 4 closed
  update games set sc_base = c, sc_cards = cards, sc_paid = paid, sc_chg = 0,
                   sc_set = coalesce(sc_set, 0) + case when full5 is not null then 1 else 0 end,
                   sc_stake = case when res = 'win' then sc_stake * 2 else sc_stake end
   where user_id = g.user_id returning * into g;
  st := solde_state(g);
  return st || jsonb_build_object('result', res, 'card', c, 'pick', p_pick, 'bonus_won', won_bonus, 'bonus_kind', kind, 'row_full', to_jsonb(full5));
end $$;
