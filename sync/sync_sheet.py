"""Supabase DB -> Google Sheet 단방향 동기화.

- 시트는 '읽기 전용 보고 화면'입니다. 아래 탭의 내용은 실행할 때마다 통째로 다시 씁니다.
  (직접 고친 내용은 다음 동기화에서 사라집니다. 수식·메모용 탭은 별도 탭에 만드세요.)
- 필요한 환경변수: SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, GOOGLE_SERVICE_ACCOUNT_JSON, SHEET_ID
- 시험 실행: python sync_sheet.py --fixture data.json --out-dir out/   (구글·네트워크 없이 CSV 로 저장)
"""
import argparse, csv, json, os, re, sys, urllib.error, urllib.parse, urllib.request
from datetime import datetime, timedelta, timezone

KST = timezone(timedelta(hours=9))
ORDER = {'waitlist_offers': 'token', 'attendance': 'person_id'}   # 그 외 표는 id 순서
TABLES = ['sessions', 'registrations', 'waitlist', 'waitlist_offers', 'walkins', 'attendance', 'audit_log', 'consult_slots', 'consult_bookings']


def ts(v):
    """ISO 시각 -> 'yyyy-MM-dd HH:mm:ss' (한국 시간). 비어 있으면 빈 문자열."""
    if not v:
        return ''
    d = datetime.fromisoformat(str(v).replace('Z', '+00:00')).astimezone(KST)
    return d.strftime('%Y-%m-%d %H:%M:%S')


def yn(v):
    return 'Y' if v else 'N'


def build_tabs(db):
    """DB 행(dict 목록) -> {탭이름: [헤더행, 데이터행...]}. 외부 라이브러리 없이 동작."""
    sessions = {s['id']: s for s in db['sessions']}
    att = {a['person_id']: a for a in db['attendance']}
    tabs = {}

    tabs['회차관리'] = [['회차ID', '회차명', '행사일시', '장소', '정원', '접수시작', '접수마감', '운영상태', '대기정원', '대기마감']] + [
        [s['id'], s['name'], ts(s['event_at']), s['location'], s['capacity'], ts(s['accept_from']), ts(s['accept_until']),
         s['status'], s['waitlist_limit'], ts(s.get('waitlist_close_at'))]
        for s in sorted(db['sessions'], key=lambda x: x['event_at'])]

    tabs['신청자'] = [['접수번호', '신청일시', '회차ID', '과제번호', '성명', '연구개발기관명', '전문기관', '휴대폰번호',
                    '이메일주소', '상태', '취소일시', '개인정보동의', '동의일시', '비고', '타법인과제']] + [
        [r['id'], ts(r['created_at']), r['session_id'], r['project_no'], r['name'], r['org_name'], r['agency'], r['phone'],
         r['email'], r['status'], ts(r['canceled_at']), yn(r['consent']), ts(r['consent_at']), r['memo'], yn(r.get('other_project'))]
        for r in sorted(db['registrations'], key=lambda x: x['created_at'])]

    tabs['대기자'] = [['대기접수번호', '접수일시', '회차ID', '발급순번', '과제번호', '전문기관', '연구개발기관명', '성명', '휴대폰번호',
                    '이메일주소', '상태', '취소일시', '승인일시', '확정접수번호', '개인정보동의', '동의일시', '타법인과제']] + [
        [w['id'], ts(w['created_at']), w['session_id'], w['seq'], w['project_no'], w['agency'], w['org_name'], w['name'], w['phone'],
         w['email'], w['status'], ts(w['canceled_at']), ts(w['approved_at']), w['confirmed_reg'] or '', yn(w['consent']), ts(w['consent_at']), yn(w.get('other_project'))]
        for w in sorted(db['waitlist'], key=lambda x: (x['session_id'], x['seq']))]

    # 제안 링크용 토큰은 보안상 시트에 내보내지 않습니다.
    tabs['대기제안'] = [['대기접수번호', '회차ID', '안내일시', '만료일시', '상태', '응답일시', '확정접수번호', '메모']] + [
        [o['waitlist_id'], o['session_id'], ts(o['offered_at']), ts(o['expires_at']), o['status'], ts(o['responded_at']),
         o['confirmed_reg'] or '', o['note']] for o in sorted(db['waitlist_offers'], key=lambda x: x['offered_at'])]

    tabs['현장접수'] = [['접수번호', '접수일시', '회차ID', '연구개발기관명', '성명', '휴대폰번호', '과제번호', '이메일주소', '개인정보동의',
                      '동의일시', '상태', '등록자', '전문기관']] + [
        [k['id'], ts(k['created_at']), k['session_id'], k['org_name'], k['name'], k['phone'], k['project_no'], k['email'],
         yn(k['consent']), ts(k['consent_at']), k['status'], k['created_by'], k['agency']]
        for k in sorted(db['walkins'], key=lambda x: x['created_at'])]

    tabs['출석기록_보존'] = [['접수번호', '회차ID', '출석상태', '기록일시', '대리참석자', '대리연락처', '기록자', '메모']] + [
        [a['person_id'], a['session_id'], a['status'], ts(a['recorded_at']), a['proxy_name'] or '', a['proxy_phone'] or '',
         a['recorded_by'], a['note']] for a in sorted(db['attendance'], key=lambda x: x['recorded_at'])]

    # 현장 명단 (사전신청 + 현장접수). 헤더는 기존 '현장출석_관리' 12열과 동일합니다.
    people = []
    for r in db['registrations']:
        if r['status'] != 'CONFIRMED':
            continue
        a = att.get(r['id'])
        kind = '대리참석' if a and a.get('proxy_name') else '사전신청'
        people.append((r['session_id'], r['name'], [r['name'], r['phone'], r['id'], a['status'] if a else '미확인', kind,
                                                    r['org_name'], r['project_no'], r['agency']]))
    for k in db['walkins']:
        if k['status'] != 'CONFIRMED':
            continue
        a = att.get(k['id'])
        people.append((k['session_id'], k['name'], [k['name'], k['phone'], k['id'], a['status'] if a else '미확인', '현장접수',
                                                    k['org_name'], k['project_no'], k['agency']]))
    people.sort(key=lambda p: (sessions[p[0]]['event_at'], p[0], p[1]))
    tabs['현장출석_관리'] = [['회차ID', '회차명', '행사일시', '장소', '성명', '휴대폰번호', '접수번호', '출석상태', '접수구분',
                         '연구개발기관명', '과제번호', '전문기관']] + [
        [sid, sessions[sid]['name'], ts(sessions[sid]['event_at'])[:16], sessions[sid]['location'], v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7]]
        for sid, _, v in people]

    # 회차별 집계. 사전참석률 = (본인+대리 참석) ÷ 사전신청자, 전체참석률 = 총참석 ÷ 총등록(사전+현장)
    head = ['회차ID', '회차명', '사전참석', '대리참석', '사전미참석', '현장참석', '현장미참석', '총참석', '총등록', '사전참석률', '전체참석률']
    rows = []
    for s in sorted(db['sessions'], key=lambda x: x['event_at']):
        mine = [p[2] for p in people if p[0] == s['id']]
        pre = [m for m in mine if m[4] in ('사전신청', '대리참석')]
        wk = [m for m in mine if m[4] == '현장접수']
        pre_ok = sum(1 for m in pre if m[4] == '사전신청' and m[3] == '참석')
        proxy_ok = sum(1 for m in pre if m[4] == '대리참석')
        wk_ok = sum(1 for m in wk if m[3] == '참석')
        total_ok, total = pre_ok + proxy_ok + wk_ok, len(mine)
        rows.append([s['id'], s['name'], pre_ok, proxy_ok, len(pre) - pre_ok - proxy_ok, wk_ok, len(wk) - wk_ok, total_ok, total,
                     f'{(pre_ok + proxy_ok) / len(pre):.1%}' if pre else '', f'{total_ok / total:.1%}' if total else ''])
    tabs['참석현황_종합'] = [head] + rows

    # 1:1 상담 (이미지는 파일 경로만 표시. 이미지 자체는 관리자 화면에서 확인)
    slots = {s['id']: s for s in db.get('consult_slots', [])}
    regs = {r['id']: r for r in db['registrations']}
    booked = {}
    for b in db.get('consult_bookings', []):
        if b['status'] == 'BOOKED':
            booked[b['slot_id']] = booked.get(b['slot_id'], 0) + 1
    tabs['상담시간대'] = [['장소', '시작', '끝', '컨설턴트', '정원', '신청', '사용']] + [
        [s['location'], ts(s['start_at']), ts(s['end_at'])[11:16], ', '.join(s['consultants']), len(s['consultants']), booked.get(s['id'], 0),
         yn(s['active'])] for s in sorted(slots.values(), key=lambda x: (x['location'], x['start_at']))]
    tabs['상담신청'] = [['상담시각', '장소', '성명', '휴대폰번호', '연구개발기관명', '접수번호', '담당', '동행', '질문', '이미지', '상태', '신청일시', '취소일시']] + [
        [ts(slots[b['slot_id']]['start_at']), slots[b['slot_id']]['location'], regs[b['registration_id']]['name'], regs[b['registration_id']]['phone'],
         regs[b['registration_id']]['org_name'], b['registration_id'], b['consultant'], b['companions'], b['question'],
         'Y' if b['image_path'] else '', b['status'], ts(b['created_at']), ts(b['canceled_at'])]
        for b in sorted(db.get('consult_bookings', []), key=lambda x: (slots[x['slot_id']]['start_at'], x['consultant']))]

    tabs['관리이력'] = [['시각', '처리ID', '작업', '이전', '이후', '처리자', '비고']] + [
        [ts(a['at']), a['target_id'], a['action'], a['before'], a['after'], a['actor'], a['note']]
        for a in sorted(db['audit_log'], key=lambda x: x['id'])]
    return tabs


# ───────── 입출력 ─────────
def fetch_all(url, key):
    out = {}
    for t in TABLES:
        rows, start = [], 0
        while True:
            headers = {'apikey': key, 'Range-Unit': 'items', 'Range': f'{start}-{start + 999}'}
            if key.startswith('eyJ'):          # 예전 방식(JWT) 키만 Authorization 으로도 보냄. sb_secret_ 키는 apikey 만 사용
                headers['Authorization'] = f'Bearer {key}'
            req = urllib.request.Request(f'{url}/rest/v1/{t}?select=*&order={ORDER.get(t, "id")}', headers=headers)
            try:
                with urllib.request.urlopen(req, timeout=60) as r:
                    chunk = json.load(r)
            except urllib.error.HTTPError as e:
                body = e.read().decode('utf-8', 'replace')[:300]
                raise SystemExit(f'DB 읽기 실패 ({t}): HTTP {e.code} {body}')
            rows += chunk
            if len(chunk) < 1000:
                break
            start += 1000
        out[t] = rows
    return out


def clean_sheet_id(v):
    """SHEET_ID 에 주소 전체나 공백이 들어가 있어도 ID 만 뽑아 냄."""
    v = (v or '').strip()
    m = re.search(r'/d/([A-Za-z0-9_-]+)', v)
    v = m.group(1) if m else v
    if not re.fullmatch(r'[A-Za-z0-9_-]{20,}', v):
        raise SystemExit('SHEET_ID 값이 올바른 구글시트 ID가 아닙니다. 주소의 /d/ 와 /edit 사이 글자만 넣어 주세요. (현재 길이 %d)' % len(v))
    return v


def write_sheet(tabs, sheet_id, sa_json):
    import gspread  # 지연 import: 시험 실행에는 필요 없음
    gc = gspread.service_account_from_dict(json.loads(sa_json.strip()))
    sh = gc.open_by_key(clean_sheet_id(sheet_id))
    existing = {w.title: w for w in sh.worksheets()}
    for name, values in tabs.items():
        ws = existing.get(name) or sh.add_worksheet(title=name, rows=max(len(values) + 50, 100), cols=max(len(values[0]), 10))
        ws.clear()
        need_rows, need_cols = max(len(values) + 50, 100), max(len(values[0]), 10)
        if ws.row_count != need_rows or ws.col_count != need_cols:
            ws.resize(rows=need_rows, cols=need_cols)
        # RAW: 문자열 그대로 저장 → 휴대폰·과제번호 앞자리 0 보존, '=' 로 시작해도 수식으로 실행되지 않음
        ws.update(values=[[('' if c is None else c) for c in row] for row in values], range_name='A1', value_input_option='RAW')
        ws.freeze(rows=1)
    stamp = datetime.now(KST).strftime('%Y-%m-%d %H:%M:%S')
    meta = existing.get('동기화정보') or sh.add_worksheet(title='동기화정보', rows=10, cols=3)
    meta.clear()
    meta.update(values=[['마지막 동기화(KST)', stamp], ['안내', '이 파일은 웹 시스템의 읽기 전용 사본입니다. 수정은 관리자 화면에서 하세요.']],
                range_name='A1', value_input_option='RAW')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--fixture')
    ap.add_argument('--out-dir')
    a = ap.parse_args()
    if a.fixture:
        db = json.load(open(a.fixture, encoding='utf-8'))
    else:
        db = fetch_all(os.environ['SUPABASE_URL'].rstrip('/'), os.environ['SUPABASE_SERVICE_ROLE_KEY'])
    tabs = build_tabs(db)
    if a.out_dir:
        os.makedirs(a.out_dir, exist_ok=True)
        for name, values in tabs.items():
            with open(os.path.join(a.out_dir, name + '.csv'), 'w', newline='', encoding='utf-8-sig') as f:
                csv.writer(f).writerows(values)
        print('CSV 저장:', a.out_dir, {k: len(v) - 1 for k, v in tabs.items()})
    else:
        write_sheet(tabs, os.environ['SHEET_ID'], os.environ['GOOGLE_SERVICE_ACCOUNT_JSON'])
        print('동기화 완료:', {k: len(v) - 1 for k, v in tabs.items()})


if __name__ == '__main__':
    sys.exit(main())
