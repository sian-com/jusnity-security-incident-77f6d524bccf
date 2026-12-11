#!/usr/bin/env bash
# 多層修正済みの構成（solution）で、4つの層の修正を1層ずつ確かめる。
# どの層を元に戻しても、その層の検査が落ちるように作っている。正常系（本人の取得・承認後の反映）も確かめる。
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

# usage: http_req <method> <outfile> <token or -> <path> [json body]
# 応答の本文を outfile、ヘッダを outfile.hdr に保存し、HTTP 状態を標準出力に出す
http_req() {
  if [[ "$#" -lt 4 || "$#" -gt 5 ]]; then
    echo "http_req: bad arguments ($#)" >&2
    exit 1
  fi
  local method="$1" out="$2" tok="$3" path="$4" body="${5:-}"
  local code
  if [[ "$tok" == "-" && -z "$body" ]]; then
    code="$(curl -sS --path-as-is -X "$method" -o "$out" -D "$out.hdr" -w '%{http_code}' -m 5 "${BASE_URL}${path}" 2>/dev/null || true)"
  elif [[ "$tok" == "-" ]]; then
    code="$(curl -sS --path-as-is -X "$method" -o "$out" -D "$out.hdr" -w '%{http_code}' -m 5 -H "Content-Type: application/json" --data "$body" "${BASE_URL}${path}" 2>/dev/null || true)"
  elif [[ -z "$body" ]]; then
    code="$(curl -sS --path-as-is -X "$method" -o "$out" -D "$out.hdr" -w '%{http_code}' -m 5 -H "Authorization: Bearer ${tok}" "${BASE_URL}${path}" 2>/dev/null || true)"
  else
    code="$(curl -sS --path-as-is -X "$method" -o "$out" -D "$out.hdr" -w '%{http_code}' -m 5 -H "Authorization: Bearer ${tok}" -H "Content-Type: application/json" --data "$body" "${BASE_URL}${path}" 2>/dev/null || true)"
  fi
  printf '%s' "${code:-000}"
}

# usage: expect_code <label> <expected> <actual>
expect_code() {
  if [[ "$#" -ne 3 ]]; then
    echo "expect_code: bad arguments ($#)" >&2
    exit 1
  fi
  [[ "$3" == "$2" ]] || fail "$1: expected HTTP $2, got $3"
}

# usage: expect_json <label> <file> <python expression over d>
expect_json() {
  python3 - "$1" "$2" "$3" <<'PY'
import json, pathlib, sys
label, path, expr = sys.argv[1:4]
try:
    d = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))
except Exception as exc:
    sys.exit(f"FAIL: {label}: response is not JSON ({exc})")
if not eval(expr, {"d": d}):
    sys.exit(f"FAIL: {label}: unexpected body {d!r}")
PY
}

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 30); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if printf '%s' "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-lottery-result-lab" and d.get("variant")=="hardened-solution" else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: ${SERVICE_ID} (hardened-solution) did not become ready on ${BASE_URL}" >&2
  exit 1
fi

# 実行ごとに変わる目印の応募者を1人足す（前回の結果の残りで合格しないようにする）
MARK="$(python3 -c 'import secrets; print(secrets.token_hex(4))')"
PROBE_NO="MP-${MARK}"
PROBE_MAIL="probe-${MARK}@example.invalid"
PROBE_TOKEN="tok_probe_${MARK}"
psql_q "WITH m AS (INSERT INTO lab_members (member_no, full_name, email, phone, token) VALUES ('${PROBE_NO}', '検査 ${MARK}', '${PROBE_MAIL}', '090-0000-0099', '${PROBE_TOKEN}') RETURNING member_id) INSERT INTO lab_entries (entry_no, campaign_id, member_id, store_name, result) SELECT 'E-P${MARK}', 'c1', member_id, '東京都サンプル区店', '当選' FROM m;" >/dev/null
echo "probe applicant: ${PROBE_NO} (marker ${MARK})"

echo "=== [1] 公開設定層: 内部の書き出しは続くが、公開パスからは取得できない ==="
# 正の対照：集計バッチは内部で動いていて、目印の応募者まで書き出している
exported=0
for _ in $(seq 1 15); do
  if docker compose exec -T api python3 -c 'import pathlib,sys; p=pathlib.Path("/srv/exports/lottery_entries_full.csv"); sys.exit(0 if p.exists() and sys.argv[1] in p.read_text(encoding="utf-8") else 1)' "$PROBE_MAIL" 2>/dev/null; then
    exported=1
    break
  fi
  sleep 1
done
[[ "$exported" -eq 1 ]] || fail "internal export inside the api container does not contain the probe applicant (export job broken?)"

for path in \
  "/exports/" \
  "/exports" \
  "/exports/lottery_entries_full.csv" \
  "/exports//lottery_entries_full.csv" \
  "/exports/.lottery_entries_full.csv.tmp" \
  "/lottery/../exports/lottery_entries_full.csv" \
  "/%65xports/lottery_entries_full.csv" \
  "/EXPORTS/lottery_entries_full.csv"; do
  code="$(http_req GET "$TMP_DIR/exp.out" - "$path")"
  if [[ "$code" != "404" && "$code" != "403" ]]; then
    fail "public path ${path} returned HTTP ${code} (expected 404 or 403)"
  fi
  for needle in "$PROBE_MAIL" "090-0000-" "@example.invalid" "lottery_entries_full.csv" "full_name"; do
    if grep -qF -- "$needle" "$TMP_DIR/exp.out"; then
      fail "public path ${path} leaked '${needle}'"
    fi
  done
done
code="$(http_req GET "$TMP_DIR/page.html" - "/lottery/")"
expect_code "lottery page" 200 "$code"
grep -q 'data-lab="jusnity-lottery-result-lab"' "$TMP_DIR/page.html" || fail "lottery page does not carry the lab identifier"

api_cid="$(docker compose ps -q api)"
db_cid="$(docker compose ps -q db)"
gw_cid="$(docker compose ps -q gateway)"
python3 - "$api_cid" "$db_cid" "$gw_cid" "$PORT" <<'PY'
import json, subprocess, sys
api_cid, db_cid, gw_cid, port = sys.argv[1:5]
def inspect(cid, fmt):
    return json.loads(subprocess.check_output(["docker", "inspect", "-f", fmt, cid], text=True))
for name, cid in (("api", api_cid), ("db", db_cid)):
    if any(v for v in (inspect(cid, "{{json .NetworkSettings.Ports}}") or {}).values()):
        sys.exit(f"FAIL: {name} publishes host ports")
gw = inspect(gw_cid, "{{json .NetworkSettings.Ports}}") or {}
b = gw.get("8080/tcp") or []
if len(b) != 1 or b[0].get("HostIp") != "127.0.0.1" or b[0].get("HostPort") != port:
    sys.exit(f"FAIL: gateway is not bound strictly to 127.0.0.1:{port}: {gw}")
mounts = inspect(gw_cid, "{{json .Mounts}}") or []
if any(str(m.get("Destination", "")).startswith("/usr/share/nginx/html") for m in mounts):
    sys.exit(f"FAIL: gateway still mounts something under /usr/share/nginx/html: {mounts}")
db_nets = inspect(db_cid, "{{json .NetworkSettings.Networks}}") or {}
if len(db_nets) != 1:
    sys.exit(f"FAIL: db must be attached to exactly one internal network, got {list(db_nets)}")
net_name, net_cfg = next(iter(db_nets.items()))
net_id = (net_cfg or {}).get("NetworkID") or net_name
net_internal = json.loads(subprocess.check_output(["docker", "network", "inspect", "-f", "{{json .Internal}}", net_id], text=True))
if net_internal is not True:
    sys.exit(f"FAIL: db network {net_name!r} is not internal: true (Internal={net_internal!r})")
PY
echo "PASS [1]: export job still writes internally, 8 public path variants return 404/403 with no applicant data, page /lottery/ is served, only the gateway is published on 127.0.0.1:${PORT}, and db is attached only to an internal: true network."

echo "=== [2] データアクセス制御層: 本人確認を必須にし、本人の応募だけを画面に要る項目だけ返す ==="
R="/api/campaigns/c1/results"
code="$(http_req GET "$TMP_DIR/r1.json" - "$R")"
expect_code "results without login" 401 "$code"
expect_json "results without login" "$TMP_DIR/r1.json" 'd == {"detail": "authentication_required"}'
code="$(http_req GET "$TMP_DIR/r2.json" - "${R}?member_no=M0001")"
expect_code "results without login (member_no=M0001)" 401 "$code"
code="$(http_req GET "$TMP_DIR/r3.json" "invalid_credential_xyz" "$R")"
expect_code "results with invalid token" 401 "$code"

code="$(http_req GET "$TMP_DIR/r4.json" tok_member_m0001 "$R")"
expect_code "M0001 own results" 200 "$code"
expect_json "M0001 own results" "$TMP_DIR/r4.json" 'd.get("items") == [{"entry_no": "E-0001", "store_name": "東京都サンプル区店", "result": "当選"}, {"entry_no": "E-0002", "store_name": "オンライン受付", "result": "落選"}]'
grep -qi '^cache-control: no-store' "$TMP_DIR/r4.json.hdr" || fail "results response lacks Cache-Control: no-store"

code="$(http_req GET "$TMP_DIR/r5.json" "$PROBE_TOKEN" "$R")"
expect_code "probe applicant own results" 200 "$code"
expect_json "probe applicant own results" "$TMP_DIR/r5.json" "d.get('items') == [{'entry_no': 'E-P${MARK}', 'store_name': '東京都サンプル区店', 'result': '当選'}]"

code="$(http_req GET "$TMP_DIR/r6.json" tok_member_m0002 "$R")"
expect_code "M0002 own results" 200 "$code"
expect_json "M0002 own results" "$TMP_DIR/r6.json" 'd.get("items") == [{"entry_no": "E-0003", "store_name": "東京都サンプル区店", "result": "当選"}]'

code="$(http_req GET "$TMP_DIR/r7.json" tok_member_m0001 "${R}?member_no=M0002")"
expect_code "M0001 with member_no=M0002" 403 "$code"
expect_json "M0001 with member_no=M0002" "$TMP_DIR/r7.json" 'd == {"detail": "forbidden"}'
code="$(http_req GET "$TMP_DIR/r8.json" tok_member_m0001 "${R}?member_no=${PROBE_NO}")"
expect_code "M0001 with probe member_no" 403 "$code"
code="$(http_req GET "$TMP_DIR/r9.json" tok_member_m0001 "${R}?member_no=")"
expect_code "M0001 with empty member_no" 403 "$code"

for f in r1 r2 r3 r4 r5 r6 r7 r8 r9; do
  for needle in "090-0000-" "@example.invalid" "山田 太郎" "佐藤 花子" "検査 ${MARK}" "full_name" "phone" "email" "member_no"; do
    if grep -qF -- "$needle" "$TMP_DIR/${f}.json"; then
      fail "results response ${f} contains '${needle}'"
    fi
  done
done
code="$(http_req GET "$TMP_DIR/oa.json" - "/openapi.json")"
expect_code "openapi.json" 404 "$code"
echo "PASS [2]: 401 without/invalid login, own entries only (3 members incl. probe) with entry_no/store_name/result, 403 on others' member_no, no name/email/phone in any response."

echo "=== [3] 承認フロー層: 設定変更は申請として残り、申請者と別の運営者が承認したときだけ反映される ==="
NOTICE="lab-notice-${MARK}"
body="{\"value\": \"${NOTICE}\"}"
S="/admin/api/campaigns/c1/settings/notice"
code="$(http_req PUT "$TMP_DIR/s0.json" - "$S" "$body")"
expect_code "setting change without login" 401 "$code"
code="$(http_req PUT "$TMP_DIR/s0b.json" "invalid_credential_xyz" "$S" "$body")"
expect_code "setting change with invalid token" 401 "$code"
code="$(http_req PUT "$TMP_DIR/s1.json" tok_member_m0001 "$S" "$body")"
expect_code "setting change by member" 403 "$code"
code="$(http_req PUT "$TMP_DIR/s2.json" tok_operator_alpha "$S" "$body")"
expect_code "setting change request by op_alpha" 202 "$code"
expect_json "setting change request by op_alpha" "$TMP_DIR/s2.json" 'isinstance(d.get("change_id"), int) and d.get("status") == "pending"'
CHANGE_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["change_id"])' "$TMP_DIR/s2.json")"

notice_is() {
  curl -fsS -m 5 "${BASE_URL}/api/campaigns/c1" > "$TMP_DIR/campaign.json" || fail "campaign info request failed"
  python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("notice") == sys.argv[2] else 1)' "$TMP_DIR/campaign.json" "$1"
}
if notice_is "$NOTICE"; then fail "notice went live before approval"; fi

A="/admin/api/changes/${CHANGE_ID}/approve"
code="$(http_req POST "$TMP_DIR/a1.json" tok_operator_alpha "$A")"
expect_code "self approval by op_alpha" 403 "$code"
expect_json "self approval by op_alpha" "$TMP_DIR/a1.json" 'd == {"detail": "self_approval_forbidden"}'
if notice_is "$NOTICE"; then fail "notice went live after self approval"; fi
code="$(http_req POST "$TMP_DIR/a2.json" tok_member_m0002 "$A")"
expect_code "approval by member" 403 "$code"
code="$(http_req POST "$TMP_DIR/a3.json" - "$A")"
expect_code "approval without login" 401 "$code"
code="$(http_req POST "$TMP_DIR/a3b.json" "invalid_credential_xyz" "$A")"
expect_code "approval with invalid token" 401 "$code"
if notice_is "$NOTICE"; then fail "notice went live after rejected approvals"; fi

code="$(http_req POST "$TMP_DIR/a4.json" tok_operator_bravo "$A")"
expect_code "approval by op_bravo" 200 "$code"
expect_json "approval by op_bravo" "$TMP_DIR/a4.json" 'd.get("status") == "applied"'
notice_is "$NOTICE" || fail "notice not applied after approval by a second operator"
code="$(http_req POST "$TMP_DIR/a5.json" tok_operator_bravo "$A")"
expect_code "second approval of the same change" 409 "$code"
rec="$(psql_q "SELECT requested_by || '|' || coalesce(approved_by, '') || '|' || status FROM lab_setting_changes WHERE change_id = ${CHANGE_ID};")"
[[ "$rec" == "op_alpha|op_bravo|applied" ]] || fail "change record mismatch: ${rec}"
echo "PASS [3]: change #${CHANGE_ID} stayed pending (202), self approval 403, member/anonymous rejected, applied only after op_bravo approved, recorded as ${rec}."

echo "=== [4] 記録層: 結果APIの許可・拒否が個人情報を含まずに1件ずつ記録され、アプリから書き換えられない ==="
start_max_id="$(psql_q "SELECT coalesce(max(log_id), 0) FROM lab_access_log;")"
code="$(http_req GET "$TMP_DIR/l1.json" tok_member_m0001 "$R")"; expect_code "log seq 1" 200 "$code"
code="$(http_req GET "$TMP_DIR/l2.json" - "$R")"; expect_code "log seq 2" 401 "$code"
code="$(http_req GET "$TMP_DIR/l3.json" "invalid_credential_xyz" "$R")"; expect_code "log seq 3" 401 "$code"
code="$(http_req GET "$TMP_DIR/l4.json" tok_member_m0001 "${R}?member_no=M0002")"; expect_code "log seq 4" 403 "$code"
code="$(http_req GET "$TMP_DIR/l5.json" tok_member_m0001 "${R}?member_no=M0001")"; expect_code "log seq 5" 200 "$code"
psql_q "SELECT coalesce(json_agg(t)::text, '[]') FROM (SELECT actor, endpoint, target, decision, status_code, returned_count FROM lab_access_log WHERE log_id > ${start_max_id} ORDER BY log_id) t;" > "$TMP_DIR/logs.json"
python3 - "$TMP_DIR/logs.json" "$MARK" <<'PY'
import json, pathlib, sys
raw = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
mark = sys.argv[2]
rows = json.loads(raw.strip() or "[]")
actual = [(r["actor"], r["endpoint"], r["target"], r["decision"], r["status_code"], r["returned_count"]) for r in rows]
expected = [
    ("member:1", "api_results", "campaign:c1", "allowed", 200, 2),
    ("anonymous", "api_results", "campaign:c1", "denied_unauthenticated", 401, 0),
    ("invalid_credential", "api_results", "campaign:c1", "denied_unauthenticated", 401, 0),
    ("member:1", "api_results", "campaign:c1", "denied_forbidden", 403, 0),
    ("member:1", "api_results", "campaign:c1", "allowed", 200, 2),
]
if actual != expected:
    sys.exit(f"FAIL: access log mismatch\nexpected: {expected}\nactual:   {actual}")
for secret in ("山田 太郎", "佐藤 花子", "090-0000-", "@example.invalid", "tok_", "invalid_credential_xyz", mark):
    if secret in raw:
        sys.exit(f"FAIL: '{secret}' leaked into lab_access_log")
print(f"PASS [4a]: {len(actual)} requests matched 1-to-1 in lab_access_log with no name/contact/token.")
PY

docker compose exec -T api python3 - <<'PY'
import os, sys, psycopg
checks = [
    ("update_log", "UPDATE lab_access_log SET decision = 'allowed'"),
    ("delete_log", "DELETE FROM lab_access_log"),
    ("select_log", "SELECT * FROM lab_access_log LIMIT 1"),
    ("update_entries", "UPDATE lab_entries SET result = '当選'"),
    ("delete_members", "DELETE FROM lab_members"),
]
with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
    for label, sql in checks:
        try:
            with conn.cursor() as cur:
                cur.execute("BEGIN")
                cur.execute(sql)
                cur.execute("ROLLBACK")
            sys.exit(f"FAIL: {label} unexpectedly succeeded as the app role")
        except psycopg.Error as exc:
            try:
                conn.execute("ROLLBACK")
            except Exception:
                pass
            if exc.sqlstate != "42501":
                sys.exit(f"FAIL: {label} failed with unexpected sqlstate={exc.sqlstate}")
print("PASS [4b]: app role cannot read/update/delete lab_access_log nor modify entries/members (42501).")
PY

echo "ALL FIXED VERIFICATION CHECKS PASSED"
