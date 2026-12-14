-- Update 6 (POKER project, after upgrade-5.sql). Safe to run again.
-- Wild Deuce double up, no dealer card: a card flips fast and the player stops it with SMALL or BIG.
--   SMALL wins on 2, 3, 4      BIG wins on Q, K, A      5 to J: lost.
-- A real random card from a full 52-card deck: about 23 wins in 100 (12 cards out of 52).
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
  if (p_pick = 'small' and r between 2 and 4) or (p_pick = 'big' and r between 12 and 14) then res := 'win'; won := g.last_win * 2;
  else res := 'lose'; won := 0; end if;
  cnt := g.dbl_count + case when res = 'win' then 1 else 0 end;
  update machines set score = score - g.last_win + won where user_id = g.user_id and game = 'wild' returning score into sc;
  update games set dbl_dealer = null, dbl_stake = 0, last_win = won, dbl_count = cnt where user_id = g.user_id;
  return jsonb_build_object('result', res, 'card', c, 'pick', p_pick, 'won', won, 'score', sc,
    'can_double', won > 0 and cnt < 5 and sc < max_score());
end $$;
revoke all on function public.double_sb(text) from public, anon;
grant execute on function public.double_sb(text) to authenticated;
