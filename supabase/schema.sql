-- 제주열방대학 앱 · 운영처 MVP 데이터 구조 + 접근 규칙(RLS)
-- 비밀번호는 Supabase Auth(auth.users)가 bcrypt 해시로 저장한다. 이 파일의 표에는 비밀번호가 없다.
-- 관리자 구분: profiles.is_admin. 가입하는 사람은 바꿀 수 없고 대시보드에서 담당자가 직접 켠다.

create sequence if not exists public.repair_seq;
create sequence if not exists public.booking_seq;
create sequence if not exists public.guest_seq;

-- ===== 가입자 =====
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  login_id text not null unique check (login_id ~ '^[a-z0-9_]{3,20}$'),
  name text not null check (char_length(name) between 1 and 30),
  role_title text not null default '학생' check (role_title in ('학생','간사')),
  tag text not null default '' check (char_length(tag) <= 40),
  room text not null default '' check (char_length(room) <= 40),
  is_admin boolean not null default false,
  created_at timestamptz not null default now()
);

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select is_admin from public.profiles where id = auth.uid()), false)
$$;

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles(id, login_id, name, role_title, tag, room)
  values (
    new.id,
    lower(coalesce(new.raw_user_meta_data->>'login_id', split_part(new.email, '@', 1))),
    left(coalesce(nullif(new.raw_user_meta_data->>'name', ''), '이름 없음'), 30),
    case when new.raw_user_meta_data->>'role_title' = '간사' then '간사' else '학생' end,
    left(coalesce(new.raw_user_meta_data->>'tag', ''), 40),
    left(coalesce(new.raw_user_meta_data->>'room', ''), 40)
  );
  return new;
end $$;
revoke execute on function public.handle_new_user() from public, anon, authenticated;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ===== 수리 요청 =====
create table public.repair_requests (
  id uuid primary key default gen_random_uuid(),
  code text not null unique default (to_char(now(), 'YYMM') || '-' || lpad(nextval('public.repair_seq')::text, 3, '0')),
  requester uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  category text not null check (category in ('물 · 배관','전기 · 조명','문 · 창문','냉난방','가구 · 비품','기타')),
  building text not null default '' check (char_length(building) <= 30),
  place text not null default '' check (char_length(place) <= 80),
  detail text not null check (char_length(detail) between 1 and 1000),
  urgent boolean not null default false,
  photo_url text,
  status smallint not null default 0 check (status between 0 and 3),
  assignee text not null default '' check (char_length(assignee) <= 30),
  created_at timestamptz not null default now()
);

create table public.repair_logs (
  id uuid primary key default gen_random_uuid(),
  repair_id uuid not null references public.repair_requests(id) on delete cascade,
  note text not null check (char_length(note) between 1 and 1000),
  after_photo text,
  created_at timestamptz not null default now()
);

-- 자재·비용은 요청자에게 보이지 않게 따로 둔다 (관리자 전용)
create table public.repair_costs (
  repair_id uuid primary key references public.repair_requests(id) on delete cascade,
  material text not null default '' check (char_length(material) <= 200),
  cost text not null default '' check (char_length(cost) <= 30),
  updated_at timestamptz not null default now()
);

-- ===== 단체 예약 · 게스트룸 신청 (로그인 없이 신청 → 전용 함수로만 입력) =====
create table public.group_bookings (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  owner uuid references public.profiles(id) on delete set null,
  team text not null check (char_length(team) between 1 and 80),
  contact_name text not null check (char_length(contact_name) between 1 and 40),
  phone text not null check (char_length(phone) between 8 and 20),
  date_from date not null,
  date_to date not null,
  people integer not null check (people between 1 and 1000),
  needs text[] not null,
  note text not null default '' check (char_length(note) <= 1000),
  status smallint not null default 0 check (status between 0 and 2),
  hall text not null default '',
  meal text not null default '',
  lodge text not null default '',
  created_at timestamptz not null default now(),
  check (date_to >= date_from)
);

create table public.guestrooms (
  id text primary key check (char_length(id) <= 20),
  description text not null default '',
  image text,
  busy_until date
);

create table public.guestroom_requests (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  owner uuid references public.profiles(id) on delete set null,
  guest_type text not null check (guest_type in ('간사','선교사','수료생','공무','가족·지인','기타')),
  name text not null check (char_length(name) between 1 and 40),
  phone text not null check (char_length(phone) between 8 and 20),
  org text not null default '' check (char_length(org) <= 80),
  date_from date not null,
  date_to date not null,
  people integer not null check (people between 1 and 50),
  purpose text not null default '' check (char_length(purpose) <= 200),
  note text not null default '' check (char_length(note) <= 1000),
  status smallint not null default 0 check (status between 0 and 2),
  room text not null default '',
  adjust_msg text not null default '' check (char_length(adjust_msg) <= 500),
  accepted_adjust boolean not null default false,
  created_at timestamptz not null default now(),
  check (date_to > date_from)
);

-- ===== 커뮤니티 =====
create table public.community_posts (
  id uuid primary key default gen_random_uuid(),
  author uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  author_name text not null default '',
  tag text not null default '소식' check (tag in ('공지','소식','나눔','기도 제목')),
  body text not null check (char_length(body) between 1 and 2000),
  image_url text,
  is_public boolean not null default false,
  created_at timestamptz not null default now(),
  check (not is_public or tag in ('공지','소식'))
);

create table public.post_likes (
  post_id uuid not null references public.community_posts(id) on delete cascade,
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  primary key (post_id, user_id)
);

create table public.chat_rooms (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 40),
  created_at timestamptz not null default now()
);
create table public.chat_members (
  room_id uuid not null references public.chat_rooms(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  primary key (room_id, user_id)
);
create table public.chat_messages (
  id bigint generated always as identity primary key,
  room_id uuid not null references public.chat_rooms(id) on delete cascade,
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  author_name text not null default '',
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);

create or replace function public.is_room_member(r uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.chat_members where room_id = r and user_id = auth.uid())
$$;

-- 작성자 이름은 서버가 프로필에서 채운다 (사칭 방지)
create or replace function public.fill_author_name() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.author_name := coalesce((select name from public.profiles where id = auth.uid()), '');
  return new;
end $$;
revoke execute on function public.fill_author_name() from public, anon, authenticated;
create trigger posts_author before insert on public.community_posts for each row execute function public.fill_author_name();
create trigger messages_author before insert on public.chat_messages for each row execute function public.fill_author_name();

-- ===== 접근 규칙 (RLS) : 모두 켜고, 필요한 것만 연다 =====
alter table public.profiles enable row level security;
alter table public.repair_requests enable row level security;
alter table public.repair_logs enable row level security;
alter table public.repair_costs enable row level security;
alter table public.group_bookings enable row level security;
alter table public.guestrooms enable row level security;
alter table public.guestroom_requests enable row level security;
alter table public.community_posts enable row level security;
alter table public.post_likes enable row level security;
alter table public.chat_rooms enable row level security;
alter table public.chat_members enable row level security;
alter table public.chat_messages enable row level security;

-- 권한은 표·칸 단위로 최소한만 준다
revoke all on all tables in schema public from anon, authenticated;
grant usage on sequence public.repair_seq to authenticated;
grant select on public.profiles to authenticated;
grant update (name, tag, room) on public.profiles to authenticated;
grant select, update (status, assignee) on public.repair_requests to authenticated;
grant insert (category, building, place, detail, urgent, photo_url) on public.repair_requests to authenticated;
grant select on public.repair_logs to authenticated;
grant insert (repair_id, note, after_photo) on public.repair_logs to authenticated;
grant select, insert, update on public.repair_costs to authenticated;
grant select, update (status, hall, meal, lodge) on public.group_bookings to authenticated;
grant select on public.guestrooms to anon, authenticated;
grant insert, update, delete on public.guestrooms to authenticated;
grant select, update (status, room, adjust_msg) on public.guestroom_requests to authenticated;
grant select on public.community_posts to anon, authenticated;
grant insert (tag, body, image_url, is_public) on public.community_posts to authenticated;
grant update (tag, body, image_url, is_public), delete on public.community_posts to authenticated;
grant select, delete on public.post_likes to authenticated;
grant insert (post_id) on public.post_likes to authenticated;
grant select, insert, update, delete on public.chat_rooms to authenticated;
grant select, insert, delete on public.chat_members to authenticated;
grant select on public.chat_messages to authenticated;
grant insert (room_id, body) on public.chat_messages to authenticated;

create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_admin());
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

create policy repair_select on public.repair_requests for select to authenticated
  using (requester = auth.uid() or public.is_admin());
create policy repair_insert on public.repair_requests for insert to authenticated
  with check (requester = auth.uid());
create policy repair_update_admin on public.repair_requests for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

create policy repair_logs_select on public.repair_logs for select to authenticated
  using (exists (select 1 from public.repair_requests r where r.id = repair_id));
create policy repair_logs_insert_admin on public.repair_logs for insert to authenticated
  with check (public.is_admin());

create policy repair_costs_admin on public.repair_costs for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

create policy bookings_select on public.group_bookings for select to authenticated
  using (public.is_admin() or owner = auth.uid());
create policy bookings_update_admin on public.group_bookings for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

create policy guestrooms_select on public.guestrooms for select to anon, authenticated using (true);
create policy guestrooms_write_admin on public.guestrooms for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

create policy guestreq_select on public.guestroom_requests for select to authenticated
  using (public.is_admin() or owner = auth.uid());
create policy guestreq_update_admin on public.guestroom_requests for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

create policy posts_select on public.community_posts for select to anon, authenticated
  using (is_public or auth.uid() is not null);
create policy posts_insert on public.community_posts for insert to authenticated
  with check (author = auth.uid() and (tag <> '공지' or public.is_admin()));
create policy posts_update on public.community_posts for update to authenticated
  using (author = auth.uid() or public.is_admin())
  with check ((author = auth.uid() or public.is_admin()) and (tag <> '공지' or public.is_admin()));
create policy posts_delete on public.community_posts for delete to authenticated
  using (author = auth.uid() or public.is_admin());

create policy likes_select on public.post_likes for select to authenticated using (true);
create policy likes_insert on public.post_likes for insert to authenticated with check (user_id = auth.uid());
create policy likes_delete on public.post_likes for delete to authenticated using (user_id = auth.uid());

create policy rooms_select on public.chat_rooms for select to authenticated
  using (public.is_room_member(id) or public.is_admin());
create policy rooms_admin on public.chat_rooms for all to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy members_select on public.chat_members for select to authenticated
  using (user_id = auth.uid() or public.is_admin());
create policy members_admin on public.chat_members for all to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy messages_select on public.chat_messages for select to authenticated
  using (public.is_room_member(room_id) or public.is_admin());
create policy messages_insert on public.chat_messages for insert to authenticated
  with check (user_id = auth.uid() and public.is_room_member(room_id));

-- ===== 로그인 없이 쓰는 신청: 전용 함수 (입력 검사 포함) =====
create or replace function public.submit_group_booking(
  p_team text, p_name text, p_phone text, p_from date, p_to date,
  p_people integer, p_needs text[], p_note text default ''
) returns text language plpgsql security definer set search_path = public as $$
declare v_code text;
begin
  if p_needs is null or cardinality(p_needs) = 0 or not (p_needs <@ array['강의실','식사','숙소']) then
    raise exception '필요한 것을 확인해 주세요';
  end if;
  if p_to < p_from then raise exception '날짜를 확인해 주세요'; end if;
  v_code := 'R-' || to_char(now(), 'YYMM') || '-' || lpad(nextval('public.booking_seq')::text, 2, '0') || upper(substr(md5(random()::text), 1, 3));
  insert into public.group_bookings(code, owner, team, contact_name, phone, date_from, date_to, people, needs, note)
  values (v_code, auth.uid(), btrim(p_team), btrim(p_name), btrim(p_phone), p_from, p_to, p_people, p_needs, coalesce(p_note, ''));
  return v_code;
end $$;

create or replace function public.submit_guestroom_request(
  p_type text, p_name text, p_phone text, p_org text, p_from date, p_to date,
  p_people integer, p_purpose text default '', p_note text default ''
) returns text language plpgsql security definer set search_path = public as $$
declare v_code text;
begin
  v_code := 'G-' || to_char(now(), 'YYMM') || '-' || lpad(nextval('public.guest_seq')::text, 2, '0') || upper(substr(md5(random()::text), 1, 3));
  insert into public.guestroom_requests(code, owner, guest_type, name, phone, org, date_from, date_to, people, purpose, note)
  values (v_code, auth.uid(), p_type, btrim(p_name), btrim(p_phone), coalesce(p_org, ''), p_from, p_to, p_people, coalesce(p_purpose, ''), coalesce(p_note, ''));
  return v_code;
end $$;

-- 신청 번호 + 연락처 뒷 4자리가 모두 맞아야만 그 한 건을 돌려준다
create or replace function public.lookup_request(p_code text, p_tail text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b public.group_bookings; g public.guestroom_requests; v_code text := upper(btrim(p_code));
begin
  if p_tail !~ '^[0-9]{4}$' then return null; end if;
  select * into b from public.group_bookings
    where code = v_code and right(regexp_replace(phone, '\D', '', 'g'), 4) = p_tail;
  if found then
    return jsonb_build_object('kind', 'booking', 'code', b.code, 'title', b.team, 'status', b.status,
      'date_from', b.date_from, 'date_to', b.date_to, 'people', b.people, 'needs', b.needs,
      'hall', b.hall, 'meal', b.meal, 'lodge', b.lodge);
  end if;
  select * into g from public.guestroom_requests
    where code = v_code and right(regexp_replace(phone, '\D', '', 'g'), 4) = p_tail;
  if found then
    return jsonb_build_object('kind', 'guest', 'code', g.code, 'title', g.name, 'guest_type', g.guest_type, 'status', g.status,
      'date_from', g.date_from, 'date_to', g.date_to, 'people', g.people, 'room', g.room, 'adjust_msg', g.adjust_msg);
  end if;
  return null;
end $$;

create or replace function public.accept_guest_adjustment(p_code text, p_tail text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if p_tail !~ '^[0-9]{4}$' then return false; end if;
  update public.guestroom_requests set accepted_adjust = true
    where code = upper(btrim(p_code)) and right(regexp_replace(phone, '\D', '', 'g'), 4) = p_tail and adjust_msg <> '';
  return found;
end $$;

revoke execute on function public.submit_group_booking(text,text,text,date,date,integer,text[],text) from public;
revoke execute on function public.submit_guestroom_request(text,text,text,text,date,date,integer,text,text) from public;
revoke execute on function public.lookup_request(text,text) from public;
revoke execute on function public.accept_guest_adjustment(text,text) from public;
grant execute on function public.submit_group_booking(text,text,text,date,date,integer,text[],text) to anon, authenticated;
grant execute on function public.submit_guestroom_request(text,text,text,text,date,date,integer,text,text) to anon, authenticated;
grant execute on function public.lookup_request(text,text) to anon, authenticated;
grant execute on function public.accept_guest_adjustment(text,text) to anon, authenticated;
grant execute on function public.is_admin() to anon, authenticated;
grant execute on function public.is_room_member(uuid) to authenticated;

-- ===== 처음 넣어 둘 방 목록 =====
insert into public.guestrooms(id, description, image, busy_until) values
  ('A2', '독채 · 1층 · 최대 4명', 'images/guest-a2.webp', null),
  ('A3', '2층 · 최대 2명', null, null),
  ('B1-201', '2층 · 최대 3명', null, null),
  ('B1-202', '2층 · 최대 3명', null, null);
