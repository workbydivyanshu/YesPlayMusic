# Release Process

## Publishing a New Version

The helper script `scripts/release/prepare.py` assists with release preparation:

- `notes`: drafts release notes from git commits since the last tag.
- `bump <version>`: updates `pubspec.yaml` (`version: <version>+<major*10000+minor*100+patch>`), `lib/version.dart`, and moves `[Unreleased]` changes under the new version in `CHANGELOG.md`.
- `check`: validates version numbers, changelog entries, and tag alignment before tagging.

Manual release steps:

1. Update `version` in `pubspec.yaml` (for 4.0.0: `4.0.0+40000`) and `appVersion` in `lib/version.dart` (`4.0.0`). `test/version_test.dart` ensures they match.
2. Move unreleased changes in `CHANGELOG.md` under the new version heading `## [<version>] - YYYY-MM-DD` and add a compare link.
3. Run the release checks and commit:

   ```sh
   flutter analyze --no-fatal-infos
   flutter test test/version_test.dart test/l10n_test.dart
   scripts/release/prepare.py check
   git commit -am "chore(release): bump version to 4.0.0"
   git tag v4.0.0
   git push origin main v4.0.0
   ```

4. The GitHub Actions **Release** workflow is triggered by `v*` tags (or `workflow_dispatch` with a `tag` input). It builds:
   - `YesPlayMusic-<version>-x86_64.AppImage`
   - `YesPlayMusic-<version>-windows-x64-setup.exe`
   - `YesPlayMusic-<version>-macos.zip` and `YesPlayMusic-<version>-macos.dmg` (Apple Silicon)
   - `YesPlayMusic-<version>-macos-x64.zip` and `YesPlayMusic-<version>-macos-x64.dmg` (Intel)
5. The release job requires macOS, Windows, and Linux builds to succeed. Before creating the release it asserts `dist/` contains exactly those six files, generates `SHA256SUMS` in the order AppImage, setup.exe, macos.zip, macos.dmg, macos-x64.zip, macos-x64.dmg, and re-checks the directory contains exactly the six files plus `SHA256SUMS`.
6. The workflow creates a **draft** GitHub Release. No portable ZIP, Linux tarball, or legacy `latest*.yml` files are produced. Download and verify the assets, then publish the draft from the GitHub UI or with:

   ```sh
   gh release view v4.0.0 --json isDraft,assets
   # download the seven assets into an empty directory, then:
   sha256sum -c SHA256SUMS
   gh release edit v4.0.0 --draft=false --latest
   ```

   Do not publish a partial draft. If a platform build fails, fix the workflow/code and rerun the workflow for the tag.

### Unsigned Builds

The 4.0.0 release is not code-signed or notarized:

- **macOS**: right-click the app and choose **Open**, or remove the quarantine attribute with `xattr -dr com.apple.quarantine /Applications/YesPlayMusic.app`.
- **Windows**: if SmartScreen warns, click **More info → Run anyway**.

Update checks use the GitHub Releases API from **Settings → About** on all platforms. Native Sparkle/WinSparkle keys are not configured for the final release.

## Optional macOS Signing and Notarization

These repository secrets/variables are optional; leaving them unset produces the unsigned builds described above.

| Name | Type | Description |
| --- | --- | --- |
| `MACOS_CERTIFICATE_P12` | Secret | Developer ID Application certificate and private key exported as `.p12`, base64 encoded (`base64 -i cert.p12 \| pbcopy`) |
| `MACOS_CERTIFICATE_PASSWORD` | Secret | Password protecting the `.p12` export |
| `MACOS_SIGNING_IDENTITY` | Variable | Full identity string, e.g. `Developer ID Application: Your Name (ABCDE12345)` (inspect via `security find-identity -v -p codesigning`) |
| `APPLE_API_KEY_P8` | Secret | App Store Connect API Key (`.p8` file) in base64 |
| `APPLE_API_KEY_ID` | Secret | Key ID of the App Store Connect API key |
| `APPLE_API_ISSUER_ID` | Secret | Issuer ID from App Store Connect |

1. **Developer ID Certificate**: In Xcode → Settings → Accounts → Manage Certificates, click `+` and select **Developer ID Application** (requires Account Holder or Admin role). Export the certificate with its private key from **Keychain Access** as `.p12`.
2. **App Store Connect API Key**: Navigate to [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api) → Users and Access → Integrations → App Store Connect API. Create a key with **Developer** permissions, download the `.p8` file, and note the Key ID and Issuer ID.

## Local Release Builds

```sh
flutter build macos --release     # Outputs to build/macos/Build/Products/Release/YesPlayMusic.app
flutter build windows --release   # Outputs to build/windows/x64/runner/Release/
flutter build linux --release     # Outputs to build/linux/x64/release/bundle/
```

Linux build dependencies:
`clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libmpv-dev`
