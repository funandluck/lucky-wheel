-- =====================================================================
-- GINGO (Christmas bingo) on Supabase: the same rules as the original
-- Node server, moved into the database so the game runs on GitHub Pages.
-- Run ONCE in the Lucky Wheel Supabase project → SQL Editor → Run.
-- Safe to run again. The admin is the same as the Lucky Wheel admin
-- (public.is_admin(), from supabase.sql).
-- =====================================================================
create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------- tables
create table if not exists public.gingo_settings (
  id           int primary key default 1 check (id = 1),
  whish        text not null default '',
  whish_name   text not null default '',
  auto_seconds int  not null default 0,
  card_seq     int  not null default 1000
);
insert into public.gingo_settings (id) values (1) on conflict do nothing;

create table if not exists public.gingo_games (
  no           int primary key,
  status       text not null default 'open' check (status in ('open','running','finished')),
  drawn        int[] not null default '{}',
  winners      jsonb not null default '[]',
  locked       jsonb,
  started_at   timestamptz,
  finished_at  timestamptz,
  last_draw_at timestamptz
);
insert into public.gingo_games (no) select 1 where not exists (select 1 from public.gingo_games);

create table if not exists public.gingo_orders (
  id          uuid primary key default gen_random_uuid(),
  token       text not null unique,
  code        text not null,
  game_no     int  not null,
  name        text not null,
  phone       text not null,
  cards       jsonb not null,           -- [{id, rows:[[..5]x5]}], 0 = FREE
  status      text not null default 'pending' check (status in ('pending','approved','rejected','expired')),
  created_at  timestamptz not null default now(),
  approved_at timestamptz
);
create index if not exists gingo_orders_game_idx  on public.gingo_orders (game_no, status);
create index if not exists gingo_orders_phone_idx on public.gingo_orders (phone, created_at desc);

-- live messages to every open screen (what the Node server sent over /events)
create table if not exists public.gingo_events (
  id         bigint generated always as identity primary key,
  kind       text not null,             -- 'state' | 'draw' | 'admin'
  payload    jsonb not null,
  created_at timestamptz not null default now()
);
create index if not exists gingo_events_time_idx on public.gingo_events (created_at);

alter table public.gingo_settings enable row level security;
alter table public.gingo_games    enable row level security;
alter table public.gingo_orders   enable row level security;
alter table public.gingo_events   enable row level security;
-- settings, games and orders: no direct access at all (only through the functions below)
revoke all on public.gingo_settings, public.gingo_games, public.gingo_orders from anon, authenticated;
grant select on public.gingo_events to anon, authenticated;
drop policy if exists "gingo events: anyone reads" on public.gingo_events;
create policy "gingo events: anyone reads" on public.gingo_events for select using (true);

do $$ begin
  begin alter publication supabase_realtime add table public.gingo_events; exception when duplicate_object then null; end;
end $$;

-- ---------------------------------------------------------------- helpers
-- fair random integer 0..n-1 (cryptographic, no bias)
create or replace function public.gingo_rand(n int) returns int
language plpgsql volatile set search_path = public, extensions as $$
declare x int; lim int := (16777216 / n) * n;
begin
  loop
    x := ('x' || encode(gen_random_bytes(3), 'hex'))::bit(24)::int;
    if x < lim then return x % n; end if;
  end loop;
end $$;

create or replace function public.gingo_ms(t timestamptz) returns bigint
language sql immutable as $$ select case when t is null then null else (extract(epoch from t) * 1000)::bigint end $$;

create or replace function public.gingo_r2(x numeric) returns float8
language sql immutable as $$ select (floor(x * 100 + 0.000000001) / 100)::float8 $$;

create or replace function public.gingo_hit(p_rows jsonb, p_drawn int[], r int, c int) returns boolean
language sql immutable as $$ select (p_rows->r->>c)::int = 0 or (p_rows->r->>c)::int = any(p_drawn) $$;

-- the winning pattern of one prize on one card, or null
create or replace function public.gingo_check(p_prize text, p_rows jsonb, p_drawn int[]) returns jsonb
language plpgsql immutable as $$
declare r int; c int; i int; ok boolean;
begin
  if p_prize = 'line' then
    for r in 0..4 loop                                   -- rows
      ok := true; for c in 0..4 loop if not gingo_hit(p_rows, p_drawn, r, c) then ok := false; exit; end if; end loop;
      if ok then return (select jsonb_agg(jsonb_build_array(r, k) order by k) from generate_series(0,4) k); end if;
    end loop;
    for c in 0..4 loop                                   -- columns
      ok := true; for r in 0..4 loop if not gingo_hit(p_rows, p_drawn, r, c) then ok := false; exit; end if; end loop;
      if ok then return (select jsonb_agg(jsonb_build_array(k, c) order by k) from generate_series(0,4) k); end if;
    end loop;
    ok := true; for i in 0..4 loop if not gingo_hit(p_rows, p_drawn, i, i) then ok := false; exit; end if; end loop;
    if ok then return (select jsonb_agg(jsonb_build_array(k, k) order by k) from generate_series(0,4) k); end if;
    ok := true; for i in 0..4 loop if not gingo_hit(p_rows, p_drawn, i, 4 - i) then ok := false; exit; end if; end loop;
    if ok then return (select jsonb_agg(jsonb_build_array(k, 4 - k) order by k) from generate_series(0,4) k); end if;
    return null;
  elsif p_prize = 'corners' then
    if gingo_hit(p_rows, p_drawn, 0, 0) and gingo_hit(p_rows, p_drawn, 0, 4) and gingo_hit(p_rows, p_drawn, 4, 0) and gingo_hit(p_rows, p_drawn, 4, 4)
      then return '[[0,0],[0,4],[4,0],[4,4]]'::jsonb; end if;
    return null;
  elsif p_prize = 'full' then
    for r in 0..4 loop for c in 0..4 loop if not gingo_hit(p_rows, p_drawn, r, c) then return null; end if; end loop; end loop;
    return '"all"'::jsonb;
  end if;
  return null;
end $$;

create or replace function public.gingo_current() returns public.gingo_games
language sql stable security definer set search_path = public as $$ select * from gingo_games order by no desc limit 1 $$;

create or replace function public.gingo_cards_sold(p_game int) returns int
language sql stable security definer set search_path = public as $$
  select coalesce(sum(jsonb_array_length(cards)), 0)::int from gingo_orders where game_no = p_game and status = 'approved' $$;

create or replace function public.gingo_prizes(g public.gingo_games) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare n int; pool numeric;
begin
  if g.locked is not null then return g.locked; end if;
  n := gingo_cards_sold(g.no); pool := n * 1;      -- 1$ a card
  return jsonb_build_object('cards', n, 'pool', pool::float8,
    'line', gingo_r2(pool * 0.10), 'corners', gingo_r2(pool * 0.20), 'full', gingo_r2(pool * 0.40), 'house', gingo_r2(pool * 0.30));
end $$;

create or replace function public.gingo_public_name(p text) returns text
language sql immutable as $$
  select case when array_length(a, 1) > 1 then a[1] || ' ' || left(a[array_length(a, 1)], 1) || '.' else a[1] end
  from (select regexp_split_to_array(trim(p), '\s+') a) s $$;

create or replace function public.gingo_mask_phone(p text) returns text
language sql immutable as $$
  select case when length(d) <= 4 then '****' else left(d, 2) || ' *** ' || right(d, 3) end
  from (select regexp_replace(p, '\D', '', 'g') d) s $$;

create or replace function public.gingo_public_winners(w jsonb) returns jsonb
language sql immutable as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'prize', e->'prize', 'number', e->'number', 'drawIndex', e->'drawIndex', 'total', e->'total', 'share', e->'share', 'at', e->'at',
    'winners', (select coalesce(jsonb_agg(jsonb_build_object('cardId', c->'cardId', 'name', gingo_public_name(c->>'name'),
                  'phone', gingo_mask_phone(c->>'phone'), 'pattern', c->'pattern') order by ci), '[]'::jsonb)
                from jsonb_array_elements(e->'cards') with ordinality as x(c, ci))
  ) order by ei), '[]'::jsonb)
  from jsonb_array_elements(w) with ordinality as y(e, ei) $$;

create or replace function public.gingo_public_state() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare g gingo_games := gingo_current(); s gingo_settings;
begin
  select * into s from gingo_settings where id = 1;
  return jsonb_build_object(
    'gameNo', g.no, 'status', g.status, 'price', 1, 'maxCards', 5,
    'shares', jsonb_build_object('line', 0.10, 'corners', 0.20, 'full', 0.40),
    'whish', s.whish, 'whishName', s.whish_name, 'autoSeconds', s.auto_seconds,
    'prizes', gingo_prizes(g), 'drawn', to_jsonb(g.drawn), 'winners', gingo_public_winners(g.winners),
    'awarded', (select coalesce(jsonb_agg(e->'prize'), '[]'::jsonb) from jsonb_array_elements(g.winners) e),
    'lastDrawAt', gingo_ms(coalesce(g.last_draw_at, g.started_at)),
    'serverTime', gingo_ms(clock_timestamp()));
end $$;

create or replace function public.gingo_emit(p_kind text, p_payload jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into gingo_events (kind, payload) values (p_kind, p_payload);
  delete from gingo_events where created_at < now() - interval '1 day';
end $$;

-- one random card: 5 columns (1-15, 16-30, …), FREE in the middle, stored as rows
create or replace function public.gingo_random_card() returns jsonb
language plpgsql volatile set search_path = public, extensions as $$
declare cols int[][] := '{}'; c int; col int[]; r int; rows jsonb := '[]'; rowj jsonb;
begin
  for c in 0..4 loop
    select array_agg(n) into col from (select n from generate_series(c * 15 + 1, c * 15 + 15) n order by gen_random_bytes(8) limit 5) t;
    cols := cols || array[col];
  end loop;
  cols[3][3] := 0;
  for r in 1..5 loop
    rowj := '[]';
    for c in 1..5 loop rowj := rowj || to_jsonb(cols[c][r]); end loop;
    rows := rows || jsonb_build_array(rowj);
  end loop;
  return rows;
end $$;

-- draw one number (the game row must be locked by the caller)
create or replace function public.gingo_do_draw(p_no int) returns int
language plpgsql security definer set search_path = public as $$
declare g gingo_games; rem int[]; num int; prize text; hits jsonb; total numeric; entry jsonb; neww jsonb := '[]';
        awarded text[]; o record; c jsonb; pat jsonb; nhit int;
begin
  select * into g from gingo_games where no = p_no;
  if g.status <> 'running' then raise exception 'اللعبة مش شغّالة'; end if;
  select array_agg(n order by n) into rem from generate_series(1, 75) n where not (n = any(g.drawn));
  if rem is null then raise exception 'خلصوا الأرقام'; end if;
  num := rem[1 + gingo_rand(array_length(rem, 1))];
  g.drawn := g.drawn || num;
  select coalesce(array_agg(e->>'prize'), '{}') into awarded from jsonb_array_elements(g.winners) e;
  foreach prize in array array['line', 'corners', 'full'] loop
    if prize = any(awarded) then continue; end if;
    hits := '[]';
    for o in select * from gingo_orders where game_no = g.no and status = 'approved' order by created_at, id loop
      for c in select * from jsonb_array_elements(o.cards) loop
        pat := gingo_check(prize, c->'rows', g.drawn);
        if pat is not null then
          hits := hits || jsonb_build_array(jsonb_build_object('cardId', c->'id', 'orderId', o.id, 'name', o.name, 'phone', o.phone, 'pattern', pat));
        end if;
      end loop;
    end loop;
    nhit := jsonb_array_length(hits);
    if nhit > 0 then
      total := (g.locked->>prize)::numeric;
      entry := jsonb_build_object('prize', prize, 'number', num, 'drawIndex', array_length(g.drawn, 1), 'total', total::float8,
                 'share', gingo_r2(total / nhit), 'cards', hits, 'at', gingo_ms(clock_timestamp()));
      g.winners := g.winners || jsonb_build_array(entry);
      neww := neww || jsonb_build_array(entry);
    end if;
  end loop;
  if exists (select 1 from jsonb_array_elements(g.winners) e where e->>'prize' = 'full') then
    g.status := 'finished'; g.finished_at := now();
  end if;
  update gingo_games set drawn = g.drawn, winners = g.winners, status = g.status, finished_at = g.finished_at, last_draw_at = clock_timestamp()
   where no = g.no;
  perform gingo_emit('draw', jsonb_build_object('number', num, 'drawIndex', array_length(g.drawn, 1),
    'newWinners', gingo_public_winners(neww), 'state', gingo_public_state()));
  return num;
end $$;

-- ---------------------------------------------------------------- for everyone
create or replace function public.gingo_state() returns jsonb
language sql stable security definer set search_path = public as $$ select gingo_public_state() $$;

create or replace function public.gingo_order(p_name text, p_phone text, p_count int, p_agree boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare g gingo_games; s gingo_settings; nm text; ph text; cards jsonb := '[]'; card jsonb; k text; used text[]; cid int; i int; tok text; cd text;
begin
  select * into g from gingo_games order by no desc limit 1 for update;   -- one order at a time: unique cards
  if g.status <> 'open' then raise exception 'البيع مسكّر هلّق، استنّى اللعبة الجاية'; end if;
  if not coalesce(p_agree, false) then raise exception 'لازم توافق عالشروط'; end if;
  nm := regexp_replace(trim(coalesce(p_name, '')), '\s+', ' ', 'g');
  ph := regexp_replace(coalesce(p_phone, ''), '[^\d+]', '', 'g');
  if length(nm) < 2 or length(nm) > 40 then raise exception 'اكتب اسمك (٢ لـ ٤٠ حرف)'; end if;
  if ph !~ '^\+?\d{7,15}$' then raise exception 'رقم الخليوي مش صحيح'; end if;
  if p_count is null or p_count < 1 or p_count > 5 then raise exception 'فيك تختار من ١ لـ 5 أوراق'; end if;
  if (select count(*) from gingo_orders where phone = ph and created_at > now() - interval '10 minutes') >= 10
     or (select count(*) from gingo_orders where created_at > now() - interval '1 minute') >= 120 then
    raise exception 'طلبات كتير، جرّب بعد شوي';
  end if;
  select coalesce(array_agg((select string_agg(v, ',') from jsonb_array_elements_text(jsonb_path_query_array(c->'rows', '$[*][*]')) v)), '{}')
    into used from gingo_orders o, jsonb_array_elements(o.cards) c where o.game_no = g.no;
  i := 0;
  while i < p_count loop
    card := gingo_random_card();
    k := (select string_agg(v, ',') from jsonb_array_elements_text(jsonb_path_query_array(card, '$[*][*]')) v);
    if k = any(used) then continue; end if;
    used := used || k;
    update gingo_settings set card_seq = card_seq + 1 where id = 1 returning card_seq into cid;
    cards := cards || jsonb_build_array(jsonb_build_object('id', cid, 'rows', card));
    i := i + 1;
  end loop;
  tok := encode(gen_random_bytes(24), 'hex');
  cd := 'G' || (10000 + gingo_rand(90000))::text;
  insert into gingo_orders (token, code, game_no, name, phone, cards) values (tok, cd, g.no, nm, ph, cards);
  select * into s from gingo_settings where id = 1;
  perform gingo_emit('admin', jsonb_build_object('type', 'order'));
  return jsonb_build_object('token', tok, 'code', cd, 'total', p_count, 'whish', s.whish, 'whishName', s.whish_name);
end $$;

create or replace function public.gingo_my(p_tokens text[]) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare g gingo_games := gingo_current(); res jsonb := '[]'; o record; wins jsonb; e jsonb; c jsonb; cur boolean;
begin
  for o in select * from gingo_orders where token = any(p_tokens[1:50]) order by created_at loop
    cur := (o.game_no = g.no); wins := '[]';
    if cur then
      for e in select * from jsonb_array_elements(g.winners) loop
        for c in select * from jsonb_array_elements(e->'cards') loop
          if c->>'orderId' = o.id::text then
            wins := wins || jsonb_build_array(jsonb_build_object('prize', e->'prize', 'cardId', c->'cardId', 'share', e->'share', 'pattern', c->'pattern'));
          end if;
        end loop;
      end loop;
    end if;
    res := res || jsonb_build_array(jsonb_build_object(
      'id', o.id, 'code', o.code, 'gameNo', o.game_no, 'status', o.status, 'count', jsonb_array_length(o.cards), 'total', jsonb_array_length(o.cards),
      'name', o.name, 'phone', o.phone, 'createdAt', gingo_ms(o.created_at),
      'cards', case when o.status = 'approved' then o.cards else '[]'::jsonb end,
      'wins', wins, 'current', cur,
      'marked', case when o.status = 'approved' and cur then to_jsonb(g.drawn) else '[]'::jsonb end));
  end loop;
  return jsonb_build_object('orders', res);
end $$;

-- automatic draw: every open screen calls this when the next draw is due; only one call draws
create or replace function public.gingo_tick() returns void
language plpgsql security definer set search_path = public as $$
declare g gingo_games; s int;
begin
  select auto_seconds into s from gingo_settings where id = 1;
  if s < 10 then return; end if;
  select * into g from gingo_games order by no desc limit 1 for update skip locked;
  if not found or g.status <> 'running' then return; end if;
  if clock_timestamp() < coalesce(g.last_draw_at, g.started_at) + make_interval(secs => s) - interval '300 milliseconds' then return; end if;
  perform gingo_do_draw(g.no);
end $$;

-- ---------------------------------------------------------------- admin
create or replace function public.gingo_admin_data() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare g gingo_games := gingo_current(); s gingo_settings;
begin
  select * into s from gingo_settings where id = 1;
  return jsonb_build_object(
    'state', gingo_public_state(),
    'settings', jsonb_build_object('whish', s.whish, 'whishName', s.whish_name, 'autoSeconds', s.auto_seconds),
    'winnersFull', g.winners,
    'orders', (select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'code', o.code, 'gameNo', o.game_no, 'name', o.name, 'phone', o.phone,
                 'count', jsonb_array_length(o.cards), 'total', jsonb_array_length(o.cards), 'status', o.status, 'createdAt', gingo_ms(o.created_at),
                 'cardIds', (select jsonb_agg(c->'id') from jsonb_array_elements(o.cards) c)) order by o.created_at desc), '[]'::jsonb)
               from gingo_orders o),
    'players', (with ord as (
                  select phone, (array_agg(name order by created_at desc))[1] as name, count(*) as orders,
                         sum(case when status = 'approved' then jsonb_array_length(cards) else 0 end) as cards
                  from gingo_orders group by phone),
                wins as (
                  select c->>'phone' as phone, gg.no, e->>'prize' as prize, (e->>'share')::numeric as share, c->'cardId' as card_id
                  from gingo_games gg, jsonb_array_elements(gg.winners) e, jsonb_array_elements(e->'cards') c)
                select coalesce(jsonb_agg(jsonb_build_object('name', ord.name, 'phone', ord.phone, 'orders', ord.orders, 'cards', ord.cards, 'paid', ord.cards,
                         'won', coalesce((select gingo_r2(sum(share)) from wins where wins.phone = ord.phone), 0),
                         'wins', coalesce((select jsonb_agg(jsonb_build_object('gameNo', no, 'prize', prize, 'amount', share::float8, 'cardId', card_id)) from wins where wins.phone = ord.phone), '[]'::jsonb))
                       order by coalesce((select sum(share) from wins where wins.phone = ord.phone), 0) desc, ord.cards desc), '[]'::jsonb)
                from ord),
    'history', (select coalesce(jsonb_agg(jsonb_build_object('no', h.no, 'startedAt', gingo_ms(h.started_at), 'finishedAt', gingo_ms(h.finished_at),
                  'prizes', h.locked, 'draws', coalesce(array_length(h.drawn, 1), 0),
                  'winners', (select coalesce(jsonb_agg(jsonb_build_object('prize', e->'prize', 'share', e->'share',
                                'names', (select jsonb_agg(c->'name') from jsonb_array_elements(e->'cards') c))), '[]'::jsonb)
                              from jsonb_array_elements(h.winners) e)) order by h.no desc), '[]'::jsonb)
                from gingo_games h where h.no < g.no));
end $$;

create or replace function public.gingo_admin(p_action text, p_body jsonb default '{}') returns jsonb
language plpgsql security definer set search_path = public as $$
declare g gingo_games; o gingo_orders; sec int;
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  if p_action = 'data' then return gingo_admin_data(); end if;
  select * into g from gingo_games order by no desc limit 1 for update;
  if p_action in ('approve', 'reject') then
    select * into o from gingo_orders where id = (p_body->>'orderId')::uuid;
    if not found then raise exception 'الطلب مش موجود'; end if;
    if o.game_no <> g.no or g.status <> 'open' then raise exception 'ما فيك تغيّر طلبات بعد ما تبلّش اللعبة'; end if;
    update gingo_orders set status = case when p_action = 'approve' then 'approved' else 'rejected' end, approved_at = now() where id = o.id;
  elsif p_action = 'start' then
    if g.status <> 'open' then raise exception 'اللعبة مش بحالة بيع'; end if;
    if gingo_cards_sold(g.no) < 1 then raise exception 'ما في ولا ورقة موافق عليها'; end if;
    update gingo_games set locked = gingo_prizes(g), status = 'running', started_at = now(), last_draw_at = now() where no = g.no;
    update gingo_orders set status = 'expired' where game_no = g.no and status = 'pending';
  elsif p_action = 'draw' then
    perform gingo_do_draw(g.no);
    return jsonb_build_object('ok', true);
  elsif p_action = 'auto' then
    sec := coalesce(round((p_body->>'seconds')::numeric), 0)::int;
    sec := case when sec = 0 then 0 else greatest(10, least(300, sec)) end;
    update gingo_settings set auto_seconds = sec where id = 1;
    if g.status = 'running' then update gingo_games set last_draw_at = now() where no = g.no; end if;
  elsif p_action = 'newgame' then
    if g.status = 'running' and not coalesce((p_body->>'force')::boolean, false) then raise exception 'اللعبة بعدها شغّالة'; end if;
    insert into gingo_games (no) values (g.no + 1);
  elsif p_action = 'settings' then
    update gingo_settings set whish = left(coalesce(p_body->>'whish', ''), 30), whish_name = left(coalesce(p_body->>'whishName', ''), 40) where id = 1;
  else
    raise exception 'not found';
  end if;
  perform gingo_emit('state', gingo_public_state());
  perform gingo_emit('admin', jsonb_build_object('type', p_action));
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- who may call what
revoke all on function public.gingo_rand(int), public.gingo_do_draw(int), public.gingo_emit(text, jsonb), public.gingo_admin_data(),
  public.gingo_current(), public.gingo_cards_sold(int), public.gingo_prizes(public.gingo_games), public.gingo_public_state(),
  public.gingo_random_card() from public, anon, authenticated;
grant execute on function public.gingo_state(), public.gingo_order(text, text, int, boolean), public.gingo_my(text[]), public.gingo_tick(),
  public.gingo_admin(text, jsonb) to anon, authenticated;
