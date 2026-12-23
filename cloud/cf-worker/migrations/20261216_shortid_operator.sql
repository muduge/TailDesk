-- TailDesk Cloud 迁移：短 ID + 管理后台（lg051222）
-- 远程执行：wrangler d1 execute taildesk-db --remote --file=./migrations/20261216_shortid_operator.sql
-- 已存在的库执行一次；ALTER TABLE 重复执行会报 duplicate column（正常）。

-- 用户最近登录时间（管理后台展示用；现有 /api/login 成功时更新）。
ALTER TABLE td_accounts ADD COLUMN last_login INTEGER NOT NULL DEFAULT 0;

-- 短 ID：9 位数字主键，完整地址唯一。
CREATE TABLE IF NOT EXISTS short_ids (
  short_id TEXT PRIMARY KEY,
  address TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL DEFAULT '',
  platform TEXT NOT NULL DEFAULT '',
  owner TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  last_seen INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_short_ids_owner ON short_ids(owner);
CREATE INDEX IF NOT EXISTS idx_short_ids_created_at ON short_ids(created_at);
CREATE INDEX IF NOT EXISTS idx_short_ids_last_seen ON short_ids(last_seen);

-- 管理后台：唯一 operator（单行 id = 1）。
CREATE TABLE IF NOT EXISTS operator (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  username TEXT NOT NULL,
  password_hash TEXT NOT NULL,
  password_salt TEXT NOT NULL,
  iterations INTEGER NOT NULL DEFAULT 100000,
  totp_secret TEXT NOT NULL DEFAULT '',
  totp_last_step INTEGER NOT NULL DEFAULT 0,
  failed_attempts INTEGER NOT NULL DEFAULT 0,
  locked_until INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS op_sessions (
  token_hash TEXT PRIMARY KEY,
  username TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  last_seen_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_op_sessions_expires_at ON op_sessions(expires_at);

CREATE TABLE IF NOT EXISTS op_audit_log (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  actor TEXT NOT NULL DEFAULT '',
  action TEXT NOT NULL,
  target_type TEXT NOT NULL DEFAULT '',
  target_id TEXT NOT NULL DEFAULT '',
  detail TEXT NOT NULL DEFAULT '',
  ip TEXT NOT NULL DEFAULT '',
  ua TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_op_audit_created_at ON op_audit_log(created_at);
CREATE INDEX IF NOT EXISTS idx_op_audit_action ON op_audit_log(action, created_at);

-- 用户禁用 / 软删标记。
CREATE TABLE IF NOT EXISTS op_user_flags (
  username TEXT PRIMARY KEY,
  disabled INTEGER NOT NULL DEFAULT 0,
  deleted_at INTEGER,
  updated_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_op_user_flags_disabled ON op_user_flags(disabled);
