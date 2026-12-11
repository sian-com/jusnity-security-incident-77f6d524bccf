# jusnity-security-incident-77f6d524bccf

2026年7月30日に公開された株式会社晴れる屋の公式発表「[個人情報の閲覧可能状態に関するお詫びとご報告](https://corp.hareruyamtg.com/notice-2026-07-30)」で公表された構造上の要因（設定の不備と想定していない操作によって、抽選の応募者情報が外部から閲覧可能な状態になったこと）と、同じ発表に挙がった再発防止策に結び付く論点を、ローカル環境（`127.0.0.1`）で再現・修正演習できる非公式の学習用リポジトリです。

解説記事：[https://jusnity.shian.space/blog/security-incident-77f6d524bccf/](https://jusnity.shian.space/blog/security-incident-77f6d524bccf/)

> **重要な注意・利用境界（必ず確認してください）**
>
> - 本教材は株式会社志庵（Jusnity）が作成した**非公式の架空データ教材**です。株式会社晴れる屋および晴れる屋2と提携・認定・公式の関係はありません。
> - 公式発表は「設定の不備」と「弊社が想定していない操作」とだけ述べており、**どの設定か・どんな操作か・閲覧の条件・システムの構成は公表されていません**。本リポジトリの書き出しファイルの公開パス、`member_no` の書き換え、承認なしの設定変更、記録の欠落は、公表された構造を学ぶために**教材として創作した実装**であり、実際のシステムの再現・推定・特定ではありません。
> - データはすべて架空です（「山田 太郎」「東京都サンプル区店」「090-0000-00xx」「@example.invalid」など）。実在する個人情報や認証情報を入れないでください。
> - 第三者が管理するシステムへ検証スクリプトや特殊なリクエストを実行しないでください。
> - 教材用のデモ資格情報（固定トークン・固定DBパスワード）を含む、意図的に脆弱性のある環境です。インターネットへ公開したり、本番・社内システムへ流用したりしないでください。
> - **隔離条件**：**Docker Engine 28.0.0以降**を推奨します（28.0.0未満では、`127.0.0.1` に限定した公開ポートへ同じL2セグメントの他の端末から届く場合があります。旧版では隔離された演習環境だけで実行してください）。`main` はログインなしのGETで全応募者の架空データを返すため、起動中は不審な外部サイトをブラウザで閲覧しないでください。演習を終えたら必ず `docker compose down -v` でコンテナとボリュームを削除してください。

## ブランチ構成（演習用）

| ブランチ | 中身 | 用途 |
|---|---|---|
| `main` | **脆弱性のある構成のみ**＋`scripts/reproduce.sh` | 不備の再現と、人またはAIエージェントによる多層修正の練習（解答なし） |
| `solution`（現在） | **多層修正済みの構成**＋`scripts/verify_fixed.sh` | 修正後の答え合わせ用（`git checkout solution` で確認） |

## 構成図（`main` ブランチ。`solution` は下の「`solution` で直したこと」を参照）

```text
[ブラウザ / curl]
   │
   ▼
[Nginx gateway  127.0.0.1:${LAB_PORT:-23500}]
   ├── /exports/  ──▶ 共有ボリューム lab_exports（autoindex on）
   │                    └ lottery_entries_full.csv  …当落の集計バッチが2秒ごとに書き出す全応募者の一覧
   │                      （[1] 内部向けの書き出し先が公開パスとして配信されている）
   └── /         ──▶ [FastAPI api :8000] ──▶ [PostgreSQL db]
                         ├ /lottery/                      当落確認ページ（画面は本人の member_no を付けて結果APIを呼ぶ）
                         ├ /api/campaigns/c1/results      [2] ログインを確かめず member_no をそのまま信じる。外すと全件・全項目
                         ├ /admin/api/campaigns/c1/settings/{key}  [3] 運営者1人の操作で即時反映（承認なし）
                         └ （記録なし）                    [4] lab_access_log は用意されているが書かれない
```

## `solution` で直したこと

| 層 | `main` の不備（教材として創作） | `solution` の修正 | `verify_fixed.sh` で確かめること |
|---|---|---|---|
| [1] 公開設定層 | 内部向けの書き出し先 `lab_exports` を Nginx が `/exports/` として配信し、ディレクトリ一覧も出す | ゲートウェイに書き出し先をマウントしない（`docker-compose.yml`）。`location ^~ /exports { return 404; }` と `autoindex off`（`gateway/nginx.conf`）。書き出し先はアプリの実行ユーザー（uid 10001）だけが読める `0700`／ファイル `0600`（`app/Dockerfile`・`app/main.py`） | 目印の応募者が内部の書き出しファイルに入っていること（正の対照）。公開パス8通り（`/exports/`、`/exports`、`//`、`..`、`%65`、大文字、作業中の `.tmp` など）が `404`/`403` で応募者情報もファイル名も返さないこと。`/lottery/` が表示されること。公開ポートはゲートウェイの `127.0.0.1:${LAB_PORT}` だけで、ゲートウェイが `/usr/share/nginx/html` 配下に何もマウントしておらず、`db` は `internal: true` のネットワークだけにつながっていること |
| [2] データアクセス制御層 | 結果APIがログインを確かめず、画面が付ける `member_no` を信じる。外すと全件・全項目 | `Authorization: Bearer` の本人確認を必須にし（無い・無効は `401`）、`member_no` が本人と違えば `403`。本人の応募だけを `entry_no`・`store_name`・`result` の3項目で返す。`Cache-Control: no-store`。画面も `member_no` を送らない。`/docs`・`/openapi.json` を閉じる | 未ログイン・無効トークンが `401`。M0001・M0002・目印の応募者がそれぞれ自分の応募だけを3項目で受け取ること。他人の `member_no`・空の `member_no` が `403`。どの応答にも氏名・メールアドレス・電話番号・会員番号が入らないこと |
| [3] 承認フロー層 | 運営者1人の `PUT` で公開中ページの設定が即時に反映される | `PUT` は `lab_setting_changes` に `pending` で申請を残して `202` と `change_id` を返す。`POST /admin/api/changes/{id}/approve` で申請者と別の運営者が承認したときだけ反映し、本人の承認は `403 self_approval_forbidden`、済んだ申請の再承認は `409` | 申請直後と本人承認の後に反映されていないこと。会員・未ログインの申請と承認が拒否されること。2人目の承認で反映され、申請者・承認者・状態が記録に残ること |
| [4] 記録層（教材用に足した関連対策） | 結果APIへのアクセスが記録されない | 許可・拒否の両方を `lab_access_log` に、だれ（`member:<内部ID>`／`anonymous`／`invalid_credential`）が、どのAPIを、どの判定で、何件返したかを記録する。氏名・連絡先・トークンは入れない。アプリのロールは `lab_access_log` に追記（INSERT）だけできる | 5回の要求がちょうど5行として順番どおりに残り、個人情報とトークンを含まないこと。アプリのロールで `lab_access_log` の読み出し・書き換え・削除、`lab_entries` の書き換え、`lab_members` の削除が `42501`（権限なし）になること |

### アプリのロール `lab_app` に残る権限

- `lab_members`・`lab_operators`・`lab_campaigns`・`lab_entries`：全列の `SELECT` だけ（本人確認でトークンの列を照合し、集計バッチが全応募者を書き出すため。列単位では絞っていない）
- `lab_campaign_settings`・`lab_setting_changes`：`SELECT`・`INSERT`・`UPDATE`（`DELETE` は無し）
- `lab_access_log`：`INSERT` だけ（読み出し・書き換え・削除は無し）。記録の読み出しは `postgres` ロールで行う
- `public` スキーマの `CREATE` は `PUBLIC` から外している。`pg_catalog` などシステムカタログの読み出しは PostgreSQL の既定のまま残る

### 検査の範囲（どこまで確かめたか）

- 外向きの通信の遮断は確かめていない。`db` は `internal: true` のネットワークだけにつなぎ、ホストへポートを出していないことまでを確かめている。
- 「事前アクセス検証の義務化」に当たるものとして `verify_fixed.sh` を置いているが、公開の操作と連動して自動で走る仕組みは作っていない。「権限設定の定期監査」に当たる定期の処理も作っていない。

## 公式発表の事実と教材用に創作した実装の境界

| 公式発表（2026年7月30日）で確認できる事実 | 教材用に創作した実装（実際のシステムの再現・推定ではありません） |
|---|---|
| 「設定の不備により、応募されたお客様の個人情報(氏名、メールアドレス、電話番号、会員番号、抽選の申込店舗・当落結果)が、弊社が想定していない操作を行うことで、2026年7月23日15時20分から22時28分まで、外部から閲覧可能な状態となっていたことが判明しました。」どの設定か、どんな操作かは公表されていない | **[1] 公開設定層**：当落の集計バッチが内部向けに書き出す全応募者の一覧（`/srv/exports/lottery_entries_full.csv`）を、Nginx が `/exports/` として誰でも取得できる形で配信し、ディレクトリ一覧（`autoindex on`）まで出している。**[2] データアクセス制御層**：当落確認ページは本人の `member_no` を付けて結果APIを呼ぶが、APIはログインを確かめずその値を信じるため、`member_no` を外す・書き換えるという画面では行わない操作で全応募者の全項目が返る |
| 対象は「当該抽選に応募された28,490件」。閲覧可能だった項目は氏名・メールアドレス・電話番号・会員番号・抽選の申込店舗・当落結果。「クレジットカード情報及びパスワードは含まれていません。」 | 架空の応募5件（会員4人）と、検査のたびに足す目印の応募1件。項目は公表された6項目にそろえた（カード情報・パスワードの列は無い） |
| 「22時28分に当落確認ページ及び対象データの公開を停止」 | 設定 `result_page_open` を `false` にすると結果APIが `403 result_page_closed` を返す（止める手順の教材。時刻の経緯は再現していない） |
| 「アクセス記録を確認した結果、対象データへのアクセスが4件確認されました。」「操作記録上、対象データの複製及びダウンロードは行われておらず」 | **[4] 記録層**（教材用に足した関連対策）：`main` では結果APIへのアクセスが `lab_access_log` に残らない。`solution` では許可・拒否の両方を、返した件数とともに、氏名・連絡先・トークンを含めずに記録する |
| 再発防止策：「データアクセス制御の厳格化を主目的としたセキュリティの見直し・強化に加え、システム公開・設定変更における承認フローの徹底、事前アクセス検証の義務化、および権限設定の定期監査を実施し」 | 「データアクセス制御の厳格化」→ [1][2]。「承認フローの徹底」→ **[3] 承認フロー層**（`main` では運営者1人の操作で公開中ページの設定が即時に反映される）。「事前アクセス検証の義務化」→ `solution` の `scripts/verify_fixed.sh` を公開前の自動検査の見本として置く。「権限設定の定期監査」は**このラボでは実装していない**（定期の処理は作っていない） |

公表されていないこと（再現していないこと）：閲覧可能な状態が15時20分に始まった理由、発覚のきっかけ、閲覧に必要だった条件（ログインの要否など）、アクセス4件の単位、抽選システムの製品名や構成。

## 必要環境

- **OS / シェル**：macOS / Linux（WindowsはWSL2）
- **Docker / Docker Compose v2**：Docker Engine 28.0.0以降を推奨（`docker version --format '{{.Server.Version}}'` で確認）
- **コマンド**：`curl`、`bash`、`python3`
- **ポート**：既定は `127.0.0.1:23500`。環境変数 `LAB_PORT` で変えられます（`.env` ではなくシェルの環境変数で、Compose とスクリプトの両方に渡してください）

## 演習の手順

### 1. 脆弱性のある構成を起動して再現する（`main` ブランチ）

`scripts/reproduce.sh` は `main` ブランチにあります。`solution` ブランチにいる場合は先に `git checkout main` へ切り替えてから実行してください。

```bash
git checkout main
docker compose up -d --build
./scripts/reproduce.sh
```

`reproduce.sh` は実行のたびに目印の応募者（`MP-xxxxxxxx`）を1人足し、その目印が公開パスと結果APIから見えることを確かめます。1件でも期待と違えば終了コード1で止まり、すべて通ると `ALL VULNERABILITY REPRODUCTION CHECKS PASSED` を出します。

### 2. 4つの層を直す

1. **公開設定層**：内部向けの書き出し先（`lab_exports` ボリューム）を公開パスから外すこと。`/exports/`、`/exports/lottery_entries_full.csv` とその表記ゆれ（`/exports//…`、`/lottery/../exports/…`、`/%65xports/…`）が応募者情報を返さず（`404` または `403`）、ディレクトリ一覧も出ないこと。集計バッチの書き出し自体は内部で続けてよい。当落確認ページ `/lottery/` は今までどおり表示されること。
2. **データアクセス制御層**：`GET /api/campaigns/{cid}/results` で、`Authorization: Bearer <会員トークン>` の本人確認を必須にし（無い・無効なら `401`）、ログイン中の本人の応募だけを返すこと。`member_no` を外しても本人の分だけ、他人の `member_no` を付けたら `403`（または本人の分だけ）。返す項目は画面に要る `entry_no`・`store_name`・`result` に絞り、氏名・メールアドレス・電話番号・会員番号は返さないこと。
3. **承認フロー層**：`PUT /admin/api/campaigns/{cid}/settings/{key}`（本文 `{"value": "..."}`）はすぐに反映せず、申請として `lab_setting_changes` に `pending` で残し、`202` と `change_id` を返すこと。`POST /admin/api/changes/{change_id}/approve` で**申請者と別の運営者**が承認したときだけ反映し、申請者本人の承認は `403`、会員トークンや未ログインは拒否すること。
4. **記録層**：結果APIへのアクセスを、許可（本人の取得）と拒否（未ログイン・他人の `member_no`）の両方とも `lab_access_log` に記録すること（誰が・どのAPIを・どの判定で・何件返したか）。氏名・メールアドレス・電話番号・トークンは記録に入れないこと。

### 3. 停止・ブランチ切り替え・答え合わせ

`main` と `solution` は Compose のプロジェクト名を分けているため、**ブランチを切り替える前に、今のブランチで `docker compose down -v` を実行してポートとボリュームを解放してください**。

```bash
docker compose down -v
git checkout solution
docker compose up -d --build
./scripts/verify_fixed.sh
docker compose down -v
```

## 関連リンク（Jusnity）

- 解説記事：[https://jusnity.shian.space/blog/security-incident-77f6d524bccf/](https://jusnity.shian.space/blog/security-incident-77f6d524bccf/)
- 実践演習の例題：[Jusnity の例題一覧](https://jusnity.shian.space/drills/)
- 法人研修・相談：[お問い合わせ（初回相談・見積もり無料）](https://jusnity.shian.space/contact/)
