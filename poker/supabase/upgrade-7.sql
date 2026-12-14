-- Update 7 (POKER project, after upgrade-6.sql). Safe to run again.
-- Wild Deuce double up (flipping card, no dealer card), hard: 7 out of 10 are lost.
--   SMALL wins on A, 2, 3, 4      BIG wins on 10, J, Q, K      5 to 9: lost.
-- A real random card from a full 52-card deck: 16 winning cards out of 52 = about 31 wins in 100.
create or replace function public.double_sb(p_pick text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; sc numeric; c int; r int; res text; won numeric; cnt int;
begin
  if p_pick not in ('small', 'big') then raise exception 'bad_pick'; end if;
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.active or g.game <> 'wild' or g.last_win <= 0 then raise exception 'no_win_to_double'; end if;
  if g.dbl_count >= 5 then raise exception 'double_limit'; end if;
  sc := my_score('wild');
  if sc >= max_score() then raise exception 'max_score'; end if;
  c := rand_card(false);
  r := c / 10;
  if (p_pick = 'small' and (r = 14 or r between 2 and 4)) or (p_pick = 'big' and r between 10 and 13) then res := 'win'; won := g.last_win * 2;
  else res := 'lose'; won := 0; end if;
  cnt := g.dbl_count + case when res = 'win' then 1 else 0 end;
  update machines set score = score - g.last_win + won where user_id = g.user_id and game = 'wild' returning score into sc;
  update games set dbl_dealer = null, dbl_stake = 0, last_win = won, dbl_count = cnt where user_id = g.user_id;
  return jsonb_build_object('result', res, 'card', c, 'pick', p_pick, 'won', won, 'score', sc,
    'can_double', won > 0 and cnt < 5 and sc < max_score());
end $$;
revoke all on function public.double_sb(text) from public, anon;
grant execute on function public.double_sb(text) to authenticated;
