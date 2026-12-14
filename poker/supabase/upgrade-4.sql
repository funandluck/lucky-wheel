-- Update 4 (POKER project, after upgrade-3.sql). Safe to run again.
-- Solde Carré: after "Double up" the player must open at least one card (no going back on a bad card like a K).
-- Once a card is opened, Collect is allowed again.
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
