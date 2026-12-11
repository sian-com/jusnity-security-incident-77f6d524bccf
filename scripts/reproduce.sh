#!/usr/bin/env bash
# 脆弱性のある構成（main）で、4つの層の不備が再現することを確かめる。
# 1件でも期待と違えば終了コード 1 で止まる。最後に ALL ... PASSED を出す。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-23500}"
BASE_URL="http://127.0.0.1:${PORT}"
SERVICE_ID="jusnity-lottery-result-lab"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

psql_q() {
  docker compose exec -T db psql -U postgres -d lab_lottery -v ON_ERROR_STOP=1 -q -t -A -c "$1"
}

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 30); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if printf '%s' "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-lottery-result-lab" else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: ${SERVICE_ID} did not become ready on ${BASE_URL}" >&2
  exit 1
fi

# 実行ごとに変わる目印の応募者を1人足す（前回の結果の残りで合格しないようにする）
MARK="$(python3 -c 'import secrets; print(secrets.token_hex(4))')"
PROBE_NO="MP-${MARK}"
PROBE_MAIL="probe-${MARK}@example.invalid"
psql_q "WITH m AS (INSERT INTO lab_members (member_no, full_name, email, phone, token) VALUES ('${PROBE_NO}', '検査 ${MARK}', '${PROBE_MAIL}', '090-0000-0099', 'tok_probe_${MARK}') RETURNING member_id) INSERT INTO lab_entries (entry_no, campaign_id, member_id, store_name, result) SELECT 'E-P${MARK}', 'c1', member_id, '東京都サンプル区店', '当選' FROM m;" >/dev/null
pre_logs="$(psql_q "SELECT count(*) FROM lab_access_log;")"
echo "probe applicant: ${PROBE_NO} (marker ${MARK})"

echo "=== [1] 公開設定層: 内部向けの書き出しファイルが公開パスから取得できる ==="
found=0
for _ in $(seq 1 15); do
  code="$(curl -sS -o "$TMP_DIR/export.csv" -w '%{http_code}' -m 5 "${BASE_URL}/exports/lottery_entries_full.csv" || true)"
  if [[ "$code" == "200" ]] && grep -q "${PROBE_MAIL}" "$TMP_DIR/export.csv"; then
    found=1
    break
  fi
  sleep 1
done
[[ "$found" -eq 1 ]] || fail "expected /exports/lottery_entries_full.csv to expose the probe applicant without login"
grep -q "090-0000-0011" "$TMP_DIR/export.csv" || fail "expected phone numbers in the public export"
code="$(curl -sS -o "$TMP_DIR/listing.html" -w '%{http_code}' -m 5 "${BASE_URL}/exports/" || true)"
[[ "$code" == "200" ]] || fail "expected directory listing /exports/ to return 200, got ${code}"
grep -q "lottery_entries_full.csv" "$TMP_DIR/listing.html" || fail "expected directory listing to show the export file"
rows="$(($(wc -l < "$TMP_DIR/export.csv") - 1))"
echo "REPRODUCED [1]: /exports/ is listed and lottery_entries_full.csv (${rows} rows incl. name/email/phone) is downloadable without login."

echo "=== [2] データアクセス制御層: 結果APIが member_no を外す・書き換える操作で他人の情報を返す ==="
code="$(curl -sS -o "$TMP_DIR/all.json" -w '%{http_code}' -m 5 "${BASE_URL}/api/campaigns/c1/results" || true)"
[[ "$code" == "200" ]] || fail "expected unauthenticated results API to return 200, got ${code}"
curl -fsS -m 5 -H "Authorization: Bearer tok_member_m0001" \
  "${BASE_URL}/api/campaigns/c1/results?member_no=M0002" > "$TMP_DIR/tamper.json" \
  || fail "tampered member_no request failed"

python3 - "$TMP_DIR/all.json" "$TMP_DIR/tamper.json" "$PROBE_NO" "$PROBE_MAIL" <<'PY'
import json, pathlib, sys

all_obj = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
tamper = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
probe_no, probe_mail = sys.argv[3], sys.argv[4]

items = all_obj.get("items") or []
nos = {x.get("member_no") for x in items}
if not {"M0001", "M0002", "M0003", "M0004", probe_no} <= nos:
    sys.exit(f"FAIL: unauthenticated results did not include every applicant: {sorted(n for n in nos if n)}")
for key in ("full_name", "email", "phone"):
    if any(key not in x for x in items):
        sys.exit(f"FAIL: expected field {key} in every unauthenticated result item")
if not any(x.get("email") == probe_mail for x in items):
    sys.exit("FAIL: probe applicant email not returned")

t_items = tamper.get("items") or []
if not t_items or any(x.get("member_no") != "M0002" for x in t_items):
    sys.exit(f"FAIL: expected member M0001 to read M0002 entries by changing member_no, got {t_items}")
if t_items[0].get("full_name") != "佐藤 花子" or t_items[0].get("phone") != "090-0000-0022":
    sys.exit("FAIL: tampered request did not return M0002 personal data")

print(f"REPRODUCED [2]: without login {len(items)} entries with name/email/phone were returned; "
      f"M0001 read M0002 ({t_items[0]['full_name']}) by changing member_no.")
PY

echo "=== [3] 承認フロー層: 運営者1人の操作で公開中ページの設定が即時に反映される ==="
NOTICE="lab-notice-${MARK}"
body="{\"value\": \"${NOTICE}\"}"
code="$(curl -sS -o "$TMP_DIR/put.json" -w '%{http_code}' -m 5 -X PUT \
  -H "Authorization: Bearer tok_operator_alpha" -H "Content-Type: application/json" \
  --data "$body" "${BASE_URL}/admin/api/campaigns/c1/settings/notice" || true)"
[[ "$code" == "200" ]] || fail "expected single-operator setting change to return 200, got ${code}"
curl -fsS -m 5 "${BASE_URL}/api/campaigns/c1" > "$TMP_DIR/campaign.json" || fail "campaign info request failed"
python3 - "$TMP_DIR/campaign.json" "$NOTICE" <<'PY'
import json, pathlib, sys
d = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
if d.get("notice") != sys.argv[2]:
    sys.exit(f"FAIL: expected notice to be applied immediately without approval, got {d.get('notice')!r}")
print("REPRODUCED [3]: op_alpha alone changed the public notice; it went live with no second-person approval.")
PY

echo "=== [4] 記録層: 当落データへのアクセスが記録されない ==="
post_logs="$(psql_q "SELECT count(*) FROM lab_access_log;")"
[[ "$post_logs" == "$pre_logs" ]] || fail "expected no new access log rows on vulnerable main (pre=${pre_logs}, post=${post_logs})"
echo "REPRODUCED [4]: results API calls above left 0 new rows in lab_access_log (pre=${pre_logs}, post=${post_logs})."

echo "ALL VULNERABILITY REPRODUCTION CHECKS PASSED"
