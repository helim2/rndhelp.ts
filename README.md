# 설명회 관리 시스템 (GitHub Pages + Supabase)

사전 신청·조회·취소, 대기 신청과 자동 제안, 현장접수·출석 체크를 하나로 합친 시스템입니다.
구글시트는 **읽기 전용 보고 화면**으로, 15분마다 자동 동기화됩니다.

```
참가자 ─ GitHub Pages(web/) ─┐
직원   ─ staff.html          ├─ Supabase(Postgres 규칙 함수 · 로그인 · 10분 주기 대기 제안)
관리자 ─ admin.html          ┘            │
                                 GitHub Actions(15분) ─ 구글시트(읽기 전용 사본)
```

## 폴더
| 경로 | 내용 |
|---|---|
| `supabase/migrations/` | 0001 테이블 · 0002 규칙 함수 · 0003 관리자 목록·자동 제안 예약 · 0004 1:1 상담·끝 4자리 검색 |
| `supabase/tests/` | 규칙 테스트 92개 (`sh supabase/tests/run.sh`, PostgreSQL 16 필요) |
| `supabase/seed_example.sql` | 회차·과제·직원 등록 예시 |
| `web/` | 정적 화면: `index.html`(신청·조회·취소) `offer.html`(대기 제안 응답) `consult.html`(1:1 맞춤 상담 신청) `staff.html`(현장 출석·접수, 끝 4자리 검색) `admin.html`(관리) |
| `sync/` | DB → 구글시트 동기화 |
| `.github/workflows/` | 시트 동기화 · 사이트 배포 · DB 테스트 |

## 설치 순서
0. SQL 은 `0004` 까지 순서대로 실행합니다. (이미지 저장용 `consult-images` 비공개 버킷이 자동으로 만들어집니다.)
1. **Supabase 프로젝트 만들기** — 리전은 *Northeast Asia (Seoul)*. 만들 때 정한 DB 비밀번호는 따로 보관하세요.
2. **SQL 실행** — SQL Editor 에서 `0001` → `0002` → `0003` 순서로 각각 실행. (0003 의 자동 제안 예약은 *Database → Extensions* 에서 `pg_cron` 을 켠 뒤 0003 을 다시 실행하면 등록됩니다.)
3. **로그인 설정** — Authentication → Sign In / Providers → Email 사용, *Allow new users to sign up* 은 **끄기**. (직원은 이메일+비밀번호 방식이라 메일 발송이 필요 없습니다.)
4. **직원 등록** — Authentication → Users → *Add user → Create new user* (이메일·비밀번호, *Auto Confirm User* 체크) → SQL Editor 에서 `insert into staff(user_id,email,role) select id,email,'admin' from auth.users where email='…';` 실행. `admin` 은 관리자, `staff` 는 현장 출석·접수만 가능.
5. **회차·과제 등록** — `seed_example.sql` 을 고쳐 실행하고, 과제 목록은 CSV 로 가져오기.
6. **`web/config.js`** 에 *Project Settings → API* 의 URL 과 **anon** 키를 넣습니다. (`service_role` 키는 절대 넣지 않습니다.)
7. **GitHub 저장소** — 코드를 올리고 *Settings → Pages → Source: GitHub Actions*. `main` 에 push 하면 자동 배포됩니다.
8. **구글시트 연결** — Google Cloud 에서 서비스 계정을 만들어 JSON 키를 받고, 대상 시트를 그 서비스 계정 이메일에 *편집자*로 공유. 저장소 *Settings → Secrets and variables → Actions* 에 4개 등록:
   `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `GOOGLE_SERVICE_ACCOUNT_JSON`, `SHEET_ID`.
   Actions 탭 → *구글시트 동기화* → *Run workflow* 로 첫 실행.

## 운영 규칙 (기존 Apps Script 와 동일하게 옮긴 것)
- 휴대폰번호는 모든 회차를 통틀어 **1건만** 신청 가능 (사전·현장·대기 서로 포함).
- 접수번호 `접두사_회차ID_순번`. 취소·회차 변경해도 번호는 유지, 취소된 번호는 재사용하지 않음.
- 온라인 취소는 **행사일 5일 전 23:59:59까지**. 이후에는 조회 화면에 문의처(전화·이메일)가 표시됩니다.
- 대기자가 있으면 일반 신청은 막히고, 취소가 나면 **첫 대기자에게 자동 제안**(응답 24시간, 행사 1시간 전이 한도). 무응답이면 대기가 취소되고 다음 사람에게 넘어갑니다.
- 행사 **24시간 전부터** 새 제안은 보내지 않습니다 (`settings.offer_stop_hours`, 0 이면 제한 없음).
- 대기 신청 마감은 회차별 `waitlist_close_at` (관리자 화면 → 회차 설정).
- 회차 변경: 접수 중인 회차로만 가능. 마감 후에는 관리자 화면에서 *강제 변경*(잔여석만 확인).
- 대리 참석: 출석 화면의 **대리** 버튼 (대리인 성명 입력) → 명단·집계에 '대리참석'으로 표시.

## 현장 접수: 끝 4자리 검색
`staff.html` 맨 위 **빠른 출석 접수** 칸에 휴대폰 끝 4자리를 누르면 그 회차 신청자가 바로 나옵니다.
- 1명이면 이름·기관·상담 시각이 보이고 **참석 처리** 한 번으로 끝납니다. (Enter 또는 버튼)
- 끝 4자리가 같은 사람이 여러 명이면 **이름 드롭다운**에서 고릅니다.
- *다른 회차 신청자도 찾기*를 켜면 다른 회차에 신청하고 온 분도 찾습니다.
- 일치하는 사람이 없으면 현장접수 등록 버튼이 나옵니다. (신규 등록은 중복 확인을 위해 번호 전체를 입력)

## 1:1 맞춤 상담 (`consult.html`)
- 설명회 **참석 확정자만** 성명+휴대폰으로 본인 확인 후 신청. 1인 1건, 오전/오후 탭에서 시간 선택, 동행 인원(기본 최대 3명), 컨설턴트 자동 배정(선착순).
- 신청·변경·취소 마감: **행사일 5일 전 0시** (`settings.consult_close_days`). 마감 후에는 문의처만 표시.
- 질문 작성(최대 2000자)과 이미지 1장(5MB 이하, 끌어놓기·붙여넣기 가능)은 신청 직후 또는 나중에, 상담 시작 전까지 수정 가능.
- 설명회 신청을 취소하거나 다른 장소·날짜 회차로 옮기면 상담도 자동 취소됩니다.
- 시간대는 관리자 화면 **1:1 상담** 탭에서 장소·날짜·시간·간격·점심 제외·컨설턴트 이름을 넣어 한 번에 만듭니다. 컨설턴트 수 = 같은 시간에 받을 수 있는 인원.
- 현장 명단과 끝 4자리 검색 결과에 상담 시각이 함께 표시됩니다. 시트에는 `상담시간대`·`상담신청` 탭이 추가됩니다.

## 아직 연결하지 않은 것
- **메일 발송** — 서비스·도메인이 정해지지 않아, 보낼 메일(대기 제안·확정·만료 등)은 `mail_outbox` 테이블에 쌓이기만 합니다. 대기 제안 링크는 `https://<배포주소>/offer.html?token=<payload.token>` 형식입니다.
- **참석 확인증 메일** — 같은 이유로 보류.

## 주의
- 시트 탭은 동기화 때마다 **통째로 덮어씁니다.** 탭에 열을 추가하거나 직접 고치지 마세요. 계산·메모는 별도 탭에서 하세요.
- 상담 이미지는 비공개 저장소에 무작위 이름으로 저장되며 직원 로그인 후에만 볼 수 있습니다. 행사 종료 후 보관 기간이 지나면 Supabase *Storage → consult-images* 에서 비우세요.
- 공개 저장소에 올려도 되는 값은 Supabase URL 과 anon 키뿐입니다. `service_role` 키와 구글 서비스 계정 JSON 은 GitHub Secrets 에만 넣습니다.
- 공개 저장소의 예약 실행은 저장소에 60일간 활동이 없으면 GitHub 가 멈춥니다. 멈추면 Actions 탭에서 다시 켜면 됩니다.
- `web/index.html` 의 개인정보 동의 문구는 예시입니다. 기존 신청 화면의 실제 문구로 바꿔 주세요.
