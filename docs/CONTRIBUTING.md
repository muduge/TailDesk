# Contributing to TailDesk

Thanks for helping maintain TailDesk! File issues and pull requests in
[muduge/TailDesk](https://github.com/muduge/TailDesk) (default branch `master`).
English and Chinese reports are welcome.

For vulnerabilities, use [the security policy](SECURITY.md) instead of a public
issue containing credentials or exploit details.

## Before you start

- Read [BUILDING.md](../BUILDING.md) for the toolchain, build and test recipes,
  and [FORK.md](../FORK.md) for the fork's product boundary and ownership.
- Look at existing issues / pull requests to avoid duplicate work.

## Pull requests

- Target `master`; keep changes focused; rebase on the latest `master` before
  submitting.
- Conventional Commit style messages are encouraged. Add a
  `Signed-off-by` trailer (Developer Certificate of Origin,
  <https://developercertificate.org>), e.g. `git commit -s`.
- Preserve upstream copyright, authorship, and component licenses.
- Keep `README.md`, `README.zh-CN.md` and `BUILDING.md` consistent when changing
  user-facing behavior or build steps.
- Do not commit signing keys, pairing codes, `tc…` addresses, cloud tokens,
  local configuration, generated packages, or files containing your
  SDK/toolchain paths.
- For a bug fix, add or run the relevant behavior check; do not infer runtime
  support from a successful library build alone.

## Checks

Run the relevant subset from the repository root (see
[BUILDING.md](../BUILDING.md) for setup):

```powershell
cd flutter; flutter analyze lib; flutter test --no-pub
cargo check --lib --features flutter
cd libs\tailcat-ffi; go vet ./...; go test -count=1 ./...
```

`flutter analyze lib` must have **0 errors** (existing info/warnings are OK);
tests should pass (one test is skipped on non-web platforms by design).

GUI, mobile camera/permission, reconnect, and lifecycle changes also need actual
application verification on the affected platform. Use isolated configurations
and networks when a test could otherwise disturb existing sessions.

Bridge files under `src/bridge_generated*.rs` and `flutter/lib/generated_bridge.dart`
are committed. Do not regenerate them as a side effect of an unrelated change.

## License

Contributions are distributed under the existing [AGPL-3.0 license](../LICENCE),
with separately licensed components retaining their notices. See
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).
