-- Update 23 (POKER project, after upgrade-22.sql). Safe to run again.
-- Joker Luck: one count for all players (the count is not shown; one small line on the screen says how it works).
--   For every 150 chips played on Joker Luck by all players together, 100 chips come back.
--   When the count reaches 150, whatever the table and the double up did not give back in those 150
--   is paid as JOKER BONUS to the player whose bet reached 150. You can lose while another player wins it.
--   If a count gives back more than 100, the extra is taken off the next count (so it stays 100 in 150).
-- The double up goes back to its fixed odds: from a Flush or higher you win 35 in 100,
-- from a Straight or lower it is a random card (A-6 or 8-K, 46 in 100; a 7 is no win, no loss).

create table if not exists public.joker_pool (
  id int primary key default 1 check (id = 1),
  played numeric(16,4) not null default 0,   -- chips played in this count of 150
  back   numeric(16,4) not null default 0,   -- chips the table and double up gave back in this count
  paid_total numeric(16,4) not null default 0,
  last_winner text, last_amount numeric(16,4), last_at timestamptz
);
insert into public.joker_pool (id) values (1) on conflict do nothing;
alter table public.joker_pool enable row level security;
revoke all on public.joker_pool from anon, authenticated;

create or replace function public.joker_pot() returns numeric
language sql stable security definer set search_path = public as $$
  select greatest(0, round(played * 2 / 3 - back, 2)) from joker_pool where id = 1 $$;

-- a bet on Joker Luck: count it; at 150 pay the JOKER BONUS to this player
create or replace function public.joker_pool_bet(p_uid uuid, p_bet numeric) returns numeric
language plpgsql security definer set search_path = public as $$
declare p joker_pool; owed numeric; room numeric; paid numeric := 0;
begin
  select * into p from joker_pool where id = 1 for update;
  p.played := p.played + p_bet;
  if p.played >= 150 then
    owed := greatest(0, 100 - p.back);
    room := greatest(0, max_score() - coalesce((select score from machines where user_id = p_uid and game = 'wild'), 0));
    paid := floor(least(owed, room) * 100) / 100;
    if paid > 0 then
      update machines set score = score + paid where user_id = p_uid and game = 'wild';
      update joker_pool set paid_total = paid_total + paid, last_amount = paid, last_at = now(),
        last_winner = (select username from profiles where id = p_uid) where id = 1;
    end if;
    -- a new count starts: if this count gave back more than 100, the extra is taken off the next one;
    -- if the bonus could not be paid in full (score limit), the rest stays owed in the next one
    update joker_pool set played = p.played - 150, back = p.back + paid - 100 where id = 1;
  else
    update joker_pool set played = p.played where id = 1;
  end if;
  return paid;
end $$;

create or replace function public.joker_pool_back(p_amount numeric) returns void
language sql security definer set search_path = public as $$
  update joker_pool set back = back + p_amount where id = 1 $$;
revoke all on function public.joker_pool_bet(uuid, numeric), public.joker_pool_back(numeric) from public, anon, authenticated;

-- the double up number shown to the player (fixed odds again)
create or replace function public.joker_p(p_uid uuid) returns float
language sql stable security definer set search_path = public as $$
  select case when coalesce((select eval_hand(hand) from games where user_id = p_uid), 99) between 0 and 8 then 0.35 else 24.0 / 52 end $$;

create or replace function public.joker_state() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('pot', joker_pot(), 'played', played, 'last_winner', last_winner, 'last_amount', last_amount, 'last_at', last_at)
    from joker_pool where id = 1 $$;
revoke all on function public.joker_state() from public, anon;
grant execute on function public.joker_state() to authenticated;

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
    if x < 0.35 then
      c := (select v from unnest(array(select r2*10+s from generate_series(2,14) r2, generate_series(0,3) s
             where case when p_pick = 'small' then r2 = 14 or r2 <= 6 else r2 between 8 and 13 end)) v order by random() limit 1);
    elsif x < 0.35 + 4.0/52 then
      c := 70 + floor(random()*4)::int;
    else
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
  perform joker_pool_back(won - g.last_win);
  return jsonb_build_object('result', res, 'card', c, 'pick', p_pick, 'won', won, 'score', sc, 'hard', hard,
    'can_double', won > 0 and cnt < 5 and sc < max_score(), 'dbl_rate', joker_rate(g.user_id), 'joker_pot', joker_pot());
end $$;
revoke all on function public.double_mix(text) from public, anon;
grant execute on function public.double_mix(text) to authenticated;

do $$
declare src text; n text;
begin
  -- deal: count the bet in the pot, pay the JOKER BONUS when it reaches 150
  src := pg_get_functiondef('public.deal(numeric,text)'::regprocedure);
  if position('joker_pool_bet' in src) = 0 then
    n := replace(src, 'declare me public.profiles;', 'declare jb numeric := 0; me public.profiles;');
    n := replace(n, 'update machines set score = score - p_bet where user_id = me.id and game = p_game;',
      'update machines set score = score - p_bet where user_id = me.id and game = p_game; if p_game = ''wild'' then jb := joker_pool_bet(me.id, p_bet); end if;');
    n := replace(n, '''score'', sc - p_bet);', '''score'', my_score(p_game), ''joker_bonus'', jb, ''joker_pot'', joker_pot());');
    if position('jb := joker_pool_bet' in n) = 0 or position('''joker_bonus'', jb' in n) = 0 or position('declare jb numeric' in n) = 0 then raise exception 'deal: line not found'; end if;
    execute n;
  end if;
  -- draw: what the table pays counts as given back
  src := pg_get_functiondef('public.draw(boolean[])'::regprocedure);
  if position('joker_pool_back' in src) = 0 then
    n := replace(src, 'returning score into sc;', 'returning score into sc; if g.game = ''wild'' then perform joker_pool_back(win); end if;');
    n := replace(n, 'return jsonb_build_object(''dbl_rate'', joker_rate(g.user_id),', 'return jsonb_build_object(''dbl_rate'', joker_rate(g.user_id), ''joker_pot'', joker_pot(),');
    if position('perform joker_pool_back(win)' in n) = 0 or position('''joker_pot'', joker_pot()' in n) = 0 then raise exception 'draw: line not found'; end if;
    execute n;
  end if;
end $$;
