## 改了什么

<!-- 简述改动与动机；关联 issue 写 `Closes #123` -->

## 怎么验证的

- [ ] `flutter analyze lib` → 0 error
- [ ] `flutter test --no-pub`
- [ ] `cargo check --lib --features flutter`
- [ ] `cd libs/tailcat-ffi && go vet ./... && go test -count=1 ./...`
- [ ] 实际开应用验证过（平台 / 场景）：

## 检查

- [ ] 没有提交凭据、`tc…` 地址、配对码、token、签名材料或本地构建产物
- [ ] 改了用户可见行为 / 构建步骤时，同步了 README / BUILDING
- [ ] 提交带 `Signed-off-by`（DCO，`git commit -s`）
- [ ] 涉及 UI 的改动附了截图或录屏（可选）

---

**English (optional)**: describe the change, how it was verified, and confirm no secrets/credentials are included.
