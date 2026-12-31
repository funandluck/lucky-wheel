-- Update 24 (POKER project, after upgrade-23.sql). Safe to run again.
-- Joker Luck: one hidden count for all players, about 100 chips back for every 150 played.
-- Nothing extra is paid any more: the count only changes the DOUBLE UP for everyone playing right now:
--   all players together got back less than they should (more than 3 chips under): double up wins 70 in 100
--   about right (within 3 chips):                                                   45 in 100
--   they got back more (more than 3 chips over):                                    30 in 100
-- The cards of the hands are always random. A 7 in the double up is no win, no loss.
-- The page shows each player the real number before he picks.

-- a bet: count it; every 150 a new count starts, carrying what was over or under
create or replace function public.joker_pool_bet(p_uid uuid, p_bet numeric) returns numeric
language plpgsql security definer set search_path = public as $$
declare p joker_pool;
begin
  select * into p from joker_pool where id = 1 for update;
  p.played := p.played + p_bet;
  if p.played >= 150 then
    update joker_pool set played = p.played - 150, back = p.back - 100 where id = 1;
  else
    update joker_pool set played = p.played where id = 1;
  end if;
  return 0;
end $$;
revoke all on function public.joker_pool_bet(uuid, numeric) from public, anon, authenticated;

-- the double up chance now, from the shared count (the same for every player)
create or replace function public.joker_p(p_uid uuid) returns float
language sql stable security definer set search_path = public as $$
  select case when d > 3 then 0.70 when d < -3 then 0.30 else 0.45 end
    from (select coalesce((select played * 2 / 3 - back from joker_pool where id = 1), 0) d) t $$;

create or replace function public.double_mix(p_pick text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; sc numeric; c int; r int; res text; won numeric; cnt int; x float; p float;
begin
  if p_pick not in ('small', 'big') then raise exception 'bad_pick'; end if;
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.active or g.game <> 'wild' or g.last_win <= 0 then raise exception 'no_win_to_double'; end if;
  if g.dbl_count >= 5 then raise exception 'double_limit'; end if;
  sc := my_score('wild');
  if sc >= max_score() then raise exception 'max_score'; end if;
  p := joker_p(g.user_id);
  x := random();
  if x < p then
    c := (select v from unnest(array(select r2*10+s from generate_series(2,14) r2, generate_series(0,3) s
           where case when p_pick = 'small' then r2 = 14 or r2 <= 6 else r2 between 8 and 13 end)) v order by random() limit 1);
  elsif x < p + 4.0/52 then
    c := 70 + floor(random()*4)::int;
  else
    c := (select v from unnest(array(select r2*10+s from generate_series(2,14) r2, generate_series(0,3) s
           where case when p_pick = 'small' then r2 between 8 and 13 else r2 = 14 or r2 <= 6 end)) v order by random() limit 1);
  end if;
  r := c / 10;
  if r = 7 then res := 'tie'; won := g.last_win;
  elsif (p_pick = 'small' and (r = 14 or r <= 6)) or (p_pick = 'big' and r between 8 and 13) then res := 'win'; won := g.last_win * 2;
  else res := 'lose'; won := 0; end if;
  cnt := g.dbl_count + case when res = 'win' then 1 else 0 end;
  update machines set score = score - g.last_win + won where user_id = g.user_id and game = 'wild' returning score into sc;
  update games set dbl_dealer = null, dbl_stake = 0, last_win = won, dbl_count = cnt where user_id = g.user_id;
  perform joker_pool_back(won - g.last_win);
  return jsonb_build_object('result', res, 'card', c, 'pick', p_pick, 'won', won, 'score', sc, 'hard', false,
    'can_double', won > 0 and cnt < 5 and sc < max_score(), 'dbl_rate', joker_rate(g.user_id));
end $$;
revoke all on function public.double_mix(text) from public, anon;
grant execute on function public.double_mix(text) to authenticated;
