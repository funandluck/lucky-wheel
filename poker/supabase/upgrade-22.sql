-- Update 22 (POKER project, after upgrade-21.sql). Safe to run again.
-- Joker Luck: about 100 chips back for every 150 chips played (from the table and the double up together).
-- The game counts, for each player, the chips he plays and the chips he gets back, in rounds of 150 chips.
-- The double up follows that count:
--   he got back less than he should (more than 3 chips under the 2 in 3 he should have): he wins the double up 70 times out of 100
--   about right (within 3 chips):                                           45 times out of 100
--   he got back more (more than 3 chips over):                              30 times out of 100
-- A 7 is still no win, no loss. Every double up shows the player his own number before he picks.

alter table public.machines add column if not exists jw numeric(16,4) not null default 0;   -- chips played in this round of 150
alter table public.machines add column if not exists jr numeric(16,4) not null default 0;   -- chips he got back in this round

create or replace function public.joker_p(p_uid uuid) returns float
language sql stable security definer set search_path = public as $$
  select case when d > 3 then 0.70 when d < -3 then 0.30 else 0.45 end
    from (select coalesce((select jw * 2 / 3 - jr from machines where user_id = p_uid and game = 'wild'), 0) d) t $$;
create or replace function public.joker_rate(p_uid uuid) returns int
language sql stable security definer set search_path = public as $$ select round(joker_p(p_uid) * 100)::int $$;
revoke all on function public.joker_p(uuid), public.joker_rate(uuid) from public, anon, authenticated;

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
  if x < p then              -- win: a card on the picked side
    c := (select v from unnest(array(select r2*10+s from generate_series(2,14) r2, generate_series(0,3) s
           where case when p_pick = 'small' then r2 = 14 or r2 <= 6 else r2 between 8 and 13 end)) v order by random() limit 1);
  elsif x < p + 4.0/52 then  -- a 7
    c := 70 + floor(random()*4)::int;
  else                       -- lost: a card on the other side
    c := (select v from unnest(array(select r2*10+s from generate_series(2,14) r2, generate_series(0,3) s
           where case when p_pick = 'small' then r2 between 8 and 13 else r2 = 14 or r2 <= 6 end)) v order by random() limit 1);
  end if;
  r := c / 10;
  if r = 7 then res := 'tie'; won := g.last_win;
  elsif (p_pick = 'small' and (r = 14 or r <= 6)) or (p_pick = 'big' and r between 8 and 13) then res := 'win'; won := g.last_win * 2;
  else res := 'lose'; won := 0; end if;
  cnt := g.dbl_count + case when res = 'win' then 1 else 0 end;
  update machines set score = score - g.last_win + won, jr = jr - g.last_win + won
   where user_id = g.user_id and game = 'wild' returning score into sc;
  update games set dbl_dealer = null, dbl_stake = 0, last_win = won, dbl_count = cnt where user_id = g.user_id;
  return jsonb_build_object('result', res, 'card', c, 'pick', p_pick, 'won', won, 'score', sc, 'hard', false,
    'can_double', won > 0 and cnt < 5 and sc < max_score(), 'dbl_rate', joker_rate(g.user_id));
end $$;
revoke all on function public.double_mix(text) from public, anon;
grant execute on function public.double_mix(text) to authenticated;

-- deal: count the bet (a new round starts every 150 chips); draw: count the win and tell the page the double up number
do $$
declare src text; n text;
begin
  src := pg_get_functiondef('public.deal(numeric,text)'::regprocedure);
  if position('jw = ' in src) = 0 then
    n := replace(src, 'update machines set score = score - p_bet where user_id = me.id and game = p_game;',
      'if p_game = ''wild'' then update machines set jw = case when jw >= 150 then 0 else jw end + p_bet, jr = case when jw >= 150 then 0 else jr end where user_id = me.id and game = ''wild''; end if; ' ||
      'update machines set score = score - p_bet where user_id = me.id and game = p_game;');
    if n = src then raise exception 'deal: line not found'; end if;
    execute n;
  end if;
  src := pg_get_functiondef('public.draw(boolean[])'::regprocedure);
  if position('jr = ' in src) = 0 then
    n := replace(src, 'on conflict (user_id, game) do update set score = machines.score + win returning score into sc;',
      'on conflict (user_id, game) do update set score = machines.score + win, jr = machines.jr + case when g.game = ''wild'' then win else 0 end returning score into sc;');
    if n = src then raise exception 'draw: line not found'; end if;
    n := replace(n, 'return jsonb_build_object(''hand'', h,', 'return jsonb_build_object(''dbl_rate'', joker_rate(g.user_id), ''hand'', h,');
    execute n;
  end if;
end $$;

-- the player's own double up number (used when the game is reopened in the middle of a double up)
create or replace function public.joker_my_rate() returns int
language sql stable security definer set search_path = public as $$ select joker_rate(auth.uid()) $$;
revoke all on function public.joker_my_rate() from public, anon;
grant execute on function public.joker_my_rate() to authenticated;
