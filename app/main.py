"""教材用の架空「抽選の当落確認」サービス（多層修正済み：solution）。

実在のサービスの実装を写したものではありません。公表された構造上の要因
（設定の不備・想定していない操作で外部から閲覧可能）と再発防止策に結び付く対策を、
教材として創作した最小構成で示しています。
"""
import csv
import os
import pathlib
import threading
import time
from contextlib import asynccontextmanager

import psycopg
from fastapi import FastAPI, Request
from fastapi.responses import HTMLResponse, JSONResponse
from psycopg.rows import dict_row
from pydantic import BaseModel

SERVICE = "jusnity-lottery-result-lab"
VARIANT = "hardened-solution"
DATABASE_URL = os.environ["DATABASE_URL"]
EXPORT_DIR = pathlib.Path(os.environ.get("EXPORT_DIR", "/srv/exports"))
EXPORT_FILE = "lottery_entries_full.csv"
EXPORT_INTERVAL_SEC = 2
SETTING_KEYS = {"notice", "result_page_open"}
NO_STORE = {"Cache-Control": "no-store"}


def connect():
    return psycopg.connect(DATABASE_URL, row_factory=dict_row, autocommit=True)


def write_export() -> None:
    """当落の集計バッチ：全応募者の一覧を CSV に書き出す（運営の内部作業用。公開しない）。"""
    with connect() as conn:
        rows = conn.execute(
            """
            SELECT e.entry_no, e.campaign_id, m.member_no, m.full_name, m.email, m.phone,
                   e.store_name, e.result
              FROM lab_entries e JOIN lab_members m ON m.member_id = e.member_id
             ORDER BY e.entry_no
            """
        ).fetchall()
    EXPORT_DIR.mkdir(parents=True, exist_ok=True)
    tmp = EXPORT_DIR / f".{EXPORT_FILE}.tmp"
    cols = ["entry_no", "campaign_id", "member_no", "full_name", "email", "phone", "store_name", "result"]
    # 修正：作成当初からアプリの実行ユーザーだけが読める 0600 で開く
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f)
        w.writerow(cols)
        for r in rows:
            w.writerow([r[c] for c in cols])
    os.replace(tmp, EXPORT_DIR / EXPORT_FILE)


def export_loop() -> None:
    while True:
        try:
            write_export()
        except Exception as exc:  # 集計の失敗でアプリを止めない
            print(f"export failed: {type(exc).__name__}", flush=True)
        time.sleep(EXPORT_INTERVAL_SEC)


@asynccontextmanager
async def lifespan(_app: FastAPI):
    threading.Thread(target=export_loop, daemon=True).start()
    yield


# 修正：API の一覧（/docs・/openapi.json）は公開しない
app = FastAPI(title="lab lottery result portal", lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


def bearer(request: Request) -> str | None:
    h = request.headers.get("authorization", "")
    if h.lower().startswith("bearer "):
        return h[7:].strip() or None
    return None


def err(status: int, detail: str) -> JSONResponse:
    return JSONResponse(status_code=status, content={"detail": detail}, headers=NO_STORE)


def member_by_token(conn, token: str | None):
    if not token:
        return None
    return conn.execute(
        "SELECT member_id, member_no, full_name FROM lab_members WHERE token = %s", (token,)
    ).fetchone()


def operator_by_token(conn, token: str | None):
    if not token:
        return None
    return conn.execute("SELECT operator_id, login FROM lab_operators WHERE token = %s", (token,)).fetchone()


def campaign_info(conn, cid: str):
    c = conn.execute("SELECT campaign_id, title FROM lab_campaigns WHERE campaign_id = %s", (cid,)).fetchone()
    if c is None:
        return None
    s = {
        r["key"]: r["value"]
        for r in conn.execute("SELECT key, value FROM lab_campaign_settings WHERE campaign_id = %s", (cid,))
    }
    return {
        "campaign_id": c["campaign_id"],
        "title": c["title"],
        "result_page_open": s.get("result_page_open") == "true",
        "notice": s.get("notice", ""),
    }


def audit(conn, actor: str, endpoint: str, target: str, decision: str, status_code: int, returned_count: int) -> None:
    """当落データへのアクセスを記録する。氏名・連絡先・トークンは入れない。"""
    conn.execute(
        """
        INSERT INTO lab_access_log (actor, endpoint, target, decision, status_code, returned_count)
        VALUES (%s, %s, %s, %s, %s, %s)
        """,
        (actor, endpoint, target, decision, status_code, returned_count),
    )


def require_operator(conn, request: Request):
    tok = bearer(request)
    if tok is None:
        return None, err(401, "authentication_required")
    op = operator_by_token(conn, tok)
    if op is not None:
        return op, None
    if member_by_token(conn, tok) is not None:
        return None, err(403, "operator_only")
    return None, err(401, "authentication_required")


@app.get("/ready")
def ready():
    with connect() as conn:
        n = conn.execute("SELECT count(*) AS n FROM lab_entries").fetchone()["n"]
    return {"service": SERVICE, "variant": VARIANT, "entries_seeded": n}


PAGE = """<!doctype html>
<html lang="ja">
<head><meta charset="utf-8"><title>デモ抽選 当落確認（学習用ラボ）</title></head>
<body data-lab="jusnity-lottery-result-lab">
<h1>デモ抽選 当落確認</h1>
<p>このページは学習用ラボの架空サービスです。</p>
<p id="notice"></p>
<label>デモ会員トークン <input id="tok" value="tok_member_m0001"></label>
<button id="go" type="button">当落を確認する</button>
<pre id="out"></pre>
<script>
fetch('/api/campaigns/c1').then(r => r.json()).then(d => {
  document.getElementById('notice').textContent = d.notice || '';
});
document.getElementById('go').addEventListener('click', async () => {
  const h = {Authorization: 'Bearer ' + document.getElementById('tok').value};
  // 修正：だれの結果かはサーバーがログイン中の本人から決める（画面から会員番号を渡さない）
  const r = await fetch('/api/campaigns/c1/results', {headers: h});
  const d = await r.json();
  document.getElementById('out').textContent =
    (d.items || []).map(x => x.entry_no + ' ' + x.store_name + ' ' + x.result).join('\\n');
});
</script>
</body>
</html>
"""


@app.get("/lottery/", response_class=HTMLResponse)
def lottery_page():
    return PAGE


@app.get("/api/campaigns/{cid}")
def get_campaign(cid: str):
    with connect() as conn:
        info = campaign_info(conn, cid)
    if info is None:
        return err(404, "not_found")
    return info


@app.get("/api/me")
def me(request: Request):
    with connect() as conn:
        m = member_by_token(conn, bearer(request))
    if m is None:
        return err(401, "authentication_required")
    return JSONResponse({"member_no": m["member_no"], "display_name": m["full_name"]}, headers=NO_STORE)


@app.get("/api/campaigns/{cid}/results")
def results(cid: str, request: Request, member_no: str | None = None):
    target = f"campaign:{cid}"
    with connect() as conn:
        tok = bearer(request)
        member = member_by_token(conn, tok)
        # 修正1：ログイン（本人確認）を必須にする
        if member is None:
            audit(conn, "anonymous" if tok is None else "invalid_credential", "api_results", target,
                  "denied_unauthenticated", 401, 0)
            return err(401, "authentication_required")
        actor = f"member:{member['member_id']}"
        # 修正2：画面から来た member_no は信じない。本人と違えば拒否する
        if member_no is not None and member_no != member["member_no"]:
            audit(conn, actor, "api_results", target, "denied_forbidden", 403, 0)
            return err(403, "forbidden")
        info = campaign_info(conn, cid)
        if info is None:
            audit(conn, actor, "api_results", target, "denied_not_found", 404, 0)
            return err(404, "not_found")
        if not info["result_page_open"]:
            audit(conn, actor, "api_results", target, "denied_closed", 403, 0)
            return err(403, "result_page_closed")
        # 修正3：本人の応募だけを、画面に要る項目だけ返す（氏名・連絡先・会員番号は返さない）
        rows = conn.execute(
            """
            SELECT e.entry_no, e.store_name, e.result
              FROM lab_entries e
             WHERE e.campaign_id = %s AND e.member_id = %s
             ORDER BY e.entry_no
            """,
            (cid, member["member_id"]),
        ).fetchall()
        audit(conn, actor, "api_results", target, "allowed", 200, len(rows))
    return JSONResponse({"campaign_id": cid, "items": rows}, headers=NO_STORE)


class SettingBody(BaseModel):
    value: str


@app.put("/admin/api/campaigns/{cid}/settings/{key}")
def request_setting_change(cid: str, key: str, body: SettingBody, request: Request):
    with connect() as conn:
        op, denied = require_operator(conn, request)
        if denied:
            return denied
        if key not in SETTING_KEYS:
            return err(400, "unknown_setting")
        if key == "result_page_open" and body.value not in ("true", "false"):
            return err(400, "invalid_value")
        if campaign_info(conn, cid) is None:
            return err(404, "not_found")
        # 修正：すぐには反映しない。申請として残し、別の運営者の承認を待つ
        row = conn.execute(
            """
            INSERT INTO lab_setting_changes (campaign_id, key, value, requested_by, status)
            VALUES (%s, %s, %s, %s, 'pending')
            RETURNING change_id
            """,
            (cid, key, body.value, op["login"]),
        ).fetchone()
    return JSONResponse(
        status_code=202,
        content={"change_id": row["change_id"], "status": "pending", "applied": False},
        headers=NO_STORE,
    )


@app.get("/admin/api/changes")
def list_changes(request: Request):
    with connect() as conn:
        _op, denied = require_operator(conn, request)
        if denied:
            return denied
        rows = conn.execute(
            """
            SELECT change_id, campaign_id, key, value, requested_by, requested_at::text AS requested_at,
                   approved_by, approved_at::text AS approved_at, status
              FROM lab_setting_changes ORDER BY change_id
            """
        ).fetchall()
    return JSONResponse({"items": rows}, headers=NO_STORE)


@app.post("/admin/api/changes/{change_id}/approve")
def approve_change(change_id: int, request: Request):
    with connect() as conn:
        op, denied = require_operator(conn, request)
        if denied:
            return denied
        with conn.transaction():
            ch = conn.execute(
                "SELECT change_id, campaign_id, key, value, requested_by, status FROM lab_setting_changes "
                "WHERE change_id = %s FOR UPDATE",
                (change_id,),
            ).fetchone()
            if ch is None:
                return err(404, "not_found")
            if ch["status"] != "pending":
                return err(409, "not_pending")
            # 修正：申請者本人は承認できない（2人目の確認を必須にする）
            if ch["requested_by"] == op["login"]:
                return err(403, "self_approval_forbidden")
            conn.execute(
                """
                INSERT INTO lab_campaign_settings (campaign_id, key, value, updated_by, updated_at)
                VALUES (%s, %s, %s, %s, now())
                ON CONFLICT (campaign_id, key)
                DO UPDATE SET value = EXCLUDED.value, updated_by = EXCLUDED.updated_by, updated_at = now()
                """,
                (ch["campaign_id"], ch["key"], ch["value"], op["login"]),
            )
            conn.execute(
                "UPDATE lab_setting_changes SET status = 'applied', approved_by = %s, approved_at = now() "
                "WHERE change_id = %s",
                (op["login"], change_id),
            )
    return JSONResponse({"change_id": change_id, "status": "applied"}, headers=NO_STORE)
