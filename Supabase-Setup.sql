-- ЛУПИК: база для аккаунтов (Supabase, бесплатный тариф).
--
-- ЧТО ДЕЛАТЬ (один раз, ничего не ломается, если нажать повторно):
--   1. Открой свой проект «lupik» на supabase.com.
--   2. Слева «SQL Editor», потом «New query».
--   3. Вставь сюда ВЕСЬ этот файл и нажми «Run». Внизу должно написаться «Success».
--
-- ПЕРЕД ЭТИМ ничего менять не нужно: вход в программе идёт по настоящей почте и паролю,
-- ник это просто имя в программе. Письмо с подтверждением уходит на почту человека
-- (для этого в Supabase настроена своя отправка писем, раздел Authentication, Emails).
--
-- ПОСЛЕ ТОГО как создашь оба аккаунта (свой и Руслана): там же в Authentication
-- выключи «Allow new users to sign up». Тогда никто чужой аккаунт не заведёт, даже
-- зная адрес проекта. Первый созданный аккаунт сам становится админом.
--
-- СЕКРЕТНЫЕ КЛЮЧИ (secret / service_role) и пароль от базы НЕ нужны и в чат не присылаются.
-- Программе хватает адреса проекта и «Publishable key».

-- ───────────── таблица профилей ─────────────
create table if not exists public.profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  nick         text not null,
  role         text not null default 'user' check (role in ('admin', 'user')),
  faction      text,
  levels       jsonb not null default '{}'::jsonb,
  avatar_kind  text not null default 'emb'  check (avatar_kind in ('emb', 'img')),
  avatar_img   text check (avatar_img is null or char_length(avatar_img) <= 250000),
  banner_kind  text not null default 'lead' check (banner_kind in ('lead', 'color', 'img')),
  banner_img   text check (banner_img is null or char_length(banner_img) <= 400000),
  banner_fx    text,
  avatar_fx    text,
  show_online  boolean not null default true,
  last_seen    timestamptz,
  created_at   timestamptz not null default now(),
  constraint profiles_nick_len check (char_length(nick) between 2 and 16)
);

-- ник не повторяется, большие и маленькие буквы считаются одинаковыми
create unique index if not exists profiles_nick_unique on public.profiles (lower(nick));

-- ───────────── админ ли тот, кто спрашивает ─────────────
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'admin');
$$;

-- ───────────── при создании аккаунта сразу заводим профиль ─────────────
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  n text;
begin
  n := coalesce(nullif(trim(new.raw_user_meta_data ->> 'nick'), ''), split_part(new.email, '@', 1));
  insert into public.profiles (id, nick, role)
  values (
    new.id,
    left(n, 16),
    case when exists (select 1 from public.profiles) then 'user' else 'admin' end
  );
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ───────────── кто что может ─────────────
alter table public.profiles enable row level security;

drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles
  for select to authenticated
  using (true);

-- права на таблицу (нужны, даже если в Supabase не стоит галочка «Grant API access to new tables automatically»);
-- что именно можно, решают правила выше и ниже, анонимным доступа нет
grant select, insert, update, delete on public.profiles to authenticated;
revoke all on public.profiles from anon;

-- свой профиль править можно, а роль себе поменять нельзя
drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles
  for update to authenticated
  using (id = auth.uid())
  with check (
    id = auth.uid()
    and role = (select p.role from public.profiles p where p.id = auth.uid())
  );

-- админ может всё (например, поменять чужой ник или убрать аккаунт)
drop policy if exists profiles_admin_all on public.profiles;
create policy profiles_admin_all on public.profiles
  for all to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- ───────────── «кто в сети»: показываем только тех, кто сам этого хочет ─────────────
create or replace view public.presence
with (security_invoker = true)
as
  select
    p.id,
    p.nick,
    (p.show_online and p.last_seen is not null and p.last_seen > now() - interval '2 minutes') as online
  from public.profiles p;

grant select on public.presence to authenticated;

-- ───────────── «пинг», чтобы бесплатный проект не засыпал ─────────────
-- Бесплатный проект Supabase засыпает после 7 дней без обращений. Программа раз в день
-- дёргает эту функцию, и проект остаётся живым.
create or replace function public.ping()
returns integer
language sql
stable
as $$ select 1 $$;

grant execute on function public.ping() to anon, authenticated;

-- ───────────── если нужно вручную сделать кого-то админом ─────────────
-- (раскомментируй строку, подставь ник и нажми Run)
-- update public.profiles set role = 'admin' where lower(nick) = lower('ник');
