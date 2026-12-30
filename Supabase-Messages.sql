-- ЛУПИК: личные сообщения друзьям (Supabase). Это ТРЕТИЙ скрипт, он идёт после Supabase-Setup.sql и Supabase-Friends.sql (оба уже выполнены).
-- Если ты уже запускал его раньше, запусти ещё раз целиком: ничего не сломается.
--
-- ЧТО ДЕЛАТЬ (один раз):
--   1. Открой свой проект «lupik» на supabase.com.
--   2. Слева «SQL Editor», потом «New query».
--   3. Вставь сюда ВЕСЬ этот файл и нажми «Run». Внизу должно написаться «Success».
--
-- Что он создаёт: хранилище личных сообщений и четыре функции (отправить, получить новые, пометить прочитанным, загрузить старые).
-- Писать можно только тем, кто у тебя в друзьях. Читать переписку могут только двое, кто в ней участвует.
-- Таблица закрыта целиком: напрямую к ней никто не подключится, только через эти функции.
-- СЕКРЕТНЫЕ КЛЮЧИ не нужны и в чат не присылаются.

create table if not exists public.dm_messages (
  id         bigint generated always as identity primary key,
  from_id    uuid not null references auth.users(id) on delete cascade,
  to_id      uuid not null references auth.users(id) on delete cascade,
  body       text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now(),
  read_at    timestamptz,
  constraint dm_not_self check (from_id <> to_id)
);
create index if not exists dm_to_idx   on public.dm_messages (to_id, id);
create index if not exists dm_from_idx on public.dm_messages (from_id, id);
create index if not exists dm_pair_idx on public.dm_messages (least(from_id, to_id), greatest(from_id, to_id), id);

alter table public.dm_messages enable row level security;
revoke all on public.dm_messages from anon, authenticated;
-- политик нет намеренно: напрямую таблицу не читает и не пишет никто, всё идёт через функции ниже

-- отправить сообщение другу
create or replace function public.send_dm(p_to uuid, p_body text)
returns json
language plpgsql
security definer
set search_path = public
as $$
declare
  b text; r public.dm_messages;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if p_to is null or p_to = auth.uid() then raise exception 'friend_self'; end if;
  b := btrim(coalesce(p_body, ''));
  if char_length(b) = 0 then raise exception 'dm_empty'; end if;
  if char_length(b) > 1000 then raise exception 'dm_too_long'; end if;
  if not exists (
    select 1 from public.friendships f
    where f.status = 'accepted'
      and least(f.a, f.b) = least(auth.uid(), p_to) and greatest(f.a, f.b) = greatest(auth.uid(), p_to)
  ) then raise exception 'not_friends'; end if;
  -- не больше 15 сообщений за 10 секунд
  if (select count(*) from public.dm_messages m where m.from_id = auth.uid() and m.created_at > now() - interval '10 seconds') >= 15 then
    raise exception 'dm_rate';
  end if;
  insert into public.dm_messages (from_id, to_id, body) values (auth.uid(), p_to, b) returning * into r;
  return json_build_object('id', r.id, 'created_at', r.created_at);
end;
$$;

-- новые сообщения (и мои, и мне) после номера p_after; при p_after = 0 отдаёт последние 300.
-- reads: у кого из друзей прочитаны мои сообщения, до какого номера включительно
create or replace function public.dm_sync(p_after bigint default 0)
returns json
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  u uuid := auth.uid(); msgs json; rds json; a bigint := coalesce(p_after, 0);
begin
  if u is null then raise exception 'not_signed_in'; end if;
  select coalesce(json_agg(json_build_object('id', x.id, 'f', x.from_id, 't', x.to_id, 'b', x.body, 'at', x.created_at, 'rd', x.read_at is not null) order by x.id), '[]'::json)
    into msgs
  from (
    select m.* from public.dm_messages m
    where (m.from_id = u or m.to_id = u) and m.id > a
    order by case when a <= 0 then -m.id else m.id end
    limit 300
  ) x;
  select coalesce(json_agg(json_build_object('peer', q.to_id, 'upto', q.mx)), '[]'::json)
    into rds
  from (
    select m.to_id, max(m.id) as mx from public.dm_messages m
    where m.from_id = u and m.read_at is not null
    group by m.to_id
  ) q;
  return json_build_object('msgs', msgs, 'reads', rds);
end;
$$;

-- я прочитал всё, что прислал этот друг
create or replace function public.dm_read(p_peer uuid)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  n integer;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  update public.dm_messages set read_at = now()
    where to_id = auth.uid() and from_id = p_peer and read_at is null;
  get diagnostics n = row_count;
  return n;
end;
$$;

-- старые сообщения с этим другом: до номера p_before, не больше p_limit штук
create or replace function public.dm_history(p_peer uuid, p_before bigint, p_limit integer default 50)
returns json
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  u uuid := auth.uid(); res json; lim integer := greatest(1, least(coalesce(p_limit, 50), 100));
begin
  if u is null then raise exception 'not_signed_in'; end if;
  select coalesce(json_agg(json_build_object('id', x.id, 'f', x.from_id, 't', x.to_id, 'b', x.body, 'at', x.created_at, 'rd', x.read_at is not null) order by x.id), '[]'::json)
    into res
  from (
    select m.* from public.dm_messages m
    where ((m.from_id = u and m.to_id = p_peer) or (m.from_id = p_peer and m.to_id = u))
      and m.id < coalesce(p_before, 9223372036854775807)
    order by m.id desc
    limit lim
  ) x;
  return res;
end;
$$;

revoke all on function public.send_dm(uuid, text) from public, anon;
revoke all on function public.dm_sync(bigint) from public, anon;
revoke all on function public.dm_read(uuid) from public, anon;
revoke all on function public.dm_history(uuid, bigint, integer) from public, anon;
grant execute on function public.send_dm(uuid, text) to authenticated;
grant execute on function public.dm_sync(bigint) to authenticated;
grant execute on function public.dm_read(uuid) to authenticated;
grant execute on function public.dm_history(uuid, bigint, integer) to authenticated;
