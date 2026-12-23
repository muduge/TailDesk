-- 一次性回填：老账号的 last_login 从 td_sessions.created_at 推断（迁移新增列后默认全为 0）。
-- 仅对 last_login = 0 且存在会话记录的账号生效；可重复执行（幂等）。
UPDATE td_accounts
SET last_login = COALESCE(
  (SELECT MAX(s.created_at) FROM td_sessions s WHERE s.username = td_accounts.username),
  0
)
WHERE last_login = 0
  AND EXISTS (SELECT 1 FROM td_sessions s WHERE s.username = td_accounts.username);
