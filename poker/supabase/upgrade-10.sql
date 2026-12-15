-- Update 10 (POKER project). Safe to run again.
-- Paytable (per 1 bet), both games: about 69% back to players, about 15% of players ahead after 50 hands.
-- Royal flush 500 · Straight flush 100 · Four of a kind 50 · Full house 10 · Flush 6
-- Straight 4 · Three of a kind 2 · Two pair 1
create or replace function public.pay(rk int) returns numeric language sql immutable as $$
  select case when rk < 0 then 0 else (array[0,500,0,0,0,100,50,10,6,4,2,1]::numeric[])[rk + 1] end
$$;
