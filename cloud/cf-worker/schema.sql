-- TailDesk Cloud（Cloudflare Workers + D1）表结构
-- 只存元数据：账号、会话、地址簿、设备列表。不存连接内容、不做审计。
-- 全部 IF NOT EXISTS，可重复执行。
--
-- 远程库：npx wrangler d1 execute taildesk-db --remote --file=./schema.sql
-- 本地库：npx wrangler d1 execute taildesk-db --local  --file=./schema.sql

CREATE TABLE IF NOT EXISTS td_accounts (
  username TEXT PRIMARY KEY,
  salt TEXT NOT NULL,
  hash TEXT NOT NULL,
  algo TEXT NOT NULL DEFAULT 'pbkdf2-sha256',
  created_at INTEGER NOT NULL,
  totp_secret TEXT NOT NULL DEFAULT '',
  totp_enabled INTEGER NOT NULL DEFAULT 0,
  -- 最近一次成功使用的 TOTP 时间步：同一个验证码在窗口期内不能再次使用（防重放）。
  totp_last_step INTEGER NOT NULL DEFAULT 0,
  -- 最近一次成功登录时间（毫秒）；由 /api/login 更新，管理后台展示用。
  last_login INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS td_sessions (
  token_hash TEXT PRIMARY KEY,
  username TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS td_addressbook (
  username TEXT NOT NULL,
  device_id TEXT NOT NULL,
  name TEXT NOT NULL DEFAULT '',
  server TEXT NOT NULL DEFAULT '',
  perms INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (username, device_id)
);

CREATE TABLE IF NOT EXISTS td_devices (
  username TEXT NOT NULL,
  device_id TEXT NOT NULL,
  name TEXT NOT NULL DEFAULT '',
  platform TEXT NOT NULL DEFAULT '',
  last_seen INTEGER NOT NULL,
  PRIMARY KEY (username, device_id)
);

-- ---------------------------------------------------------------------------
-- 短 ID（9 位数字）↔ 完整 tailcat 地址
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 管理后台（唯一 operator，单行 id = 1）
-- ---------------------------------------------------------------------------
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

-- 一次性恢复码（备用二要素，不依赖认证器 App）：只存 PBKDF2 哈希，用后置 used_at。
CREATE TABLE IF NOT EXISTS operator_recovery (
  code_hash TEXT PRIMARY KEY,
  used_at INTEGER,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_operator_recovery_created_at ON operator_recovery(created_at);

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

-- 普通用户的禁用 / 软删标记（独立表，不改动 td_accounts 既有列语义）。
CREATE TABLE IF NOT EXISTS op_user_flags (
  username TEXT PRIMARY KEY,
  disabled INTEGER NOT NULL DEFAULT 0,
  deleted_at INTEGER,
  updated_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_op_user_flags_disabled ON op_user_flags(disabled);
