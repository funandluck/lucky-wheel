-- Update 16 (POKER project, after upgrade-15.sql). Safe to run again.
-- Solde Carré double up: the player can change the card on the table up to 2 times per double up.
-- A changed card is an "easy" card (2, 3, Q, K or A) 30 times out of 100, otherwise 4 to J.
create or replace function public.solde_state(g public.games) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('base', g.sc_base, 'cards', to_jsonb(coalesce(g.sc_cards, '{}')), 'stake', g.sc_stake,
    'score', my_score('solde'), 'can_next', g.sc_base is not null and not solde_full(g),
    'can_collect', g.sc_base is not null and not solde_must_open(g),
    'changes_left', greatest(0, 2 - (select count(*) from unnest(coalesce(g.sc_paid, '{}')) x where x = 'chg')),
    'bonus', (select jsonb_build_object('fh', fh, 'foak', foak) from bonus where id = 1)) $$;

create or replace function public.solde_change() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; used int; c int; n int;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null or g.game <> 'solde' then raise exception 'no_double'; end if;
  used := (select count(*) from unnest(coalesce(g.sc_paid, '{}')) x where x = 'chg');
  if used >= 2 then raise exception 'no_changes_left'; end if;
  if random() < 0.30 then
    c := (select r*10+s from generate_series(2,14) r, generate_series(0,3) s where r in (2,3,12,13,14) order by random() limit 1);
  else
    c := (select r*10+s from generate_series(4,11) r, generate_series(0,3) s order by random() limit 1);
  end if;
  n := coalesce(array_length(g.sc_cards, 1), 1);
  update games set sc_base = c,
                   sc_cards = coalesce(g.sc_cards[1:n-1], '{}') || c,
                   sc_paid = coalesce(g.sc_paid, '{}') || 'chg'::text
   where user_id = g.user_id returning * into g;
  return solde_state(g) || jsonb_build_object('changed', c);
end $$;
revoke all on function public.solde_change() from public, anon;
grant execute on function public.solde_change() to authenticated;
