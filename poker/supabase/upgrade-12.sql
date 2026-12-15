-- Update 12 (POKER project, after upgrade-11.sql). Safe to run again.
-- Solde Carré double up: no limit on how many times. It stops by itself and is collected
-- automatically as soon as Score + the amount on the table reaches 420 or more.
create or replace function public.solde_full(g public.games) returns boolean
language sql stable security definer set search_path = public as $$
  select g.sc_base is not null and my_score('solde') + g.sc_stake >= max_score() $$;

create or replace function public.solde_must_open(g public.games) returns boolean
language sql stable security definer set search_path = public as $$
  select g.sc_base is not null and coalesce(array_length(g.sc_cards, 1), 0) < 2 and not solde_full(g) $$;

create or replace function public.solde_state(g public.games) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('base', g.sc_base, 'cards', to_jsonb(coalesce(g.sc_cards, '{}')), 'stake', g.sc_stake,
    'score', my_score('solde'), 'can_next', g.sc_base is not null and not solde_full(g),
    'can_collect', g.sc_base is not null and not solde_must_open(g),
    'bonus', (select jsonb_build_object('fh', fh, 'foak', foak) from bonus where id = 1)) $$;

do $$
declare src text;
begin
  src := pg_get_functiondef('public.solde_next(text)'::regprocedure);
  src := replace(src, 'if g.sc_stake >= max_score() then raise exception ''collect_first''; end if;',
                      'if solde_full(g) then raise exception ''collect_first''; end if;');
  execute src;
end $$;
revoke all on function public.solde_full(public.games), public.solde_must_open(public.games) from public, anon, authenticated;
