-- =====================================================================
-- Lucky Wheel: admin notifications (run AFTER supabase.sql)
-- Before running, replace the 2 values marked >>> below:
--   YOUR-PROJECT  = your project id (from your Supabase URL: https://YOUR-PROJECT.supabase.co)
--   YOUR-SECRET   = the same HOOK_SECRET you put in Edge Functions → Secrets
-- =====================================================================

-- where the admin's phones/computers are registered for notifications
create table if not exists public.push_subs (
  endpoint text primary key,
  sub jsonb not null,
  created_at bigint not null default (extract(epoch from now()) * 1000)::bigint
);
alter table public.push_subs enable row level security;
drop policy if exists "push admin" on public.push_subs;
create policy "push admin" on public.push_subs for all using (public.is_admin()) with check (public.is_admin());
grant select, insert, update, delete on public.push_subs to authenticated;
grant select, insert, update, delete on public.push_subs, public.wheels, public.numbers, public.requests to service_role;

-- lets the database call the notify-admin function
create extension if not exists pg_net with schema extensions;

create or replace function public.notify_admin_new_request() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.source = 'site' and new.status = 'pending' then
    begin
      perform net.http_post(
        url     := 'https://YOUR-PROJECT.supabase.co/functions/v1/notify-admin',   -- >>> change YOUR-PROJECT
        body    := jsonb_build_object('record', to_jsonb(new)),
        headers := jsonb_build_object('Content-Type', 'application/json',
                                      'x-hook-secret', 'YOUR-SECRET')              -- >>> change YOUR-SECRET
      );
    exception when others then
      null;  -- a notification problem must never block a request
    end;
  end if;
  return new;
end $$;

drop trigger if exists on_new_request on public.requests;
create trigger on_new_request after insert on public.requests
  for each row execute function public.notify_admin_new_request();
