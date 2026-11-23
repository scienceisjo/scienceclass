-- ══════════════════════════════════════════════════════════════════════════
--  랜덤 개념 디펜스 — Supabase 준비 (딱 한 번만 실행하면 됩니다)
--
--  실행하는 곳: Supabase → 프로젝트 hmzklbrksfdhzsgwzfyg (칭찬 도장판·진도 트래커·수업 기록과 같은 곳)
--               → 왼쪽 메뉴 SQL Editor → New query → 아래 전체를 붙여넣고 Run
--
--  하는 일
--  · 궁금해요 투표: 학생이 디벗에서 로그인(질문나무 계정)하고 개념을 고른다. 하루에 3개까지.
--    학년·반은 계정(profiles)에서 서버가 채운다. 날짜는 서버 시계(한국 시간)로만 적힌다.
--  · 칠판 화면은 「오늘 우리 반 개념별 표 수」만 받는다(누가 골랐는지는 내보내지 않는다).
--  · 설명한 개념 기록: 반마다 어떤 개념을 설명했는지 남긴다. 다음 뽑기에서 빠진다.
--    쓰기는 선생님 계정만(public.is_teacher()), 읽기는 누구나(학생 정보 없음 — 반·개념·날짜·분).
--  · 표는 직접 못 읽고 못 쓴다. 아래 함수로만.
-- ══════════════════════════════════════════════════════════════════════════

create table if not exists public.dfn_votes (
  owner      uuid        not null default auth.uid() references auth.users(id) on delete cascade,
  day        date        not null,
  topic      text        not null check (topic ~ '^[es][0-9]{2}$'),
  grade      smallint,
  cls        smallint,
  created_at timestamptz not null default now(),
  primary key (owner, day, topic)
);
create index if not exists dfn_votes_cls_idx on public.dfn_votes (grade, cls, day);

create table if not exists public.dfn_done (
  id         bigint generated always as identity primary key,
  grade      smallint    not null,
  cls        smallint    not null,
  topic      text        not null check (topic ~ '^[es][0-9]{2}$'),
  day        date        not null,
  minutes    smallint    not null default 0 check (minutes between 0 and 120),
  how        text        not null default 'random' check (how in ('random', 'vote', 'pick')),
  owner      uuid        default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  voided_at  timestamptz
);
create index if not exists dfn_done_cls_idx on public.dfn_done (grade, cls) where voided_at is null;

alter table public.dfn_votes enable row level security;
alter table public.dfn_done  enable row level security;
revoke all on public.dfn_votes from anon, authenticated;
revoke all on public.dfn_done  from anon, authenticated;
grant all on public.dfn_votes to service_role;
grant all on public.dfn_done  to service_role;

-- 오늘(한국 시간)
create or replace function public.dfn_today()
returns date language sql stable set search_path = public as $$ select (now() at time zone 'Asia/Seoul')::date $$;

-- 학생: 궁금해요 누르기 · 거두기 → 오늘 내가 고른 개수
create or replace function public.dfn_vote_set(p_topic text, p_on boolean)
returns int language plpgsql security definer set search_path = public as $$
declare g smallint; c smallint; d date := public.dfn_today(); n int;
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  if p_topic is null or p_topic !~ '^[es][0-9]{2}$' then raise exception '없는 개념이에요'; end if;
  select p.grade, p.class_no into g, c from profiles p where p.id = auth.uid();
  if g is null or c is null then raise exception '계정에 학년·반 정보가 없어요. 선생님께 말해 주세요'; end if;
  if coalesce(p_on, true) then
    if not exists (select 1 from dfn_votes where owner = auth.uid() and day = d and topic = p_topic) then
      if (select count(*) from dfn_votes where owner = auth.uid() and day = d) >= 3 then
        raise exception '궁금해요는 3개까지 고를 수 있어요. 하나를 빼고 골라 주세요';
      end if;
      insert into dfn_votes(owner, day, topic, grade, cls) values (auth.uid(), d, p_topic, g, c);
    end if;
  else
    delete from dfn_votes where owner = auth.uid() and day = d and topic = p_topic;
  end if;
  select count(*) into n from dfn_votes where owner = auth.uid() and day = d;
  return n;
end $$;

-- 학생: 오늘 내가 고른 개념
create or replace function public.dfn_my_votes()
returns setof text language sql stable security definer set search_path = public as $$
  select topic from dfn_votes where owner = auth.uid() and day = public.dfn_today() order by created_at
$$;

-- 칠판: 오늘 그 반의 개념별 표 수 {"voters": 12, "counts": {"e04": 5, ...}}
create or replace function public.dfn_counts(p_grade int, p_cls int)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'voters', (select count(distinct owner) from dfn_votes where grade = p_grade and cls = p_cls and day = public.dfn_today()),
    'counts', coalesce((select jsonb_object_agg(topic, n) from (
                 select topic, count(*)::int n from dfn_votes
                  where grade = p_grade and cls = p_cls and day = public.dfn_today() group by topic) x), '{}'::jsonb))
$$;

-- 누구나: 그 학년에서 반마다 설명한 개념
create or replace function public.dfn_done_list(p_grade int)
returns table(id bigint, cls smallint, topic text, day date, minutes smallint, how text)
language sql stable security definer set search_path = public as $$
  select d.id, d.cls, d.topic, d.day, d.minutes, d.how from dfn_done d
   where d.grade = p_grade and d.voided_at is null order by d.day, d.id
$$;

-- 선생님: 설명한 개념 남기기 (같은 반·같은 개념이 이미 있으면 그 줄 번호를 돌려준다)
create or replace function public.dfn_done_add(p_grade int, p_cls int, p_topic text, p_minutes int, p_how text, p_day date default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare old_id bigint; new_id bigint; d date := least(coalesce(p_day, public.dfn_today()), public.dfn_today());
begin
  if not public.is_teacher() then raise exception '선생님 계정으로만 남길 수 있어요'; end if;
  select id into old_id from dfn_done where grade = p_grade and cls = p_cls and topic = p_topic and voided_at is null limit 1;
  if old_id is not null then return old_id; end if;
  insert into dfn_done(grade, cls, topic, day, minutes, how)
  values (p_grade, p_cls, p_topic, d, greatest(0, least(coalesce(p_minutes, 0), 120)),
          case when p_how in ('random', 'vote', 'pick') then p_how else 'random' end)
  returning id into new_id;
  return new_id;
end $$;

-- 선생님: 기록 되돌리기(지우지 않고 voided_at 만 찍는다)
create or replace function public.dfn_done_undo(p_grade int, p_cls int, p_topic text)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.is_teacher() then raise exception '선생님 계정으로만 되돌릴 수 있어요'; end if;
  update dfn_done set voided_at = now() where grade = p_grade and cls = p_cls and topic = p_topic and voided_at is null;
  get diagnostics n = row_count;
  return n;
end $$;

-- 선생님: 오늘 그 반 투표 비우기
create or replace function public.dfn_votes_clear(p_grade int, p_cls int)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.is_teacher() then raise exception '선생님 계정으로만 비울 수 있어요'; end if;
  delete from dfn_votes where grade = p_grade and cls = p_cls and day = public.dfn_today();
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.dfn_am_teacher()
returns boolean language sql stable security definer set search_path = public as $$ select public.is_teacher() $$;

revoke all on function public.dfn_today(), public.dfn_vote_set(text, boolean), public.dfn_my_votes(), public.dfn_counts(int, int),
                       public.dfn_done_list(int), public.dfn_done_add(int, int, text, int, text, date), public.dfn_done_undo(int, int, text),
                       public.dfn_votes_clear(int, int), public.dfn_am_teacher() from public, anon, authenticated;
grant execute on function public.dfn_today(), public.dfn_counts(int, int), public.dfn_done_list(int) to anon, authenticated;
grant execute on function public.dfn_vote_set(text, boolean), public.dfn_my_votes(), public.dfn_done_add(int, int, text, int, text, date),
                          public.dfn_done_undo(int, int, text), public.dfn_votes_clear(int, int), public.dfn_am_teacher() to authenticated;

select (select count(*) from public.dfn_votes) as "투표 줄 수", (select count(*) from public.dfn_done) as "설명 기록 줄 수";
-- ══════════════════════════════════════════════════════════════════════════
--  끝. 「투표 줄 수 0 · 설명 기록 줄 수 0」이 나오면 성공이에요.
--  칠판 컴퓨터에 과학 시간 교사용(진도 트래커) 또는 칭찬 도장판 교사 로그인이 한 번 되어 있으면
--  설명 기록이 서버에 남아 다른 교실 칠판에서도 같은 기록을 봅니다.
-- ══════════════════════════════════════════════════════════════════════════
