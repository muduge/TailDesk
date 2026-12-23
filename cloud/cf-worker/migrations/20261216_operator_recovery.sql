-- 一次性恢复码：管理后台的备用二要素登录方式（不需要任何认证器 App）。
--
-- 表里只存恢复码的 PBKDF2-SHA256 哈希（与 operator.password_hash 同一套方案，
-- 固定盐 'taildesk-operator-recovery-v1'，便于按哈希直接查表），明文只在
-- /api/lg051222/recovery/regenerate 的响应里出现一次，并另存到本机凭据文件。
--
-- 一次性语义：校验通过时把 used_at 置为当前毫秒时间戳，条件是 used_at IS NULL，
-- 因此同一个恢复码第二次使用必然更新 0 行 → 判为无效。
--
-- 远程执行：
--   npx wrangler d1 execute taildesk-db --remote --file=./migrations/20261216_operator_recovery.sql

CREATE TABLE IF NOT EXISTS operator_recovery (
  code_hash TEXT PRIMARY KEY,
  used_at INTEGER,
  created_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_operator_recovery_created_at ON operator_recovery(created_at);
