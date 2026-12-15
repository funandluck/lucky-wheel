-- Update 11 (POKER project). Safe to run again. Includes update 4.
-- Solde Carré double up: the player picks SMALL or BIG for the next card.
--   BIG wins if it is higher than the card on the table, SMALL wins if it is lower.
--   Same value: nothing changes. An A drawn, or an A on the table: win.
--   No Collect before the first card is opened; after a win (or same value) Collect is allowed.

create or replace function public.solde_must_open(g public.games) returns boolean
language sql immutable as $$ select g.sc_base is not null and coalesce(array_length(g.sc_cards, 1), 0) < 2 and g.sc_stake < 420 $$;

create or replace function public.solde_collect() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; s numeric;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null then raise exception 'no_double'; end if;
  if solde_must_open(g) then raise exception 'must_double'; end if;
  s := g.sc_stake;
  update machines set score = score + s where user_id = g.user_id and game = 'solde';
  update games set sc_base = null, sc_cards = null, sc_stake = 0, sc_paid = '{}', last_win = 0 where user_id = g.user_id returning * into g;
  return solde_state(g) || jsonb_build_object('collected', s);
end $$;

create or replace function public.solde_state(g public.games) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('base', g.sc_base, 'cards', to_jsonb(coalesce(g.sc_cards, '{}')), 'stake', g.sc_stake,
    'score', my_score('solde'), 'can_next', g.sc_base is not null and g.sc_stake < max_score(),
    'can_collect', g.sc_base is not null and not solde_must_open(g),
    'bonus', (select jsonb_build_object('fh', fh, 'foak', foak) from bonus where id = 1)) $$;

-- deal / cash out: only blocked while the first card of the double up is not opened yet
do $$
declare src text;
begin
  src := pg_get_functiondef('public.deal(numeric,text)'::regprocedure);
  src := replace(src, 'if found and g.sc_base is not null and g.sc_stake < max_score() then raise exception ''finish_double''; end if;',
                      'if found and solde_must_open(g) then raise exception ''finish_double''; end if;');
  execute src;
  src := pg_get_functiondef('public.cash_out(text)'::regprocedure);
  src := replace(src, 'if g.sc_base is not null and g.sc_stake < max_score() then raise exception ''finish_double''; end if;',
                      'if solde_must_open(g) then raise exception ''finish_double''; end if;');
  execute src;
end $$;
revoke all on function public.solde_must_open(public.games) from public, anon, authenticated;

drop function if exists public.solde_next();
create or replace function public.solde_next(p_pick text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; c int; rb int; rc int; res text; cards int[]; rk int; paid text[]; won_bonus numeric := 0; kind text; amt numeric; st jsonb;
begin
  if p_pick not in ('small', 'big') then raise exception 'bad_pick'; end if;
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null or g.game <> 'solde' then raise exception 'no_double'; end if;
  if g.sc_stake >= max_score() then raise exception 'collect_first'; end if;
  c := rand_card(false);
  rb := g.sc_base / 10;
  rc := c / 10;
  if rb = 14 or rc = 14 then res := 'win';
  elsif rc = rb then res := 'tie';
  elsif (p_pick = 'big' and rc > rb) or (p_pick = 'small' and rc < rb) then res := 'win';
  else res := 'lose'; end if;

  if res = 'lose' then
    update bonus set fh = fh + g.sc_stake * bonus_rate(), foak = foak + g.sc_stake * bonus_rate() where id = 1;
    update games set sc_base = null, sc_cards = null, sc_stake = 0, sc_paid = '{}', last_win = 0 where user_id = g.user_id returning * into g;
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
  update games set sc_base = c, sc_cards = cards, sc_paid = paid,
                   sc_stake = case when res = 'win' then sc_stake * 2 else sc_stake end
   where user_id = g.user_id returning * into g;
  st := solde_state(g);
  return st || jsonb_build_object('result', res, 'card', c, 'pick', p_pick, 'bonus_won', won_bonus, 'bonus_kind', kind);
end $$;
revoke all on function public.solde_next(text) from public, anon;
grant execute on function public.solde_next(text) to authenticated;
