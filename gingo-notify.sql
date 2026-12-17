-- =====================================================================
-- GINGO: notification to the admin's phone for every new card order,
-- even when the app is closed. Run in the LUCKY WHEEL Supabase project,
-- after gingo.sql. Nothing to change in this file. Safe to run again.
-- Needs the Edge Function "notify-gingo" (supabase/functions/notify-gingo).
-- =====================================================================
create extension if not exists pg_net with schema extensions;
create extension if not exists pgcrypto with schema extensions;

-- the admin's phones registered for GINGO notifications (separate from the Lucky Wheel ones)
create table if not exists public.gingo_push_subs (
  endpoint   text primary key,
  sub        jsonb not null,
  created_at timestamptz not null default now()
);
alter table public.gingo_push_subs enable row level security;
revoke all on public.gingo_push_subs from anon, authenticated;
grant select, insert, update, delete on public.gingo_push_subs to service_role;

-- where to call, and a private key between the database and the function (made automatically)
alter table public.gingo_settings add column if not exists notify_url  text not null default '';
alter table public.gingo_settings add column if not exists site_url    text not null default '';
alter table public.gingo_settings add column if not exists hook_secret text not null default encode(extensions.gen_random_bytes(24), 'hex');
revoke all on public.gingo_settings from anon, authenticated;
grant select on public.gingo_settings, public.gingo_orders to service_role;

-- the GINGO admin page saves/removes this phone (admin only)
create or replace function public.gingo_push(p_action text, p_body jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  if p_action = 'save' then
    if coalesce(p_body->'sub'->>'endpoint', '') !~ '^https://' then raise exception 'bad subscription'; end if;
    insert into gingo_push_subs (endpoint, sub) values (p_body->'sub'->>'endpoint', p_body->'sub')
      on conflict (endpoint) do update set sub = excluded.sub;
    update gingo_settings set
      notify_url = case when coalesce(p_body->>'fnUrl', '') ~ '^https://[a-z0-9-]+\.supabase\.co/functions/v1/notify-gingo$' then p_body->>'fnUrl' else notify_url end,
      site_url   = case when coalesce(p_body->>'siteUrl', '') ~ '^https://' then left(p_body->>'siteUrl', 200) else site_url end
     where id = 1;
  elsif p_action = 'remove' then
    delete from gingo_push_subs where endpoint = p_body->>'endpoint';
  else
    raise exception 'not found';
  end if;
  return jsonb_build_object('ok', true, 'devices', (select count(*) from gingo_push_subs));
end $$;
revoke all on function public.gingo_push(text, jsonb) from public, anon;
grant execute on function public.gingo_push(text, jsonb) to authenticated;

-- every new order → call notify-gingo
create or replace function public.gingo_notify_new_order() returns trigger
language plpgsql security definer set search_path = public as $$
declare s gingo_settings;
begin
  select * into s from gingo_settings where id = 1;
  if new.status = 'pending' and coalesce(s.notify_url, '') <> '' and exists (select 1 from gingo_push_subs) then
    begin
      perform net.http_post(
        url     := s.notify_url,
        body    := jsonb_build_object('orderId', new.id),
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-hook-secret', s.hook_secret));
    exception when others then null;   -- a notification problem must never block an order
    end;
  end if;
  return new;
end $$;

drop trigger if exists gingo_on_new_order on public.gingo_orders;
create trigger gingo_on_new_order after insert on public.gingo_orders
  for each row execute function public.gingo_notify_new_order();
