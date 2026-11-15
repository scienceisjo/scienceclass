-- ══════════════════════════════════════════════════════════════════════════
--  자유 질문게시판 — Supabase 준비 (딱 한 번만 실행하면 됩니다)
--
--  실행하는 곳: Supabase → 프로젝트 hmzklbrksfdhzsgwzfyg (칭찬 도장판·진도 트래커·수업 기록과 같은 곳)
--               → 왼쪽 메뉴 SQL Editor → New query → 아래 전체를 붙여넣고 Run
--
--  하는 일: 과학 시간 메인 「자유 질문게시판」. 단원·과목을 정하지 않고 아무 질문이나 올리고, 선생님이 답한다.
--  · 질문 쓰기: 로그인한 학생(질문나무 계정). 하루 10개까지. 학년·반은 계정(profiles)에서 서버가 채운다.
--  · 보기: 누구나 — 단 「비밀글」과 선생님이 숨긴 글은 쓴 학생 본인과 선생님만.
--  · 화면에는 이름을 보여 주지 않는다(「2학년 3반 학생」까지만). 이름은 표에 저장하지도 않는다.
--  · 답하기·숨기기: 선생님 계정만(public.is_teacher()).
--  · 학생은 선생님 답이 달리기 전까지 자기 글을 고치거나 지울 수 있다.
-- ══════════════════════════════════════════════════════════════════════════

create table if not exists public.qna_posts (
  id          bigint generated always as identity primary key,
  owner       uuid        not null default auth.uid() references auth.users(id) on delete cascade,
  grade       smallint,
  cls         smallint,
  title       text        not null check (char_length(title) between 2 and 80),
  body        text        not null check (char_length(body)  between 5 and 2000),
  secret      boolean     not null default false,
  hidden      boolean     not null default false,
  answer      text        check (answer is null or char_length(answer) <= 4000),
  answered_at timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists qna_posts_created_idx on public.qna_posts (created_at desc);
create index if not exists qna_posts_owner_idx   on public.qna_posts (owner);

alter table public.qna_posts enable row level security;
drop policy if exists "자유질문 보기" on public.qna_posts;
create policy "자유질문 보기" on public.qna_posts for select
  using ((not secret and not hidden) or owner = auth.uid() or public.is_teacher());

-- 표는 읽기만 열고, 쓰기는 아래 함수로만 (학년·반·시각·답 칸을 학생이 속이지 못하게)
revoke all on public.qna_posts from anon, authenticated;
grant select on public.qna_posts to anon, authenticated;
grant all on public.qna_posts to service_role;

-- 질문 올리기
create or replace function public.qna_ask(p_title text, p_body text, p_secret boolean default false)
returns bigint language plpgsql security definer set search_path = public as $$
declare g smallint; c smallint; new_id bigint;
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  if (select count(*) from qna_posts where owner = auth.uid() and created_at > now() - interval '1 day') >= 10 then
    raise exception '질문은 하루에 10개까지 올릴 수 있어요';
  end if;
  select p.grade, p.class_no into g, c from profiles p where p.id = auth.uid();
  insert into qna_posts(owner, grade, cls, title, body, secret)
  values (auth.uid(), g, c, btrim(p_title), btrim(p_body), coalesce(p_secret, false))
  returning id into new_id;
  return new_id;
end $$;

-- 내 질문 고치기 (답이 달리기 전까지)
create or replace function public.qna_edit(p_id bigint, p_title text, p_body text, p_secret boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  update qna_posts set title = btrim(p_title), body = btrim(p_body), secret = coalesce(p_secret, secret), updated_at = now()
   where id = p_id and owner = auth.uid() and answer is null;
  if not found then raise exception '고칠 수 없어요(내 글이 아니거나 이미 답이 달렸어요)'; end if;
end $$;

-- 내 질문 지우기 (답이 달리기 전까지) · 선생님은 언제나
create or replace function public.qna_delete(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from qna_posts where id = p_id and ((owner = auth.uid() and answer is null) or public.is_teacher());
  if not found then raise exception '지울 수 없어요(내 글이 아니거나 이미 답이 달렸어요)'; end if;
end $$;

-- 선생님 답 달기·고치기 (빈 글이면 답 지우기)
create or replace function public.qna_answer(p_id bigint, p_answer text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_teacher() then raise exception '선생님만 답할 수 있어요'; end if;
  update qna_posts set answer = nullif(btrim(coalesce(p_answer, '')), ''),
         answered_at = case when nullif(btrim(coalesce(p_answer, '')), '') is null then null else now() end,
         updated_at = now()
   where id = p_id;
end $$;

-- 선생님 숨기기·되돌리기 (장난글 등 — 쓴 학생과 선생님에게만 보임)
create or replace function public.qna_hide(p_id bigint, p_hidden boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_teacher() then raise exception '선생님만 할 수 있어요'; end if;
  update qna_posts set hidden = coalesce(p_hidden, true), updated_at = now() where id = p_id;
end $$;

-- 지금 로그인한 계정이 선생님인지 (게시판 화면이 답하기 칸을 띄울지 정할 때)
create or replace function public.qna_am_teacher()
returns boolean language sql stable security definer set search_path = public as $$ select public.is_teacher() $$;

revoke all on function public.qna_ask(text, text, boolean), public.qna_edit(bigint, text, text, boolean), public.qna_delete(bigint),
                       public.qna_answer(bigint, text), public.qna_hide(bigint, boolean), public.qna_am_teacher() from public, anon;
grant execute on function public.qna_ask(text, text, boolean), public.qna_edit(bigint, text, text, boolean), public.qna_delete(bigint),
                          public.qna_answer(bigint, text), public.qna_hide(bigint, boolean), public.qna_am_teacher() to authenticated;

select count(*) as "자유질문 글 수" from public.qna_posts;
-- ══════════════════════════════════════════════════════════════════════════
--  끝. 「자유질문 글 수 0」이 나오면 성공이에요.
-- ══════════════════════════════════════════════════════════════════════════
