-- Couch Roach cloud error log (see lib/src/core/logging/cloud_log_sink.dart).
--
-- The app's *publishable* key can only INSERT here: RLS is on and there is no
-- select/update/delete policy, so the key baked into a build can add log rows
-- but never read or change them. Reading is done with the project's own access
-- (the dashboard, or Claude through the Supabase tools).
--
-- Apply once to the couch-roach Supabase project.

create table if not exists public.app_logs (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),  -- server receive time
  logged_at   timestamptz,                         -- when the app logged it
  level       text not null check (level in ('warn', 'error')),
  source      text,
  message     text not null check (char_length(message) <= 5000),
  stack       text check (stack is null or char_length(stack) <= 9000),
  machine     text,
  launch_id   text,
  platform    text
);

create index if not exists app_logs_created_at_idx
  on public.app_logs (created_at desc);
create index if not exists app_logs_launch_idx
  on public.app_logs (launch_id, logged_at);

alter table public.app_logs enable row level security;

drop policy if exists "app can insert logs" on public.app_logs;
create policy "app can insert logs" on public.app_logs
  for insert to anon with check (true);

-- Keep 30 days. pg_cron ships with Supabase.
create extension if not exists pg_cron;
select cron.schedule(
  'purge-app-logs',
  '17 4 * * *',
  $$delete from public.app_logs where created_at < now() - interval '30 days'$$
);
