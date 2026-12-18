-- Update 20 (POKER project, after upgrade-19.sql). Safe to run again.
-- Solde Carré:
--  1. After a win the game goes straight into the double up, and the player can Collect right away
--     (no more "pick at least one card before Collect").
--  2. "Change card" gives an easy card (2, 3, Q, K or A) at least 25 times out of 100
--     (player wins the double up about 39 in 100). When he loses more it still goes up:
--     lost 150: 30, lost 200: 35, lost 250 or more: 40 (about 46 in 100).

create or replace function public.solde_must_open(g public.games) returns boolean
language sql stable security definer set search_path = public as $$ select false $$;

create or replace function public.solde_easy_rate(p_loss numeric) returns float
language sql immutable as $$
  select greatest(0.25, case when p_loss < 50 then 0.10 else least(0.40, 0.20 + floor((p_loss - 50) / 50) * 0.05) end) $$;
