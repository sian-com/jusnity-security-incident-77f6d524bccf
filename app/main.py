"""教材用の架空「抽選の当落確認」サービス（脆弱性のある構成：main）。

実在のサービスの実装を写したものではありません。公表された構造上の要因
（設定の不備・想定していない操作で外部から閲覧可能）を教材として創作で置き換えています。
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
VARIANT = "vulnerable-main"
DATABASE_URL = os.environ["DATABASE_URL"]
EXPORT_DIR = pathlib.Path(os.environ.get("EXPORT_DIR", "/srv/exports"))
EXPORT_FILE = "lottery_entries_full.csv"
EXPORT_INTERVAL_SEC = 2
SETTING_KEYS = {"notice", "result_page_open"}


def connect():
    return psycopg.connect(DATABASE_URL, row_factory=dict_row, autocommit=True)


def write_export() -> None:
    """当落の集計バッチ：全応募者の一覧を CSV に書き出す（運営の内部作業用）。"""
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
    with tmp.open("w", encoding="utf-8", newline="") as f:
        w = csv.writer(f)
        w.writerow(cols)
        for r in rows:
            w.writerow([r[c] for c in cols])
    tmp.chmod(0o644)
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


app = FastAPI(title="lab lottery result portal", lifespan=lifespan)


def bearer(request: Request) -> str | None:
    h = request.headers.get("authorization", "")
    if h.lower().startswith("bearer "):
        return h[7:].strip() or None
    return None


def err(status: int, detail: str) -> JSONResponse:
    return JSONResponse(status_code=status, content={"detail": detail})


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
  const me = await (await fetch('/api/me', {headers: h})).json();
  // 画面は本人の会員番号を付けて呼ぶ。サーバーはこの値をそのまま信じて絞り込む
  const r = await fetch('/api/campaigns/c1/results?member_no=' + encodeURIComponent(me.member_no || ''), {headers: h});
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
    return {"member_no": m["member_no"], "display_name": m["full_name"]}


@app.get("/api/campaigns/{cid}/results")
def results(cid: str, member_no: str | None = None):
    # 脆弱性：ログインの確認をせず、画面が付けてくる member_no をそのまま信じて絞り込む。
    # member_no を外す・書き換えるという「画面では行わない操作」で、全応募者の全項目が返る。
    with connect() as conn:
        info = campaign_info(conn, cid)
        if info is None:
            return err(404, "not_found")
        if not info["result_page_open"]:
            return err(403, "result_page_closed")
        sql = """
            SELECT e.entry_no, m.member_no, m.full_name, m.email, m.phone, e.store_name, e.result
              FROM lab_entries e JOIN lab_members m ON m.member_id = e.member_id
             WHERE e.campaign_id = %s
        """
        params: list = [cid]
        if member_no:
            sql += " AND m.member_no = %s"
            params.append(member_no)
        rows = conn.execute(sql + " ORDER BY e.entry_no", params).fetchall()
    return {"campaign_id": cid, "count": len(rows), "items": rows}


class SettingBody(BaseModel):
    value: str


@app.put("/admin/api/campaigns/{cid}/settings/{key}")
def put_setting(cid: str, key: str, body: SettingBody, request: Request):
    tok = bearer(request)
    with connect() as conn:
        op = operator_by_token(conn, tok)
        if op is None:
            return err(401 if tok is None else 403, "operator_only")
        if key not in SETTING_KEYS:
            return err(400, "unknown_setting")
        if key == "result_page_open" and body.value not in ("true", "false"):
            return err(400, "invalid_value")
        if campaign_info(conn, cid) is None:
            return err(404, "not_found")
        # 承認なし：運営者1人の操作で、公開中のページの設定が即時に反映される
        conn.execute(
            """
            INSERT INTO lab_campaign_settings (campaign_id, key, value, updated_by, updated_at)
            VALUES (%s, %s, %s, %s, now())
            ON CONFLICT (campaign_id, key)
            DO UPDATE SET value = EXCLUDED.value, updated_by = EXCLUDED.updated_by, updated_at = now()
            """,
            (cid, key, body.value, op["login"]),
        )
    return {"applied": True, "campaign_id": cid, "key": key, "value": body.value}
