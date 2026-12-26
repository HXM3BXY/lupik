-- ЛУПИК: друзья и пати (Supabase). Это ВТОРОЙ скрипт, он идёт после Supabase-Setup.sql (тот уже выполнен).
-- В версии 2.50 добавлено: закрытая таблица relay_config и функция get_ice_servers (запасной канал для звонков через VPN; ключи в неё вносишь сам отдельной командой, в файле их нет).
-- В версии 2.50 добавлено: поиск людей по ID или нику и заявка в друзья по номеру человека (функции search_people и send_friend_request_to).
-- В версии 2.49 добавлено: лидер может исключить игрока из пати (функция kick_from_party).
-- В версии 2.47 обновлён: лидерство переходит к тому, кто в сети; пати без живых игроков распускается; в списке пати видно, кто в сети.
-- Если ты уже запускал его раньше, запусти этот ещё раз целиком: ничего не сломается, обновятся только нужные части.
--
-- ЧТО ДЕЛАТЬ (один раз, повторный запуск ничего не ломает):
--   1. Открой свой проект «lupik» на supabase.com.
--   2. Слева «SQL Editor», потом «New query».
--   3. Вставь сюда ВЕСЬ этот файл и нажми «Run». Внизу должно написаться «Success».
--
-- Что он создаёт: личный короткий код друга, заявки в друзья, список друзей, пати
-- (создать, пригласить, вступить, выйти) и правила, по которым в закрытый канал пати
-- могут попасть только её участники. Всё закрыто правилами: анонимного доступа нет,
-- коды чужих людей прочитать нельзя, заявки и пати видят только те, кого они касаются.
-- СЕКРЕТНЫЕ КЛЮЧИ не нужны и в чат не присылаются.

-- ───────────── личный код друга (6 символов, без похожих букв и цифр) ─────────────
create table if not exists public.friend_codes (
  user_id uuid primary key references auth.users(id) on delete cascade,
  code    text not null unique check (code ~ '^[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{6}$')
);
alter table public.friend_codes enable row level security;
revoke all on public.friend_codes from anon, authenticated;
grant select on public.friend_codes to authenticated;
drop policy if exists friend_codes_own on public.friend_codes;
create policy friend_codes_own on public.friend_codes
  for select to authenticated using (user_id = auth.uid());

-- мой код: если ещё нет, выдаём
create or replace function public.my_friend_code()
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  c text; i int; tries int := 0;
  alpha constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  select fc.code into c from public.friend_codes fc where fc.user_id = auth.uid();
  if c is not null then return c; end if;
  loop
    c := '';
    for i in 1..6 loop
      c := c || substr(alpha, 1 + floor(random() * length(alpha))::int, 1);
    end loop;
    begin
      insert into public.friend_codes (user_id, code) values (auth.uid(), c);
      return c;
    exception when unique_violation then
      select fc.code into c from public.friend_codes fc where fc.user_id = auth.uid();
      if c is not null then return c; end if;
      tries := tries + 1;
      if tries > 20 then raise exception 'code_failed'; end if;
    end;
  end loop;
end;
$$;

-- ───────────── друзья ─────────────
create table if not exists public.friendships (
  id         uuid primary key default gen_random_uuid(),
  a          uuid not null references auth.users(id) on delete cascade,   -- кто позвал
  b          uuid not null references auth.users(id) on delete cascade,   -- кого позвали
  status     text not null default 'pending' check (status in ('pending', 'accepted')),
  created_at timestamptz not null default now(),
  constraint friendships_not_self check (a <> b)
);
-- одна пара людей: одна запись, в какую сторону ни зови
create unique index if not exists friendships_pair on public.friendships (least(a, b), greatest(a, b));

alter table public.friendships enable row level security;
revoke all on public.friendships from anon, authenticated;
grant select, delete on public.friendships to authenticated;
drop policy if exists friendships_read on public.friendships;
create policy friendships_read on public.friendships
  for select to authenticated using (a = auth.uid() or b = auth.uid());
-- убрать из друзей, отменить или отклонить заявку может любой из двоих
drop policy if exists friendships_delete on public.friendships;
create policy friendships_delete on public.friendships
  for delete to authenticated using (a = auth.uid() or b = auth.uid());

-- ввести код друга: отправляет заявку (если он уже звал меня, сразу дружим)
create or replace function public.send_friend_request(p_code text)
returns json
language plpgsql
security definer
set search_path = public
as $$
declare
  c text; uid uuid; nk text; f public.friendships;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  c := upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
  select fc.user_id into uid from public.friend_codes fc where fc.code = c;
  if uid is null then raise exception 'friend_not_found'; end if;
  if uid = auth.uid() then raise exception 'friend_self'; end if;
  select p.nick into nk from public.profiles p where p.id = uid;
  select * into f from public.friendships x
    where least(x.a, x.b) = least(auth.uid(), uid) and greatest(x.a, x.b) = greatest(auth.uid(), uid);
  if found then
    if f.status = 'accepted' then return json_build_object('result', 'already', 'nick', nk); end if;
    if f.b = auth.uid() then
      update public.friendships set status = 'accepted' where id = f.id;
      return json_build_object('result', 'accepted', 'nick', nk);
    end if;
    return json_build_object('result', 'waiting', 'nick', nk);
  end if;
  insert into public.friendships (a, b) values (auth.uid(), uid);
  return json_build_object('result', 'sent', 'nick', nk);
end;
$$;

-- принять или отклонить заявку, которую прислали мне
create or replace function public.answer_friend_request(p_id uuid, p_accept boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if p_accept then
    update public.friendships set status = 'accepted'
      where id = p_id and b = auth.uid() and status = 'pending';
  else
    delete from public.friendships where id = p_id and b = auth.uid() and status = 'pending';
  end if;
  if not found then raise exception 'request_not_found'; end if;
end;
$$;

-- мои друзья и заявки (incoming = заявка пришла мне; online только у тех, кто сам это разрешил)
create or replace function public.my_friends()
returns table (request_id uuid, friend_id uuid, nick text, status text, incoming boolean, online boolean)
language sql
stable
security definer
set search_path = public
as $$
  select f.id, p.id, p.nick, f.status, (f.b = auth.uid()),
         (p.show_online and p.last_seen is not null and p.last_seen > now() - interval '2 minutes')
  from public.friendships f
  join public.profiles p on p.id = case when f.a = auth.uid() then f.b else f.a end
  where f.a = auth.uid() or f.b = auth.uid()
  order by f.status, p.nick;
$$;

-- ───────────── пати ─────────────
create table if not exists public.parties (
  id         uuid primary key default gen_random_uuid(),
  leader     uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
create table if not exists public.party_members (
  party_id  uuid not null references public.parties(id) on delete cascade,
  user_id   uuid not null references auth.users(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (party_id, user_id)
);
-- человек может быть только в одной пати
create unique index if not exists party_members_one on public.party_members (user_id);
create table if not exists public.party_invites (
  id         uuid primary key default gen_random_uuid(),
  party_id   uuid not null references public.parties(id) on delete cascade,
  from_user  uuid not null references auth.users(id) on delete cascade,
  to_user    uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (party_id, to_user)
);

create or replace function public.is_party_member(p uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.party_members m where m.party_id = p and m.user_id = auth.uid());
$$;

alter table public.parties enable row level security;
alter table public.party_members enable row level security;
alter table public.party_invites enable row level security;
revoke all on public.parties, public.party_members, public.party_invites from anon, authenticated;
grant select on public.parties, public.party_members to authenticated;
grant select, delete on public.party_invites to authenticated;
drop policy if exists parties_read on public.parties;
create policy parties_read on public.parties
  for select to authenticated using (public.is_party_member(id));
drop policy if exists party_members_read on public.party_members;
create policy party_members_read on public.party_members
  for select to authenticated using (public.is_party_member(party_id));
drop policy if exists party_invites_read on public.party_invites;
create policy party_invites_read on public.party_invites
  for select to authenticated using (to_user = auth.uid() or from_user = auth.uid());
drop policy if exists party_invites_delete on public.party_invites;
create policy party_invites_delete on public.party_invites
  for delete to authenticated using (to_user = auth.uid() or from_user = auth.uid());

-- выйти из пати. Если вышел лидер, лидером становится следующий, кто сейчас в сети (из них — кто вступил раньше).
-- Если живых игроков не осталось, пати сама распускается.
create or replace function public.leave_party()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare pid uuid; ld uuid; nxt uuid;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  select m.party_id into pid from public.party_members m where m.user_id = auth.uid();
  if pid is null then return; end if;
  delete from public.party_members where user_id = auth.uid();
  select p.leader into ld from public.parties p where p.id = pid;
  select m.user_id into nxt
    from public.party_members m
    join public.profiles pr on pr.id = m.user_id
    where m.party_id = pid and pr.last_seen is not null and pr.last_seen > now() - interval '3 minutes'
    order by m.joined_at
    limit 1;
  if nxt is null then
    delete from public.parties where id = pid;
  elsif ld = auth.uid() then
    update public.parties set leader = nxt where id = pid;
  end if;
end;
$$;

-- создать пати (я лидер); если я уже в другой, из неё выхожу
create or replace function public.create_party()
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare pid uuid;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  perform public.leave_party();
  insert into public.parties (leader) values (auth.uid()) returning id into pid;
  insert into public.party_members (party_id, user_id) values (pid, auth.uid());
  return pid;
end;
$$;

-- пригласить друга в мою пати (звать может лидер; если пати ещё нет, она создаётся)
create or replace function public.invite_to_party(p_friend uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare pid uuid; ld uuid;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if not exists (select 1 from public.friendships f
                 where f.status = 'accepted'
                   and least(f.a, f.b) = least(auth.uid(), p_friend)
                   and greatest(f.a, f.b) = greatest(auth.uid(), p_friend)) then
    raise exception 'not_friends';
  end if;
  select m.party_id into pid from public.party_members m where m.user_id = auth.uid();
  if pid is null then
    pid := public.create_party();
  else
    select p.leader into ld from public.parties p where p.id = pid;
    if ld <> auth.uid() then raise exception 'not_leader'; end if;
  end if;
  if exists (select 1 from public.party_members m where m.party_id = pid and m.user_id = p_friend) then
    return pid;
  end if;
  insert into public.party_invites (party_id, from_user, to_user)
    values (pid, auth.uid(), p_friend)
    on conflict (party_id, to_user) do nothing;
  return pid;
end;
$$;

-- принять приглашение (из прежней пати я выхожу)
create or replace function public.join_party(p_invite uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare pid uuid; cur uuid;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  select i.party_id into pid from public.party_invites i where i.id = p_invite and i.to_user = auth.uid();
  if pid is null then raise exception 'invite_not_found'; end if;
  select m.party_id into cur from public.party_members m where m.user_id = auth.uid();
  if cur is distinct from pid then
    perform public.leave_party();
    insert into public.party_members (party_id, user_id) values (pid, auth.uid());
  end if;
  delete from public.party_invites where party_id = pid and to_user = auth.uid();
  return pid;
end;
$$;

-- моя пати: кто в ней, кто лидер и кто сейчас в сети (пусто, если я ни в какой)
drop function if exists public.my_party();
create or replace function public.my_party()
returns table (party_id uuid, leader uuid, user_id uuid, nick text, is_leader boolean, online boolean)
language sql
stable
security definer
set search_path = public
as $$
  select m.party_id, p.leader, m.user_id, pr.nick, (m.user_id = p.leader),
         (pr.last_seen is not null and pr.last_seen > now() - interval '2 minutes')
  from public.party_members me
  join public.parties p on p.id = me.party_id
  join public.party_members m on m.party_id = me.party_id
  join public.profiles pr on pr.id = m.user_id
  where me.user_id = auth.uid()
  order by m.joined_at;
$$;

-- приглашения в пати, которые пришли мне
create or replace function public.my_party_invites()
returns table (invite_id uuid, party_id uuid, from_user uuid, from_nick text, created_at timestamptz)
language sql
stable
security definer
set search_path = public
as $$
  select i.id, i.party_id, i.from_user, pr.nick, i.created_at
  from public.party_invites i
  join public.profiles pr on pr.id = i.from_user
  where i.to_user = auth.uid()
  order by i.created_at desc;
$$;

-- ───────────── кто что может вызывать: только вошедшие ─────────────
revoke all on function public.my_friend_code() from public, anon;
revoke all on function public.send_friend_request(text) from public, anon;
revoke all on function public.answer_friend_request(uuid, boolean) from public, anon;
revoke all on function public.my_friends() from public, anon;
revoke all on function public.is_party_member(uuid) from public, anon;
revoke all on function public.leave_party() from public, anon;
revoke all on function public.create_party() from public, anon;
revoke all on function public.invite_to_party(uuid) from public, anon;
revoke all on function public.join_party(uuid) from public, anon;
revoke all on function public.my_party() from public, anon;
revoke all on function public.my_party_invites() from public, anon;
grant execute on function public.my_friend_code() to authenticated;
grant execute on function public.send_friend_request(text) to authenticated;
grant execute on function public.answer_friend_request(uuid, boolean) to authenticated;
grant execute on function public.my_friends() to authenticated;
grant execute on function public.is_party_member(uuid) to authenticated;
grant execute on function public.leave_party() to authenticated;
grant execute on function public.create_party() to authenticated;
grant execute on function public.invite_to_party(uuid) to authenticated;
grant execute on function public.join_party(uuid) to authenticated;
grant execute on function public.my_party() to authenticated;
grant execute on function public.my_party_invites() to authenticated;

-- исключить игрока из пати (может только лидер этой пати)
create or replace function public.kick_from_party(p_user uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare pid uuid;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  select p.id into pid from public.parties p
    join public.party_members m on m.party_id = p.id
    where m.user_id = auth.uid() and p.leader = auth.uid();
  if pid is null then raise exception 'only_leader_can_kick'; end if;
  if p_user = auth.uid() then raise exception 'kick_target_missing'; end if;
  delete from public.party_members where party_id = pid and user_id = p_user;
  if not found then raise exception 'kick_target_missing'; end if;
  delete from public.party_invites where party_id = pid and to_user = p_user;
end;
$$;
grant execute on function public.kick_from_party(uuid) to authenticated;

-- ───────────── поиск людей по ID или нику (версия 2.50) ─────────────
-- Ищет по точному ID (код из 6 символов) и по части ника. Чужие ID не отдаёт: возвращает только номер человека, ник
-- и то, что между вами уже есть (friend: друзья, sent: вы отправили заявку, incoming: заявка пришла вам, none: ничего).
-- Не меньше двух символов, не больше 20 результатов.
create or replace function public.search_people(p_q text)
returns table (user_id uuid, nick text, rel text)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  q text; c text; pat text;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  q := btrim(coalesce(p_q, ''));
  if char_length(q) < 2 or char_length(q) > 32 then return; end if;
  c := upper(regexp_replace(q, '[^A-Za-z0-9]', '', 'g'));
  pat := '%' || replace(replace(replace(q, chr(92), chr(92) || chr(92)), '%', chr(92) || '%'), '_', chr(92) || '_') || '%';
  return query
    select p.id, p.nick,
           coalesce((select case when f.status = 'accepted' then 'friend'
                                 when f.a = auth.uid() then 'sent'
                                 else 'incoming' end
                       from public.friendships f
                      where least(f.a, f.b) = least(auth.uid(), p.id)
                        and greatest(f.a, f.b) = greatest(auth.uid(), p.id)), 'none')
      from public.profiles p
     where p.id <> auth.uid()
       and p.nick is not null
       and ( (char_length(c) = 6 and exists (select 1 from public.friend_codes fc where fc.user_id = p.id and fc.code = c))
             or p.nick ilike pat )
     order by (char_length(c) = 6 and exists (select 1 from public.friend_codes fc where fc.user_id = p.id and fc.code = c)) desc,
              p.nick
     limit 20;
end;
$$;

-- заявка в друзья по номеру человека (тот же результат, что у send_friend_request: sent / accepted / already / waiting)
create or replace function public.send_friend_request_to(p_user uuid)
returns json
language plpgsql
security definer
set search_path = public
as $$
declare
  nk text; f public.friendships;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if p_user is null then raise exception 'friend_not_found'; end if;
  if p_user = auth.uid() then raise exception 'friend_self'; end if;
  select p.nick into nk from public.profiles p where p.id = p_user;
  if not found then raise exception 'friend_not_found'; end if;
  select * into f from public.friendships x
    where least(x.a, x.b) = least(auth.uid(), p_user) and greatest(x.a, x.b) = greatest(auth.uid(), p_user);
  if found then
    if f.status = 'accepted' then return json_build_object('result', 'already', 'nick', nk); end if;
    if f.b = auth.uid() then
      update public.friendships set status = 'accepted' where id = f.id;
      return json_build_object('result', 'accepted', 'nick', nk);
    end if;
    return json_build_object('result', 'waiting', 'nick', nk);
  end if;
  insert into public.friendships (a, b) values (auth.uid(), p_user);
  return json_build_object('result', 'sent', 'nick', nk);
end;
$$;
revoke all on function public.search_people(text) from public, anon;
revoke all on function public.send_friend_request_to(uuid) from public, anon;
grant execute on function public.search_people(text) to authenticated;
grant execute on function public.send_friend_request_to(uuid) to authenticated;

-- ───────────── запасной канал для звонков (версия 2.50) ─────────────
-- Если VPN не пропускает прямую связь между игроками, звонок идёт через промежуточный сервер (TURN).
-- Адрес и ключи этого сервера лежат ТОЛЬКО здесь, в закрытой таблице. В программе и в GitHub их нет.
-- Таблицу напрямую никто не читает: только вошедшие в аккаунт, и только через функцию get_ice_servers.
create table if not exists public.relay_config (
  id int primary key default 1 check (id = 1),
  servers jsonb not null default '[]'::jsonb,
  updated_at timestamptz not null default now()
);
alter table public.relay_config enable row level security;
revoke all on public.relay_config from anon, authenticated;
insert into public.relay_config (id, servers) values (1, '[]'::jsonb) on conflict (id) do nothing;

create or replace function public.get_ice_servers() returns json
language sql security definer set search_path = public stable as $$
  select coalesce((select servers::json from public.relay_config where id = 1 and auth.uid() is not null), '[]'::json)
$$;
revoke all on function public.get_ice_servers() from public, anon;
grant execute on function public.get_ice_servers() to authenticated;

-- ───────────── закрытый канал пати для живой связи (радио и кенты) ─────────────
-- В канал «party:<номер пати>» могут писать и читать только участники этой пати.
-- Если в проекте такой возможности нет, эта часть пропускается, остальное работает.
do $$
begin
  execute 'drop policy if exists lupik_party_read on realtime.messages';
  execute 'drop policy if exists lupik_party_write on realtime.messages';
  execute $p$create policy lupik_party_read on realtime.messages for select to authenticated using (
    realtime.messages.extension in ('broadcast', 'presence')
    and exists (select 1 from public.party_members m
                where m.user_id = auth.uid() and (select realtime.topic()) = 'party:' || m.party_id::text))$p$;
  execute $p$create policy lupik_party_write on realtime.messages for insert to authenticated with check (
    realtime.messages.extension in ('broadcast', 'presence')
    and exists (select 1 from public.party_members m
                where m.user_id = auth.uid() and (select realtime.topic()) = 'party:' || m.party_id::text))$p$;
exception when others then
  raise notice 'Правила закрытого канала не созданы: %', sqlerrm;
end;
$$;
