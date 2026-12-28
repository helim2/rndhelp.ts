#!/bin/sh
# 사용: PGHOST=... PGPORT=... PGUSER=... sh supabase/tests/run.sh   (임시 DB 를 만들어 전체 테스트 실행)
set -e
D=$(dirname "$0")
dropdb --if-exists seol_t; createdb seol_t
for f in $D/00_stub_supabase.sql $D/../migrations/0001_schema.sql $D/../migrations/0002_functions.sql $D/../migrations/0003_admin_lists_cron.sql $D/../migrations/0004_consult.sql $D/../migrations/0005_offer_link.sql $D/../migrations/0006_grants.sql $D/../migrations/0007_storage_staff.sql $D/../migrations/0008_report.sql $D/../migrations/0009_other_projects.sql $D/../migrations/0010_reg_month.sql $D/../migrations/0011_consultant.sql $D/../migrations/0012_shared_consultant.sql $D/helpers_admin.sql $D/01_rules.sql $D/02_permissions.sql $D/03_consult.sql $D/04_offer_link.sql $D/05_report.sql $D/06_other.sql $D/07_consultant.sql; do
  [ -f "$f" ] && psql -v ON_ERROR_STOP=1 -q -d seol_t -f "$f" 2>&1 | sed 's/^psql:[^ ]* //'
done
