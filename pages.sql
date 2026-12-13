-- Extra pages (a game etc.) shown in the top bar when the admin turns them ON.
-- Run once in Supabase → SQL Editor → New query → Run. Safe to run again.
create table if not exists public.pages (
  id         uuid primary key default gen_random_uuid(),
  title      text not null check (char_length(title) between 1 and 30),
  icon       text not null default '',
  url        text not null,
  enabled    boolean not null default false,
  sort       int not null default 0,
  created_at timestamptz not null default now()
);
alter table public.pages enable row level security;

grant select on public.pages to anon, authenticated;
grant insert, update, delete on public.pages to authenticated;
grant all on public.pages to service_role;

drop policy if exists "pages: read on or admin" on public.pages;
-- the "@wheels" row (wheels ON/OFF) is readable by everyone, so visitors know when the wheels are off
create policy "pages: read on or admin" on public.pages for select using (enabled or url = '@wheels' or public.is_admin());
drop policy if exists "pages: admin adds" on public.pages;
create policy "pages: admin adds" on public.pages for insert with check (public.is_admin());
drop policy if exists "pages: admin edits" on public.pages;
create policy "pages: admin edits" on public.pages for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists "pages: admin deletes" on public.pages;
create policy "pages: admin deletes" on public.pages for delete using (public.is_admin());

do $$ begin
  begin alter publication supabase_realtime add table public.pages; exception when duplicate_object then null; end;
end $$;
