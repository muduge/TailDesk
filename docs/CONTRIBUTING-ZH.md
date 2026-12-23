# 为 TailDesk 做贡献

感谢你愿意一起维护 TailDesk！问题和 PR 都提交在
[muduge/TailDesk](https://github.com/muduge/TailDesk)，默认分支是 `master`。
中文、英文都欢迎。

安全问题请走 [安全策略](SECURITY.md)，不要带着凭据或漏洞细节发公开 issue。

## 动手之前

- 先读 [BUILDING.md](../BUILDING.md)（工具链、构建和测试的命令）和
  [FORK.md](../FORK.md)（这个 fork 的产品边界、各模块归属）。
- 看看已有的 issue / PR，避免重复劳动。

## 提交 PR

- 目标分支 `master`；改动尽量小而聚焦；提交前 rebase 到最新的 `master`。
- 推荐用 Conventional Commit 风格的提交信息，并加上 `Signed-off-by`
  （开发者原创证书 DCO，<https://developercertificate.org>），例如 `git commit -s`。
- 保留上游的版权、作者署名和组件许可证。
- 改了用户能看到的行为或构建步骤时，把 `README.md`、`README.zh-CN.md`、
  `BUILDING.md` 一起更新。
- 不要提交：签名密钥、配对码、`tc…` 地址、云端 token、本地配置、生成的安装包，
  以及含你本机 SDK/工具链路径的文件。
- 修 bug 时补上对应的测试或行为检查；只编过库不代表运行时就能用。

## 提交前的检查

在仓库根目录跑相关的那几条（环境准备见 [BUILDING.md](../BUILDING.md)）：

```powershell
cd flutter; flutter analyze lib; flutter test --no-pub
cargo check --lib --features flutter
cd libs\tailcat-ffi; go vet ./...; go test -count=1 ./...
```

`flutter analyze lib` 必须 **0 error**（既有的 info/warning 可以不管）；测试应全部通过
（有 1 条在非 web 平台会按设计跳过）。

涉及 GUI、手机相机/权限、重连、生命周期的改动，还要在对应平台上实际开应用验证。
测试可能会打扰已有会话时，用隔离的配置和网络。

`src/bridge_generated*.rs` 和 `flutter/lib/generated_bridge.dart` 已经提交在仓库里，
不要因为无关改动去重新生成。

## 许可证

贡献按现有的 [AGPL-3.0 许可证](../LICENCE) 发布；有单独许可证的组件保留其声明。
另见 [第三方声明](../THIRD_PARTY_NOTICES.md)。
