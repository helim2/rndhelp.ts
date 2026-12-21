-- 설명회 관리 시스템 - 1단계 스키마
-- 기존 Apps Script 규칙을 그대로 옮긴 것입니다 (주석에 원본 규칙 표기).
-- 모든 쓰기는 아래 RPC 함수(0002)로만 이루어지고, anon 에는 테이블 직접 접근 권한이 없습니다.

create extension if not exists pgcrypto;

-- ───────── 설정 ─────────
create table settings (
  key   text primary key,
  value text not null
);
insert into settings(key, value) values
  ('reg_prefix',         'Tsrnd_202612'),  -- 접수번호 접두사. 내년 설명회는 변경
  ('offer_hours',        '24'),            -- 대기 제안 응답 기한(시간)
  ('offer_stop_hours',   '24'),            -- 행사 N시간 전부터 새 제안 중단 (0 = 제한 없음)
  ('offer_min_minutes',  '10'),            -- 응답 시간이 이보다 짧으면 제안하지 않음
  ('offer_max_per_run',  '30'),
  ('contact_phone',      '02-6346-1182'),
  ('contact_email',      'info@rndhelp.co.kr');

-- ───────── 직원 ─────────
-- user_id 는 Supabase Auth 의 사용자 id. role: admin(전체) / staff(현장 출석·접수만)
create table staff (
  user_id uuid primary key,
  email   text,
  role    text not null check (role in ('admin','staff'))
);

-- ───────── 기준 정보 ─────────
create table agencies (name text primary key);
insert into agencies(name) values
  ('한국산업기술기획평가원(KEIT)'),('한국산업기술진흥원(KIAT)'),('한국에너지기술평가원(KETEP)'),
  ('한국보건산업진흥원(KHIDI)'),('중소기업기술정보진흥원(TIPA)'),('한국환경산업기술원(KEITI)'),
  ('농림식품기술기획평가원(IPET)'),('국토교통과학기술진흥원(KAIA)'),('해양수산과학기술진흥원(KIMST)'),
  ('정보통신기획평가원(IITP)'),('우주항공청(KASA)'),('과학기술사업화진흥원(COMPA)'),
  ('한국산업안전보건공단(KOSHA)');

create table sessions (
  id                text primary key check (id ~ '^[A-Za-z0-9-]+$'),
  name              text not null,
  event_at          timestamptz not null,
  location          text not null default '',
  capacity          int  not null check (capacity > 0),
  waitlist_limit    int  not null default 0 check (waitlist_limit >= 0),
  accept_from       timestamptz not null,
  accept_until      timestamptz not null,
  waitlist_close_at timestamptz,            -- 대기 신청 마감(비우면 일반 접수 마감과 동일)
  status            text not null default 'OPEN' check (status in ('OPEN','CLOSED')),
  check (accept_from <= accept_until)
);

-- 과제번호: 앞자리 0 보존을 위해 text. 비교는 upper(trim()) 기준 (poKey_)
create table projects (
  project_no text primary key,
  enabled    boolean not null default true
);
create table project_orgs (
  project_no text not null references projects(project_no) on delete cascade,
  org_name   text not null,
  agency     text not null references agencies(name),
  primary key (project_no, org_name)
);

-- ───────── 신청 원장 ─────────
create table reg_counters (
  session_id text primary key,
  last_seq   int not null default 0          -- 취소·삭제 후에도 번호 재사용 금지
);

create table registrations (
  id           text primary key,             -- 예: Tsrnd_202612_S001_001 (회차 변경 후에도 유지)
  session_id   text not null references sessions(id),
  project_no   text not null,
  name         text not null,
  org_name     text not null,
  agency       text not null references agencies(name),
  phone        text not null check (phone ~ '^010\d{8}$'),
  email        text not null,
  status       text not null default 'CONFIRMED' check (status in ('CONFIRMED','CANCELED')),
  memo         text not null default '',     -- 시트의 비고(예: 대리: 홍길동)
  consent      boolean not null default true,
  consent_at   timestamptz not null default now(),
  created_at   timestamptz not null default now(),
  canceled_at  timestamptz,
  request_key  uuid unique
);
-- 휴대폰번호 중복 차단: 모든 회차를 통틀어 CONFIRMED 는 번호당 1건
create unique index registrations_one_active_phone on registrations(phone) where status = 'CONFIRMED';
create index registrations_session on registrations(session_id) where status = 'CONFIRMED';

-- ───────── 대기 ─────────
create table waitlist (
  id            text primary key,            -- WAIT_S003_001
  session_id    text not null references sessions(id),
  seq           int  not null,
  project_no    text not null,
  org_name      text not null,
  agency        text not null references agencies(name),
  name          text not null,
  phone         text not null check (phone ~ '^010\d{8}$'),
  email         text not null,
  status        text not null default 'WAITING' check (status in ('WAITING','APPROVED','CANCELED')),
  confirmed_reg text references registrations(id),
  consent       boolean not null default true,
  consent_at    timestamptz not null default now(),
  created_at    timestamptz not null default now(),
  approved_at   timestamptz,
  canceled_at   timestamptz,
  request_key   uuid unique,
  unique (session_id, seq)
);
create unique index waitlist_one_active_phone on waitlist(phone) where status = 'WAITING';

create table waitlist_offers (
  token        uuid primary key default gen_random_uuid(),
  waitlist_id  text not null references waitlist(id),
  session_id   text not null,
  status       text not null default 'OFFERED'
               check (status in ('OFFERED','ACCEPTED','DECLINED','EXPIRED','WITHDRAWN','FAILED')),
  offered_at   timestamptz not null default now(),
  expires_at   timestamptz not null,
  responded_at timestamptz,
  note         text not null default '',
  confirmed_reg text
);
-- 한 번 안내한 사람에게는 다시 안내하지 않음
create unique index offers_once_per_waiter on waitlist_offers(waitlist_id);

-- ───────── 현장접수·출석 ─────────
create table walkin_counters (
  session_id text primary key,
  last_seq   int not null default 0
);
create table walkins (
  id          text primary key,              -- WALKIN_S003_001
  session_id  text not null references sessions(id),
  org_name    text not null,
  agency      text not null references agencies(name),
  name        text not null,
  phone       text not null check (phone ~ '^010\d{8}$'),
  project_no  text not null default '',
  email       text not null default '',
  status      text not null default 'CONFIRMED' check (status in ('CONFIRMED','CANCELED')),
  consent     boolean not null,
  consent_at  timestamptz not null default now(),
  created_at  timestamptz not null default now(),
  created_by  text not null default '',
  request_key uuid unique
);
create unique index walkins_one_active_phone on walkins(phone) where status = 'CONFIRMED';

-- 출석: 사람(접수번호 또는 현장접수번호)당 현재 상태 1건. 변경 이력은 audit_log 에 남김.
create table attendance (
  person_id   text primary key,
  person_kind text not null check (person_kind in ('사전신청','현장접수')),
  session_id  text not null references sessions(id),
  status      text not null check (status in ('참석','불참','미확인')),
  proxy_name  text,                           -- 대리 참석자 성명 (있으면 '대리참석')
  proxy_phone text,
  note        text not null default '',
  recorded_at timestamptz not null default now(),
  recorded_by text not null default ''
);

-- ───────── 이력·메일 대기열 ─────────
create table audit_log (
  id        bigserial primary key,
  at        timestamptz not null default now(),
  target_id text not null,
  action    text not null,
  before    text not null default '',
  after     text not null default '',
  actor     text not null default '',
  note      text not null default ''
);

-- 메일 서비스는 추후 결정. 지금은 발송할 내용만 쌓아 둡니다.
create table mail_outbox (
  id         bigserial primary key,
  created_at timestamptz not null default now(),
  kind       text not null,                   -- offer / promoted / expired / waitlist_received / confirmation ...
  to_email   text not null,
  payload    jsonb not null default '{}',
  sent_at    timestamptz,
  result     text not null default ''
);

-- ───────── 권한: 직접 접근 차단 (RPC 만 사용) ─────────
alter table settings         enable row level security;
alter table staff            enable row level security;
alter table agencies         enable row level security;
alter table sessions         enable row level security;
alter table projects         enable row level security;
alter table project_orgs     enable row level security;
alter table reg_counters     enable row level security;
alter table registrations    enable row level security;
alter table waitlist         enable row level security;
alter table waitlist_offers  enable row level security;
alter table walkin_counters  enable row level security;
alter table walkins          enable row level security;
alter table attendance       enable row level security;
alter table audit_log        enable row level security;
alter table mail_outbox      enable row level security;
-- 정책을 만들지 않으면 anon/authenticated 는 아무 행도 읽거나 쓸 수 없습니다.
-- (service_role 과 security definer 함수는 RLS 를 우회)
