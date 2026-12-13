-- =====================================================================
-- Wild Deuce Poker · Supabase database
-- Paste this whole file in Supabase → SQL Editor → Run (once).
-- Coins are for this game only and have no cash value.
-- =====================================================================

create extension if not exists pg_net;   -- used to send the admin push notification

-- ---------- Tables ---------------------------------------------------
create table if not exists public.profiles (
  id          uuid primary key references auth.users on delete cascade,
  username    text unique not null check (username ~ '^[a-z0-9_.]{3,20}$'),
  credits     numeric(16,4) not null default 0 check (credits >= 0),
  is_admin    boolean not null default false,
  banned      boolean not null default false,
  created_at  timestamptz not null default now()
);

create table if not exists public.deposits (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references public.profiles on delete cascade,
  amount      numeric(10,2) not null check (amount > 0),
  credits     numeric(16,4) not null check (credits > 0),
  whish_phone text not null,
  reference   text,
  status      text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at  timestamptz not null default now(),
  decided_at  timestamptz
);
create index if not exists deposits_status_idx on public.deposits(status, created_at desc);
create index if not exists deposits_user_idx on public.deposits(user_id, created_at desc);

create table if not exists public.credit_log (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references public.profiles on delete cascade,
  delta       numeric(16,4) not null,
  reason      text not null,
  created_at  timestamptz not null default now()
);

-- the hand being played (server-side, players can never read the deck)
create table if not exists public.games (
  user_id  uuid primary key references public.profiles on delete cascade,
  deck     int[] not null,
  hand     int[] not null,
  bet      numeric(6,2) not null,
  active   boolean not null default true
);

-- public settings shown on the top-up page
alter table public.games add column if not exists last_win  numeric(16,4) not null default 0;  -- win that can be doubled
alter table public.games add column if not exists dbl_dealer int;                         -- open double-up: dealer card
alter table public.games add column if not exists dbl_cards  int[];                       -- the 4 face-down cards
alter table public.games add column if not exists dbl_dealer2 int;                        -- dealer's lower card (shown)
alter table public.games add column if not exists dbl_stake  numeric(16,4) not null default 0;
alter table public.games add column if not exists dbl_count  int not null default 0;      -- doubles in a row (max 5)

create table if not exists public.settings (
  id                 int primary key default 1 check (id = 1),
  whish_number       text not null default '',
  whish_name         text not null default '',
  credits_per_dollar int  not null default 1000 check (credits_per_dollar > 0),
  min_amount         numeric(10,2) not null default 1,
  dealer_whatsapp    text not null default '',
  instructions       text not null default 'Send the amount with Whish Money to the number above, then fill in the form. Your coins are added as soon as the admin approves.'
);
insert into public.settings(id) values (1) on conflict do nothing;
alter table public.settings add column if not exists dealer_whatsapp text not null default '';

-- private settings (never readable by players)
create table if not exists public.secrets (
  id          int primary key default 1 check (id = 1),
  ntfy_topic  text not null default '',
  admin_url   text not null default ''
);
insert into public.secrets(id) values (1) on conflict do nothing;

-- ---------- New account → profile -----------------------------------
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles(id, username)
  values (new.id, lower(coalesce(new.raw_user_meta_data->>'username', split_part(new.email,'@',1))));
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute function public.handle_new_user();

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select is_admin from public.profiles where id = auth.uid()), false)
$$;

-- ---------- Row level security ---------------------------------------
alter table public.profiles   enable row level security;
alter table public.deposits   enable row level security;
alter table public.credit_log enable row level security;
alter table public.games      enable row level security;
alter table public.settings   enable row level security;
alter table public.secrets    enable row level security;

drop policy if exists "own or admin" on public.profiles;
create policy "own or admin" on public.profiles for select using (id = auth.uid() or public.is_admin());
drop policy if exists "own or admin" on public.deposits;
create policy "own or admin" on public.deposits for select using (user_id = auth.uid() or public.is_admin());
drop policy if exists "own or admin" on public.credit_log;
create policy "own or admin" on public.credit_log for select using (user_id = auth.uid() or public.is_admin());
drop policy if exists "anyone reads" on public.settings;
create policy "anyone reads" on public.settings for select using (true);
drop policy if exists "admin edits" on public.settings;
create policy "admin edits" on public.settings for update using (public.is_admin()) with check (public.is_admin());
-- games and secrets: no policies → only the functions below can touch them.

-- ---------- Poker engine ---------------------------------------------
-- card = rank*10 + suit (rank 2..14, suit 0♠ 1♥ 2♦ 3♣); joker = 0 (the only wild card)
-- result: 0 four deuces+joker, 1 natural royal, 2 four deuces, 3 wild royal,
-- 4 five of a kind, 5 straight flush, 6 four of a kind, 7 full house,
-- 8 flush, 9 straight, 10 three of a kind, 11 two pair, -1 nothing
create or replace function public.eval_hand(c int[]) returns int
language plpgsql immutable as $$
declare
  x int; r int; wild int := 0; deuces int := 0; joker boolean := false;
  ranks int[] := '{}'; suits int[] := '{}';
  a int; b int; flush boolean; dist boolean; straight boolean := false; royal boolean := false; s int; ok boolean;
begin
  foreach x in array c loop
    if x = 0 then joker := true; wild := wild + 1;
    else ranks := ranks || (x / 10); suits := suits || (x % 10);
    end if;
  end loop;
  select coalesce(max(n),0) into a from (select count(*) n from unnest(ranks) v group by v) t;
  select coalesce(n,0) into b from (select count(*) n from unnest(ranks) v group by v order by 1 desc offset 1 limit 1) t;
  b := coalesce(b,0);
  flush := (select count(distinct v) from unnest(suits) v) <= 1;
  dist  := a <= 1;
  if dist then
    for s in 1..10 loop
      ok := true;
      foreach r in array ranks loop
        if not ((r >= s and r <= s + 4) or (r = 14 and s = 1)) then ok := false; end if;
      end loop;
      if ok then straight := true; if s = 10 then royal := true; end if; end if;
    end loop;
  end if;
  if deuces = 4 and joker then return 0; end if;
  if wild = 0 and flush and royal then return 1; end if;
  if deuces = 4 then return 2; end if;
  if flush and royal then return 3; end if;
  if a + wild >= 5 then return 4; end if;
  if flush and straight then return 5; end if;
  if a + wild >= 4 then return 6; end if;
  if (a >= 3 and b >= 2) or (wild = 1 and a = 2 and b = 2) then return 7; end if;
  if flush then return 8; end if;
  if straight then return 9; end if;
  if a + wild >= 3 then return 10; end if;
  if wild = 0 and a = 2 and b = 2 then return 11; end if;
  return -1;
end $$;

-- fixed paytable, the same for every player and shown on screen (per 1 coin bet).
-- Joker is the only wild card (deuces are normal). Long-run return to players ≈ 39% (simulated, 150,000 hands).
-- Rows 0 and 2 (deuce hands) can't happen any more and pay 0.
drop function if exists public.pay(int);
create or replace function public.pay(rk int) returns numeric language sql immutable as $$
  select case when rk < 0 then 0 else (array[0,400,0,50,100,25,10,3.5,2.5,1.5,1,0.5]::numeric[])[rk + 1] end
$$;

create or replace function public.current_hand() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games;
begin
  select * into g from public.games where user_id = auth.uid() and active;
  if not found then return null; end if;
  return jsonb_build_object('hand', g.hand, 'bet', g.bet, 'rank', public.eval_hand(g.hand));
end $$;

create or replace function public.deal(p_bet numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me public.profiles; d int[]; h int[]; g public.games;
begin
  select * into me from public.profiles where id = auth.uid() for update;
  if not found then raise exception 'not_signed_in'; end if;
  if me.banned then raise exception 'account_blocked'; end if;
  if p_bet is null or p_bet not in (0.25, 0.5, 1, 2) then raise exception 'bad_bet'; end if;
  select * into g from public.games where user_id = me.id;
  if found and g.active then
    return jsonb_build_object('hand', g.hand, 'bet', g.bet, 'rank', public.eval_hand(g.hand), 'credits', me.credits, 'resumed', true);
  end if;
  if found and g.dbl_dealer is not null then          -- double-up left open: give the stake back
    update public.profiles set credits = credits + g.dbl_stake where id = me.id returning * into me;
  end if;
  if me.credits < p_bet then raise exception 'not_enough_credits'; end if;
  update public.profiles set credits = credits - p_bet where id = me.id;
  d := array(select v from unnest(array[0] || array(select r*10+s from generate_series(2,14) r, generate_series(0,3) s)) v order by gen_random_uuid());
  h := d[1:5];
  insert into public.games(user_id, deck, hand, bet, active) values (me.id, d[6:53], h, p_bet, true)
  on conflict (user_id) do update set deck = excluded.deck, hand = excluded.hand, bet = excluded.bet, active = true,
    last_win = 0, dbl_dealer = null, dbl_dealer2 = null, dbl_cards = null, dbl_stake = 0, dbl_count = 0;
  return jsonb_build_object('hand', h, 'bet', p_bet, 'rank', public.eval_hand(h), 'credits', me.credits - p_bet);
end $$;

create or replace function public.draw(p_held boolean[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; h int[]; i int; k int := 1; rk int; win numeric; cr numeric;
begin
  select * into g from public.games where user_id = auth.uid() and active for update;
  if not found then raise exception 'no_active_hand'; end if;
  h := g.hand;
  for i in 1..5 loop
    if not coalesce(p_held[i], false) then h[i] := g.deck[k]; k := k + 1; end if;
  end loop;
  rk  := public.eval_hand(h);
  win := public.pay(rk) * g.bet;
  update public.games set active = false, hand = h, last_win = win, dbl_count = 0 where user_id = g.user_id;
  update public.profiles set credits = credits + win where id = g.user_id returning credits into cr;
  return jsonb_build_object('hand', h, 'rank', rk, 'win', win, 'credits', cr);
end $$;

-- ---------- Double up ---------------------------------------------------
-- After a win: dealer shows a card, player picks 1 of 4 face-down cards.
-- The dealer draws 2 cards and keeps the higher one (both are shown).
-- Higher than the dealer = win doubled. Same rank or lower = win lost. Ace high, joker not used.
-- Player wins about 30% of doubles; the rule is written on screen.
create or replace function public.double_start() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; d int[]; cr numeric;
begin
  select * into g from public.games where user_id = auth.uid() for update;
  if not found or g.active then raise exception 'no_win_to_double'; end if;
  if g.dbl_dealer is not null then
    return jsonb_build_object('dealer', g.dbl_dealer, 'dealer2', g.dbl_dealer2, 'stake', g.dbl_stake,
      'credits', (select credits from public.profiles where id = g.user_id), 'round', g.dbl_count + 1);
  end if;
  if g.last_win <= 0 then raise exception 'no_win_to_double'; end if;
  if g.dbl_count >= 5 then raise exception 'double_limit'; end if;
  update public.profiles set credits = credits - g.last_win where id = g.user_id and credits >= g.last_win returning credits into cr;
  if not found then raise exception 'not_enough_credits'; end if;
  d := array(select r*10+s from generate_series(2,14) r, generate_series(0,3) s order by gen_random_uuid() limit 6);
  if d[2] / 10 > d[1] / 10 then d := array[d[2], d[1]] || d[3:6]; end if;   -- dealer keeps the higher card
  update public.games set dbl_dealer = d[1], dbl_dealer2 = d[2], dbl_cards = d[3:6], dbl_stake = g.last_win, last_win = 0 where user_id = g.user_id;
  return jsonb_build_object('dealer', d[1], 'dealer2', d[2], 'stake', g.last_win, 'credits', cr, 'round', g.dbl_count + 1);
end $$;

create or replace function public.double_pick(p_i int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; pc int; res text; won numeric; cr numeric; cnt int;
begin
  select * into g from public.games where user_id = auth.uid() for update;
  if not found or g.dbl_dealer is null then raise exception 'no_double'; end if;
  if p_i is null or p_i < 0 or p_i > 3 then raise exception 'bad_pick'; end if;
  pc := g.dbl_cards[p_i + 1];
  if pc / 10 > g.dbl_dealer / 10 then res := 'win'; won := g.dbl_stake * 2;
  elsif pc / 10 = g.dbl_dealer / 10 then res := 'tie'; won := 0;            -- dealer wins ties
  else res := 'lose'; won := 0; end if;
  cnt := g.dbl_count + case when res = 'win' then 1 else 0 end;
  update public.profiles set credits = credits + won where id = g.user_id returning credits into cr;
  update public.games set dbl_dealer = null, dbl_dealer2 = null, dbl_cards = null, dbl_stake = 0, last_win = won, dbl_count = cnt where user_id = g.user_id;
  return jsonb_build_object('result', res, 'pick', p_i, 'dealer', g.dbl_dealer, 'dealer2', g.dbl_dealer2, 'cards', g.dbl_cards,
    'won', won, 'credits', cr, 'can_double', won > 0 and cnt < 5);
end $$;

-- ---------- Top-up requests ------------------------------------------
create or replace function public.request_deposit(p_amount numeric, p_phone text, p_ref text) returns bigint
language plpgsql security definer set search_path = public as $$
declare st public.settings; me public.profiles; new_id bigint;
begin
  select * into me from public.profiles where id = auth.uid();
  if not found then raise exception 'not_signed_in'; end if;
  if me.banned then raise exception 'account_blocked'; end if;
  select * into st from public.settings where id = 1;
  if p_amount is null or p_amount < st.min_amount then raise exception 'amount_too_small'; end if;
  if length(regexp_replace(coalesce(p_phone,''), '\D', '', 'g')) < 7 then raise exception 'bad_phone'; end if;
  if (select count(*) from public.deposits where user_id = me.id and status = 'pending') >= 3 then
    raise exception 'too_many_pending';
  end if;
  insert into public.deposits(user_id, amount, credits, whish_phone, reference)
  values (me.id, round(p_amount, 2), round(p_amount * st.credits_per_dollar), trim(p_phone), nullif(trim(coalesce(p_ref,'')), ''))
  returning id into new_id;
  return new_id;
end $$;

-- push to the admin's phone through ntfy (works when the app is closed)
create or replace function public.notify_admin() returns trigger
language plpgsql security definer set search_path = public as $$
declare sc public.secrets; u text;
begin
  select * into sc from public.secrets where id = 1;
  if coalesce(sc.ntfy_topic, '') = '' then return new; end if;
  select username into u from public.profiles where id = new.user_id;
  begin
    perform net.http_post(
      url  := 'https://ntfy.sh',
      body := jsonb_build_object(
        'topic', sc.ntfy_topic,
        'title', 'New top-up request',
        'message', u || ' sent $' || new.amount || ' via Whish (' || new.whish_phone || ') → ' || new.credits || ' coins',
        'priority', 4,
        'tags', jsonb_build_array('moneybag'),
        'click', nullif(sc.admin_url, '')),
      headers := '{"Content-Type":"application/json"}'::jsonb);
  exception when others then null;  -- never block the request if the push fails
  end;
  return new;
end $$;

drop trigger if exists deposits_notify on public.deposits;
create trigger deposits_notify after insert on public.deposits
for each row execute function public.notify_admin();

-- ---------- Admin actions --------------------------------------------
create or replace function public.admin_decide(p_id bigint, p_approve boolean, p_credits numeric default null) returns void
language plpgsql security definer set search_path = public as $$
declare d public.deposits; c numeric;
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  select * into d from public.deposits where id = p_id for update;
  if not found or d.status <> 'pending' then raise exception 'already_decided'; end if;
  if p_approve then
    c := coalesce(p_credits, d.credits);
    if c <= 0 then raise exception 'bad_amount'; end if;
    update public.deposits set status = 'approved', credits = c, decided_at = now() where id = p_id;
    update public.profiles set credits = credits + c where id = d.user_id;
    insert into public.credit_log(user_id, delta, reason) values (d.user_id, c, 'Whish top-up #' || p_id);
  else
    update public.deposits set status = 'rejected', decided_at = now() where id = p_id;
  end if;
end $$;

create or replace function public.admin_adjust(p_user uuid, p_delta numeric, p_reason text) returns numeric
language plpgsql security definer set search_path = public as $$
declare before numeric; after numeric;
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  select credits into before from public.profiles where id = p_user for update;
  if not found then raise exception 'no_user'; end if;
  after := greatest(0, before + p_delta);
  update public.profiles set credits = after where id = p_user;
  insert into public.credit_log(user_id, delta, reason) values (p_user, after - before, coalesce(nullif(p_reason,''), 'Admin adjustment'));
  return after;
end $$;

create or replace function public.admin_set_banned(p_user uuid, p_banned boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  update public.profiles set banned = p_banned where id = p_user;
end $$;

create or replace function public.admin_get_secrets() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  return (select jsonb_build_object('ntfy_topic', ntfy_topic, 'admin_url', admin_url) from public.secrets where id = 1);
end $$;

create or replace function public.admin_set_secrets(p_topic text, p_admin_url text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  update public.secrets set ntfy_topic = trim(coalesce(p_topic,'')), admin_url = trim(coalesce(p_admin_url,'')) where id = 1;
end $$;

create or replace function public.admin_stats() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  return jsonb_build_object(
    'players',  (select count(*) from public.profiles where not is_admin),
    'pending',  (select count(*) from public.deposits where status = 'pending'),
    'credits',  (select coalesce(sum(credits),0) from public.profiles where not is_admin),
    'today_usd',(select coalesce(sum(amount),0) from public.deposits where status = 'approved' and decided_at::date = current_date));
end $$;

-- ---------- Who may call what ----------------------------------------
revoke all on function public.deal(numeric), public.draw(boolean[]), public.double_start(), public.double_pick(int), public.current_hand(), public.request_deposit(numeric,text,text),
  public.admin_decide(bigint,boolean,numeric), public.admin_adjust(uuid,numeric,text), public.admin_set_banned(uuid,boolean),
  public.admin_get_secrets(), public.admin_set_secrets(text,text), public.admin_stats(), public.handle_new_user(), public.notify_admin()
  from public, anon;
grant execute on function public.deal(numeric), public.draw(boolean[]), public.double_start(), public.double_pick(int), public.current_hand(), public.request_deposit(numeric,text,text),
  public.admin_decide(bigint,boolean,numeric), public.admin_adjust(uuid,numeric,text), public.admin_set_banned(uuid,boolean),
  public.admin_get_secrets(), public.admin_set_secrets(text,text), public.admin_stats()
  to authenticated;
revoke insert, update, delete on public.profiles, public.deposits, public.credit_log, public.games, public.secrets from anon, authenticated;
revoke insert, delete on public.settings from anon, authenticated;
revoke update on public.settings from anon;
grant usage on schema public to anon, authenticated;
grant select on public.profiles, public.deposits, public.credit_log, public.settings to authenticated;
grant select on public.settings to anon;
grant update on public.settings to authenticated;   -- row policy limits it to the admin

-- ---------- After you sign up your own account in the app, make it admin:
-- update public.profiles set is_admin = true where username = 'your_username';

-- ---------- Two games (Wild Deuce + Solde Carré): after this file, run upgrade-2games.sql.
