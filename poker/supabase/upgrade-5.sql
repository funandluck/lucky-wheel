-- Update 5 (POKER project, after upgrade-4.sql). Safe to run again.
-- Wild Deuce double up: the dealer card is open and a card flips fast.
-- The player stops it with SMALL or BIG:
--   SMALL wins if the stopped card is lower than the dealer card,
--   BIG   wins if it is higher. Same value = stake back. Otherwise lost.
create or replace function public.double_stop_pick(p_pick text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; pc int; rp int; rd int; res text; won numeric; sc numeric; cnt int;
begin
  if p_pick not in ('small', 'big') then raise exception 'bad_pick'; end if;
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.dbl_dealer is null or g.game <> 'wild' then raise exception 'no_double'; end if;
  pc := rand_card(false, g.dbl_dealer);
  rp := pc / 10; rd := g.dbl_dealer / 10;
  if rp = rd then res := 'tie'; won := g.dbl_stake;
  elsif (p_pick = 'big' and rp > rd) or (p_pick = 'small' and rp < rd) then res := 'win'; won := g.dbl_stake * 2;
  else res := 'lose'; won := 0; end if;
  cnt := g.dbl_count + case when res = 'win' then 1 else 0 end;
  update machines set score = score + won where user_id = g.user_id and game = 'wild' returning score into sc;
  update games set dbl_dealer = null, dbl_stake = 0, last_win = won, dbl_count = cnt where user_id = g.user_id;
  return jsonb_build_object('result', res, 'card', pc, 'dealer', g.dbl_dealer, 'pick', p_pick, 'won', won, 'score', sc,
    'can_double', won > 0 and cnt < 5 and sc < max_score());
end $$;
revoke all on function public.double_stop_pick(text) from public, anon;
grant execute on function public.double_stop_pick(text) to authenticated;
