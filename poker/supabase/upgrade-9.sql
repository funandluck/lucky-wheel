-- Update 9 (POKER project). Safe to run again.
-- New paytable (per 1 bet), the same in both games:
-- Royal flush 150 · Straight flush 25 · Four of a kind 4 · Full house 3 · Flush 2.5
-- Straight 2 · Three of a kind 1.5 · Two pair 1
create or replace function public.pay(rk int) returns numeric language sql immutable as $$
  select case when rk < 0 then 0 else (array[0,150,0,0,0,25,4,3,2.5,2,1.5,1]::numeric[])[rk + 1] end
$$;
