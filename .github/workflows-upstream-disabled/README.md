# 已禁用的上游 CI 工作流备份

这里的 13 个 workflow 继承自 SealDesk 上游，依赖上游仓库的 Secret、签名、发布标签与外部仓库，不适用于 TailDesk 的私有仓库，已全部移出 `.github/workflows/`（GitHub 只扫描该目录）。

- 本目录仅作参考备份，**不会**被 GitHub Actions 自动执行。
- TailDesk 专用 CI 见 `.github/workflows/taildesk-ci.yml`。
- 如需恢复其中某个流程，请先改写仓库路径、Secret、签名与 runner 配置，再移回 `.github/workflows/`。
