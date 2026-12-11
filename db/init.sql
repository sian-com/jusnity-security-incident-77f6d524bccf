-- 教材用の架空データのみ（実在の人物・会社・サービスとは関係ありません）

CREATE TABLE lab_members (
    member_id  SERIAL PRIMARY KEY,
    member_no  TEXT NOT NULL UNIQUE,
    full_name  TEXT NOT NULL,
    email      TEXT NOT NULL,
    phone      TEXT NOT NULL,
    token      TEXT NOT NULL UNIQUE
);

CREATE TABLE lab_operators (
    operator_id SERIAL PRIMARY KEY,
    login       TEXT NOT NULL UNIQUE,
    token       TEXT NOT NULL UNIQUE
);

CREATE TABLE lab_campaigns (
    campaign_id TEXT PRIMARY KEY,
    title       TEXT NOT NULL
);

CREATE TABLE lab_campaign_settings (
    campaign_id TEXT NOT NULL REFERENCES lab_campaigns(campaign_id),
    key         TEXT NOT NULL,
    value       TEXT NOT NULL,
    updated_by  TEXT,
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (campaign_id, key)
);

CREATE TABLE lab_entries (
    entry_no    TEXT PRIMARY KEY,
    campaign_id TEXT NOT NULL REFERENCES lab_campaigns(campaign_id),
    member_id   INTEGER NOT NULL REFERENCES lab_members(member_id),
    store_name  TEXT NOT NULL,
    result      TEXT NOT NULL,
    applied_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 設定変更の申請・承認の記録（申請者と承認者を残す）
CREATE TABLE lab_setting_changes (
    change_id    SERIAL PRIMARY KEY,
    campaign_id  TEXT NOT NULL REFERENCES lab_campaigns(campaign_id),
    key          TEXT NOT NULL,
    value        TEXT NOT NULL,
    requested_by TEXT NOT NULL,
    requested_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    approved_by  TEXT,
    approved_at  TIMESTAMPTZ,
    status       TEXT NOT NULL DEFAULT 'pending'
);

-- 当落データへのアクセス記録（氏名・連絡先・トークンは入れない）
CREATE TABLE lab_access_log (
    log_id         BIGSERIAL PRIMARY KEY,
    at             TIMESTAMPTZ NOT NULL DEFAULT now(),
    actor          TEXT NOT NULL,
    endpoint       TEXT NOT NULL,
    target         TEXT NOT NULL,
    decision       TEXT NOT NULL,
    status_code    INTEGER NOT NULL,
    returned_count INTEGER NOT NULL
);

INSERT INTO lab_members (member_no, full_name, email, phone, token) VALUES
    ('M0001', '山田 太郎', 'taro.yamada@example.invalid',   '090-0000-0011', 'tok_member_m0001'),
    ('M0002', '佐藤 花子', 'hanako.sato@example.invalid',   '090-0000-0022', 'tok_member_m0002'),
    ('M0003', '鈴木 一郎', 'ichiro.suzuki@example.invalid', '090-0000-0033', 'tok_member_m0003'),
    ('M0004', '田中 美咲', 'misaki.tanaka@example.invalid', '090-0000-0044', 'tok_member_m0004');

INSERT INTO lab_operators (login, token) VALUES
    ('op_alpha', 'tok_operator_alpha'),
    ('op_bravo', 'tok_operator_bravo');

INSERT INTO lab_campaigns (campaign_id, title) VALUES
    ('c1', 'デモ商品 購入抽選（架空）');

INSERT INTO lab_campaign_settings (campaign_id, key, value, updated_by) VALUES
    ('c1', 'result_page_open', 'true', 'seed'),
    ('c1', 'notice', '当落結果を公開しました（架空のお知らせ）', 'seed');

INSERT INTO lab_entries (entry_no, campaign_id, member_id, store_name, result) VALUES
    ('E-0001', 'c1', 1, '東京都サンプル区店', '当選'),
    ('E-0002', 'c1', 1, 'オンライン受付',     '落選'),
    ('E-0003', 'c1', 2, '東京都サンプル区店', '当選'),
    ('E-0004', 'c1', 3, 'オンライン受付',     '落選'),
    ('E-0005', 'c1', 4, '東京都サンプル区店', '落選');

-- アプリ接続ロール（使う表と操作だけを許す）
CREATE ROLE lab_app LOGIN PASSWORD 'lab_app_demo_pass';
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO lab_app;
GRANT SELECT ON lab_members, lab_operators, lab_campaigns, lab_entries TO lab_app;
GRANT SELECT, INSERT, UPDATE ON lab_campaign_settings TO lab_app;
GRANT SELECT, INSERT, UPDATE ON lab_setting_changes TO lab_app;
GRANT USAGE ON SEQUENCE lab_setting_changes_change_id_seq TO lab_app;
-- 記録は追記だけ（アプリから書き換え・削除・読み出しはできない）
GRANT INSERT ON lab_access_log TO lab_app;
GRANT USAGE ON SEQUENCE lab_access_log_log_id_seq TO lab_app;
