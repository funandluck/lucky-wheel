-- Update 8 (POKER project, after upgrade-7.sql). Safe to run again.
-- Wild Deuce double up: a card flips, the player stops it with SMALL or BIG.
--   SMALL = A to 6, BIG = 8 to K, 7 = no win, no loss.
-- • Win from a Straight or lower: a real random card (about 50/50).
-- • Win from a Flush or higher: the player wins 25 times out of 100
--   (this is written on the screen under the buttons).
create or replace function public.double_mix(p_pick text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; sc numeric; c int; r int; rk int; hard boolean; res text; won numeric; cnt int; x float;
begin
  if p_pick not in ('small', 'big') then raise exception 'bad_pick'; end if;
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.active or g.game <> 'wild' or g.last_win <= 0 then raise exception 'no_win_to_double'; end if;
  if g.dbl_count >= 5 then raise exception 'double_limit'; end if;
  sc := my_score('wild');
  if sc >= max_score() then raise exception 'max_score'; end if;
  rk := eval_hand(g.hand);
  hard := rk between 0 and 8;                       -- Flush (8) or better
  if not hard then
    c := rand_card(false);
  else
    x := random();
    if x < 0.25 then        -- win: a card on the picked side
      c := (select v from unnest(array(select r2*10+s from generate_series(2,14) r2, generate_series(0,3) s
             where case when p_pick = 'small' then r2 = 14 or r2 <= 6 else r2 between 8 and 13 end)) v order by random() limit 1);
    elsif x < 0.25 + 4.0/52 then   -- a 7
      c := 70 + floor(random()*4)::int;
    else                     -- lost: a card on the other side
      c := (select v from unnest(array(select r2*10+s from generate_series(2,14) r2, generate_series(0,3) s
             where case when p_pick = 'small' then r2 between 8 and 13 else r2 = 14 or r2 <= 6 end)) v order by random() limit 1);
    end if;
  end if;
  r := c / 10;
  if r = 7 then res := 'tie'; won := g.last_win;
  elsif (p_pick = 'small' and (r = 14 or r <= 6)) or (p_pick = 'big' and r between 8 and 13) then res := 'win'; won := g.last_win * 2;
  else res := 'lose'; won := 0; end if;
  cnt := g.dbl_count + case when res = 'win' then 1 else 0 end;
  update machines set score = score - g.last_win + won where user_id = g.user_id and game = 'wild' returning score into sc;
  update games set dbl_dealer = null, dbl_stake = 0, last_win = won, dbl_count = cnt where user_id = g.user_id;
  return jsonb_build_object('result', res, 'card', c, 'pick', p_pick, 'won', won, 'score', sc, 'hard', hard,
    'can_double', won > 0 and cnt < 5 and sc < max_score());
end $$;
revoke all on function public.double_mix(text) from public, anon;
grant execute on function public.double_mix(text) to authenticated;
