# 发布流程

## 发一个新版本

`scripts/release/prepare.py` 可协助发版：

- `notes`：从上个标签以来的提交起草更新日志。
- `bump <version>`：修改 `pubspec.yaml`（`version: <version>+<major*10000+minor*100+patch>`）和 `lib/version.dart`，并把 `[Unreleased]` 移到新版本下。
- `check`：打标签前检查版本号、更新日志和标签。

手动步骤：

1. 修改 `pubspec.yaml` 的 `version`（4.0.0 为 `4.0.0+40000`）与 `lib/version.dart` 的 `appVersion`（`4.0.0`），`test/version_test.dart` 会检查两者一致。
2. 在 `CHANGELOG.md` 中把 `[Unreleased]` 内容移到 `## [<version>] - YYYY-MM-DD` 并补上比较链接。
3. 运行检查并提交：

   ```sh
   flutter analyze --no-fatal-infos
   flutter test test/version_test.dart test/l10n_test.dart
   scripts/release/prepare.py check
   git commit -am "chore(release): bump version to 4.0.0"
   git tag v4.0.0
   git push origin main v4.0.0
   ```

4. 推送 `v*` 标签（或 `workflow_dispatch` 输入 `tag`）会触发 GitHub Actions 的 **Release** 工作流，构建：
   - `YesPlayMusic-<version>-x86_64.AppImage`
   - `YesPlayMusic-<version>-windows-x64-setup.exe`
   - `YesPlayMusic-<version>-macos.zip` 与 `YesPlayMusic-<version>-macos.dmg`（Apple Silicon）
   - `YesPlayMusic-<version>-macos-x64.zip` 与 `YesPlayMusic-<version>-macos-x64.dmg`（Intel）
5. release job 要求 macOS、Windows、Linux 三个平台都成功。创建 Release 前先断言 `dist/` 恰好只包含这 6 个文件，再按 AppImage、setup.exe、macos.zip、macos.dmg、macos-x64.zip、macos-x64.dmg 的顺序生成 `SHA256SUMS`，最后再次断言目录恰好包含 6 个文件加 `SHA256SUMS`。
6. 工作流会创建一个**草稿** Release。不会生成 portable ZIP、Linux tar.gz 或旧版 `latest*.yml`。下载并校验资产后，在 GitHub 页面发布草稿，或执行：

   ```sh
   gh release view v4.0.0 --json isDraft,assets
   # 把 7 个资产下载到空目录后：
   sha256sum -c SHA256SUMS
   gh release edit v4.0.0 --draft=false --latest
   ```

   不要发布不完整的草稿。若某个平台构建失败，修复后重新运行该标签的工作流。

### 未签名构建

4.0.0 版本没有代码签名或公证：

- **macOS**：右键应用选择「打开」，或执行 `xattr -dr com.apple.quarantine /Applications/YesPlayMusic.app`。
- **Windows**：SmartScreen 提示时点「更多信息 → 仍要运行」。

更新检查在所有平台上都通过「设置 → 关于」读取 GitHub Releases API。最终版本未配置 Sparkle/WinSparkle 密钥。

## 可选的 macOS 签名和公证

以下 Secrets / Variables 为可选项；不配置时产出上面的未签名构建。

| 名字 | 类型 | 内容 |
| --- | --- | --- |
| `MACOS_CERTIFICATE_P12` | Secret | 「Developer ID Application」证书连同私钥导出的 .p12，再 base64 编码（`base64 -i cert.p12 \| pbcopy`） |
| `MACOS_CERTIFICATE_PASSWORD` | Secret | 导出 .p12 时设置的密码 |
| `MACOS_SIGNING_IDENTITY` | Variable | 证书完整名字，例如 `Developer ID Application: Your Name (ABCDE12345)`，可用 `security find-identity -v -p codesigning` 查看 |
| `APPLE_API_KEY_P8` | Secret | App Store Connect API 密钥（.p8 文件）的 base64 |
| `APPLE_API_KEY_ID` | Secret | 密钥的 Key ID |
| `APPLE_API_ISSUER_ID` | Secret | Issuer ID |

1. **Developer ID 证书**：Xcode → Settings → Accounts → Manage Certificates 点 + 选择「Developer ID Application」（需 Account Holder 或 Admin 权限）。在「钥匙串访问」中连同私钥导出为 .p12。
2. **App Store Connect API 密钥**：[App Store Connect](https://appstoreconnect.apple.com/access/integrations/api) → 用户和访问 → 集成 → App Store Connect API 创建「Developer」权限密钥，下载 .p8 并记录 Key ID 与 Issuer ID。

## 本地出包

```sh
flutter build macos --release     # build/macos/Build/Products/Release/YesPlayMusic.app
flutter build windows --release   # build/windows/x64/runner/Release/
flutter build linux --release     # build/linux/x64/release/bundle/
```

Linux 构建依赖：`clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libmpv-dev`。
