-- Update 13 (POKER project, after upgrade-12.sql). Safe to run again.
-- Solde Carré double up made hard: the player wins about 30 times out of 100 (the win share is set to 25%;
-- with the A and same-value rules it comes out at about 30%)
-- (written on the screen under the SMALL / BIG buttons). Same rules for which card wins:
-- BIG = higher than the card on the table, SMALL = lower, same value = nothing changes, A wins.
create or replace function public.solde_pick_card(base int, p_pick text) returns int
language plpgsql volatile set search_path = public as $$
declare rb int := base / 10; x float := random(); winset int[]; loseset int[]; tieset int[];
begin
  select array_agg(v) into winset from (select r*10+s v, r from generate_series(2,14) r, generate_series(0,3) s) t
   where r = 14 or rb = 14 or (r <> rb and ((p_pick = 'big' and r > rb) or (p_pick = 'small' and r < rb)));
  select array_agg(v) into tieset from (select r*10+s v, r from generate_series(2,14) r, generate_series(0,3) s) t
   where r = rb and rb <> 14;
  select array_agg(v) into loseset from (select r*10+s v, r from generate_series(2,14) r, generate_series(0,3) s) t
   where r <> 14 and rb <> 14 and r <> rb and not ((p_pick = 'big' and r > rb) or (p_pick = 'small' and r < rb));
  if x < 0.25 or loseset is null then
    if winset is not null and (x < 0.25 or tieset is null) then return winset[1 + floor(random() * array_length(winset, 1))::int]; end if;
  end if;
  if x < 0.25 + 4.0/52 and tieset is not null then return tieset[1 + floor(random() * array_length(tieset, 1))::int]; end if;
  if loseset is not null then return loseset[1 + floor(random() * array_length(loseset, 1))::int]; end if;
  if tieset is not null then return tieset[1 + floor(random() * array_length(tieset, 1))::int]; end if;
  return winset[1 + floor(random() * array_length(winset, 1))::int];
end $$;
revoke all on function public.solde_pick_card(int, text) from public, anon, authenticated;

do $$
declare src text;
begin
  src := pg_get_functiondef('public.solde_next(text)'::regprocedure);
  src := replace(src, '  c := rand_card(false);', '  c := solde_pick_card(g.sc_base, p_pick);');
  execute src;
end $$;
