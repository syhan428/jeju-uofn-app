-- 2026-12-21 · 식사 신청 + 커뮤니티 확장
-- Supabase SQL 편집기에서 한 번 실행한다. schema.sql 뒤에 이어 붙여도 같은 결과가 된다.
-- 이 프로젝트는 표 권한을 자동으로 주지 않으므로 grant / RLS를 표마다 직접 적는다.

-- ===== 1. 커뮤니티: 제목, 여러 장 사진, 고정, 분류 추가 =====
alter table public.community_posts add column if not exists title text not null default '' check (char_length(title) <= 60);
alter table public.community_posts add column if not exists images text[] not null default '{}' check (cardinality(images) <= 4);
alter table public.community_posts add column if not exists pinned boolean not null default false;

alter table public.community_posts drop constraint if exists community_posts_tag_check;
alter table public.community_posts add constraint community_posts_tag_check
  check (tag in ('공지','소식','나눔','기도 제목','질문','모임','분실물'));

-- 글쓴이가 아닌 사람은 고정할 수 없다 (고정은 관리자만)
drop policy if exists posts_update on public.community_posts;
create policy posts_update on public.community_posts for update to authenticated
  using (author = auth.uid() or public.is_admin())
  with check ((author = auth.uid() or public.is_admin())
              and (tag <> '공지' or public.is_admin())
              and (not pinned or public.is_admin()));

revoke insert, update on public.community_posts from authenticated;
grant insert (title, tag, body, images, image_url, is_public) on public.community_posts to authenticated;
grant update (title, tag, body, images, image_url, is_public, pinned) on public.community_posts to authenticated;

-- ===== 2. 댓글 =====
create table if not exists public.post_comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.community_posts(id) on delete cascade,
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  author_name text not null default '',
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now()
);
create index if not exists post_comments_post_idx on public.post_comments(post_id, created_at);
drop trigger if exists comments_author on public.post_comments;
create trigger comments_author before insert on public.post_comments for each row execute function public.fill_author_name();
alter table public.post_comments enable row level security;
revoke all on public.post_comments from anon, authenticated;
grant select, delete on public.post_comments to authenticated;
grant insert (post_id, body) on public.post_comments to authenticated;
drop policy if exists comments_select on public.post_comments;
drop policy if exists comments_insert on public.post_comments;
drop policy if exists comments_delete on public.post_comments;
create policy comments_select on public.post_comments for select to authenticated using (true);
create policy comments_insert on public.post_comments for insert to authenticated with check (user_id = auth.uid());
create policy comments_delete on public.post_comments for delete to authenticated using (user_id = auth.uid() or public.is_admin());

-- ===== 3. 저장(북마크) =====
create table if not exists public.post_bookmarks (
  post_id uuid not null references public.community_posts(id) on delete cascade,
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  primary key (post_id, user_id)
);
alter table public.post_bookmarks enable row level security;
revoke all on public.post_bookmarks from anon, authenticated;
grant select, delete on public.post_bookmarks to authenticated;
grant insert (post_id) on public.post_bookmarks to authenticated;
drop policy if exists bm_select on public.post_bookmarks;
drop policy if exists bm_insert on public.post_bookmarks;
drop policy if exists bm_delete on public.post_bookmarks;
create policy bm_select on public.post_bookmarks for select to authenticated using (user_id = auth.uid());
create policy bm_insert on public.post_bookmarks for insert to authenticated with check (user_id = auth.uid());
create policy bm_delete on public.post_bookmarks for delete to authenticated using (user_id = auth.uid());

-- ===== 4. 사진 보관함 (Storage) =====
-- 읽기는 주소를 아는 사람만(주소에 추측하기 어려운 무작위 이름), 올리기와 지우기는 로그인한 본인 폴더에서만.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('post-images', 'post-images', true, 3145728, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;
drop policy if exists post_images_insert on storage.objects;
drop policy if exists post_images_delete on storage.objects;
create policy post_images_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'post-images' and (storage.foldername(name))[1] = auth.uid()::text);
create policy post_images_delete on storage.objects for delete to authenticated
  using (bucket_id = 'post-images' and ((storage.foldername(name))[1] = auth.uid()::text or public.is_admin()));

-- ===== 5. 식사 신청 (간사용, 다음 주 것을 화요일 낮 12시까지) =====
create table if not exists public.meal_signups (
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  week_start date not null check (extract(isodow from week_start) = 1),   -- 신청하는 주의 월요일
  picks text[] not null default '{}',                                      -- 예: '2026-12-28:L' (B 아침, L 점심, D 저녁). 비어 있으면 "이번 주는 식사 안 함"
  updated_at timestamptz not null default now(),
  primary key (user_id, week_start)
);

create or replace function public.meal_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  kst_now timestamp := (now() at time zone 'Asia/Seoul');
  next_mon date := (date_trunc('week', kst_now) + interval '7 days')::date;
  deadline timestamp;
  p text;
begin
  if not public.is_admin() then
    if coalesce((select role_title from public.profiles where id = auth.uid()), '') <> '간사' then
      raise exception '식사 신청은 간사 계정만 할 수 있어요';
    end if;
  end if;
  if new.week_start <> next_mon then
    raise exception '다음 주 식사만 신청할 수 있어요';
  end if;
  deadline := (new.week_start - 6)::timestamp + time '12:00';          -- 그 전 주 화요일 낮 12시(한국 시간)
  if kst_now >= deadline then
    raise exception '신청 시간이 지났어요 (화요일 낮 12시 마감)';
  end if;
  foreach p in array new.picks loop
    if p !~ '^\d{4}-\d{2}-\d{2}:[BLD]$' or substr(p, 1, 10)::date < new.week_start or substr(p, 1, 10)::date > new.week_start + 6 then
      raise exception '식사 선택 값이 올바르지 않아요';
    end if;
  end loop;
  new.picks := (select coalesce(array_agg(distinct x order by x), '{}') from unnest(new.picks) x);
  new.updated_at := now();
  return new;
end $$;
revoke execute on function public.meal_guard() from public, anon, authenticated;
drop trigger if exists meal_guard_t on public.meal_signups;
create trigger meal_guard_t before insert or update on public.meal_signups for each row execute function public.meal_guard();

alter table public.meal_signups enable row level security;
revoke all on public.meal_signups from anon, authenticated;
grant select on public.meal_signups to authenticated;
grant insert (week_start, picks) on public.meal_signups to authenticated;
grant update (picks) on public.meal_signups to authenticated;
drop policy if exists meal_select on public.meal_signups;
drop policy if exists meal_insert on public.meal_signups;
drop policy if exists meal_update on public.meal_signups;
create policy meal_select on public.meal_signups for select to authenticated using (user_id = auth.uid() or public.is_admin());
create policy meal_insert on public.meal_signups for insert to authenticated with check (user_id = auth.uid());
create policy meal_update on public.meal_signups for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- 관리자는 가입자 목록(이름·구분·소속·호실)을 이미 읽을 수 있다 (profiles_select). 미신청자 명단은 앱에서 계산한다.
