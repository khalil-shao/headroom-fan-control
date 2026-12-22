# Contributing to Headroom

English and Chinese reports are welcome. 欢迎使用中文或英文提交反馈。

[Test your Mac](docs/HardwareTesting.md) · [机型适配实测指南](docs/HardwareTesting.md#中文)

## Reproduce a problem

Include the Headroom version, macOS version, model identifier from `sysctl -n hw.model`, selected curve and temperature source. Describe what you expected, what happened and how to reproduce it. Include the Headroom service version. Redact personal curve names and account paths in screenshots. For hardware reports include fan count and RPM ranges from **Fan Status → Copy Hardware Report** or the read-only `./build/fancurved sensors` command.

## Check a change

Run `./build.sh check` and `./build.sh` in a macOS desktop session. Tests exercise the editor and control policy with synthetic data. The normal build produces the GUI and privileged service separately. Neither command installs the service.

- For UI changes, check both languages and keep the keys and format placeholders in the two `Resources/*.lproj/Localizable.strings` files aligned.
- For control changes, add a deterministic example in `Tests/Check.swift` for the affected transition. Describe when the service returns control to macOS.
- For device support, include read-only observations first. Include the fan control and system handoff results, marking any untested steps.

In a pull request, include the behavior change, checks run, and which hardware paths you verified. Keep generated builds, history and personal configuration out of commits.

## 中文简要说明

反馈时请注明应用版本、macOS 版本、机型标识、服务来源、曲线和温度来源，并附复现步骤与预期结果。截图前请遮住私人曲线名和账户路径。提交前运行上面的两条构建命令。界面变更需核对中英文，策略变更请附可复现的模拟数据，并说明实际验证过的硬件范围。

## Publish a release · 发布版本

Pushes to `main` and pull requests run checks. To publish, update `CFBundleShortVersionString` and increment `CFBundleVersion` in `Info.plist`. Commit bilingual notes in `docs/releases/vX.Y.Z.md` alongside the version change. Push the matching `vX.Y.Z` tag on that commit to test, build and publish the DMG, SHA-256 checksum and notes.

推送 `main` 或提交 PR 会触发检查。发版时，在 `Info.plist` 更新版本号并递增构建号，一起提交中英文说明（[示例](docs/releases/v2.4.0.md)）。在该提交上创建并推送对应的 `vX.Y.Z` 标签，检查通过后会自动发布 DMG、SHA-256 校验文件和说明。
