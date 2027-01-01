# YesPlayMusic Upstream Sync & Engineering Guidelines

This repository is YesPlayMusic (maintained by Vianca). Its upstream source bench is `https://github.com/qier222/YesPlayMusic`.
Aubade-grade engineering standards apply across all platform, framework, and plugin layers.

**Never merge or cherry-pick upstream commits into this repository.**
Sync by inspecting upstream diffs and adapting relevant, verified hunks cleanly to our codebase.

---

## 1. Upstream Sync Protocol

1. **Baseline Marker**:
   - The current reviewed upstream baseline marker is **`df823c20`** (`upstream/main` tip at the Wave 23 review; the triaged range `a242b7b4..df823c20` is 54 commits, all reviewed).
   - Start the next upstream sync review from `df823c20`.
   - **Flutter tail fully synced (Wave 23)**: `4510911b` was the final upstream Flutter commit. Ported by content: `e48c6aa4` (Windows IPC isolate capture fix), `4510911b` (keyed artist rows + bounded lazy avatars), `889c2cfc` (⌘W/Ctrl+W window close + macOS Window menu Close item). Skipped: `1950209b` (`FUNDING.yml`) and `d9055c52` (docs build-matrix table).
   - **Go rewrite intentionally skipped**: `654e7a56..df823c20` rewrites upstream into Go/`mygo` and deletes the Flutter tree. We stay on Flutter Enhanced Edition; rather than porting the Go stack, selectively backport clean-room hardening fixes (Wave 23: `2830783e` installer/uninstaller tray-process guard, `ff0f716c` read-only-source heart guard, `d73d13f3` fixed 5% volume wheel steps). Remaining `v3.2.0` candidates (`#2693`, `#2694`, `#2696`, `#2698`, `#2699`, `#2701`, `#2702`, `#2704`, `#2705`, `#2708`, `#2709`) are noted for Wave 24 triage.
2. **Commit Triage Matrix**:
   - **SKIP (Unconditional)**:
     - Telemetry & analytics (e.g. `lib/analytics.dart`, GA4 tokens, external tracking endpoints).
     - Upstream landing page deployments (`landing/`, Cloudflare Workers).
     - Upstream PR auto-close workflows or author-specific release infrastructure.
     - Commits reverting English localization back to Chinese-only.
   - **PORT**:
     - Core audio engine stability, gapless playback, and performance improvements.
     - Linux runner and window management hardening.
     - Plugin sandboxing, symlink security guards, and timeout isolation.
     - Localization improvements (translated and aligned to our ARB catalogs).
   - **ADAPT**:
     - Player or Now Playing features that touch shared UI surfaces. Must preserve the Aubade multi-source lyrics engine, single-track repeat mode, and desktop layout ergonomics.
3. **Branch & Release Flow**:
   - All ports and new features land on the **`mainline` branch first**.
   - Verification gate:
     - `flutter analyze --no-fatal-infos` (0 issues).
     - `flutter test --exclude-tags=live` (all tests passing, currently 601+).
     - `readelf -d` on Linux runner verifying `libgcc_s.so.1` precedes `libflutter_linux_gtk.so`.
     - Standalone AppImage build and packaging verification.
   - Fast-forward merge `mainline` → `main`.
   - Update `AGENTS.md` marker and release notes.

---

## 2. Inviolable Core Architecture Rules

* **Zero-Telemetry Policy**:
  - Telemetry is permanently disabled. No GA4 Measurement Protocol tokens, no Google Analytics pings, no user tracking.
  - `Analytics` in `lib/analytics.dart` is a strict, no-op service. Never re-introduce background telemetry timers or sockets.
* **Full English UI & Multi-Lingual ARB Support**:
  - All user-facing UI labels, tooltips, dialogs, and errors must render in English by default.
  - When introducing new UI text, always add typed localization keys across all 9 ARB message catalogs (`app_en.arb`, `app_zh.arb`, `app_zh_Hant.arb`, `app_de.arb`, `app_es.arb`, `app_fr.arb`, `app_ja.arb`, `app_ko.arb`, `app_ru.arb`) and regenerate via `flutter gen-l10n`.
  - Headless unit tests (`test/`) that assert specific legacy strings use `lookupAppLocalizations(const Locale('zh'))` as an explicit test seam.
* **Aubade Multi-Source Lyrics Engine**:
  - Preserve `lib/lyrics/lyrics_models.dart`, `lyrics_providers.dart`, and `lyrics_repository.dart`.
  - All online providers (Apple Music, Lrc.Red, BetterLyrics, Kugou, LyricsPlus, Unison, LRCLIB, Musixmatch) + local sidecar fallback must remain functional with 4s preferred word-sync race. Musixmatch is demoted to a last-resort line-sync fallback behind the working providers (kept in the race, never displacing them).
  - Per-track persistent timing offsets (`lyricsOffsets` in `prefs.json`) and Now Playing lyrics control popover must be maintained.
* **Linux Platform Native Citizenship**:
  - Runner CMake: `--no-as-needed,-lgcc_s` linker options must precede `flutter_linux_gtk` in `linux/runner/CMakeLists.txt` to prevent LuaJIT/libmpv SIGSEGV.
  - Window placement: unified pure-C placement rules in `native/window_placement.h` persisting `window.json` (`g_get_user_data_dir()/YesPlayMusic/window.json`) with 500ms debounce, maximized/fullscreen/minimized/tiled skip, multi-monitor clamping, and Linux short-display height limits.
  - Packaging: AppImage packaged with relative library symlinks, `${LD_LIBRARY_PATH:-}` safe wrapper expansion, and installed to `~/Applications/YesPlayMusic-<version>-x86_64.AppImage`.

---

## 3. Shipped Wave History

| Wave | Commits | Key Deliverables |
|---|---|---|
| **Wave 01** | `a51dda2`, `b1c803b`, `7226b1b` | Linux LuaJIT SIGSEGV fix, window geometry persistence, Linux AppImage packaging workflow |
| **Wave 02** | `5259593`, `85157ad`, `9306d17` | AppImage headless CI hardening, maximized window bounds guard & 500ms I/O debounce, album shelf virtualization |
| **Wave 03** | `19e15e7`, `174e3ab`, `aa92d54` | Album shelf NaN edge-scroll crash fix, 3-state RepeatMode (`off`, `all`, `one`), unmaximized dimension preservation |
| **Wave 04** | `33316a7`, `35e8ed6`, `89c5489` | Aubade multi-source lyrics engine (6 providers, sanitizers, LRU cache, word-sync race), persistent timing offset, lyrics control popover, plain lyrics fallback |
| **Hardening** | `241b5b4`, `1373a9a`, `3d3e337`, `c5ad2f6` | English docs & localization, AppRun variable fix, sidebar logo in-app navigation, complete Google Analytics telemetry purge |
| **Audit & Fix** | `6c2be7d`, `6a7334a`, `957dd7c` | Window workarea clamp on monitor disconnect, timer use-after-free fix on destroy, 39 regression tests added (291 passed) |
| **Wave 05** | `9570908`, `e0bc52d`, `60c7fd6` | Symlink security guard on plugin install, dark GTK theme preference & keepRunning channel, settings nav overflow & locale storage sizes |
| **Wave 06** | `48840dc`, `bdba2fa`, `451ca0e` | Per-folder background isolate scanner with 30s watchdog & cancel, plugin conflict handling & auto-updates, coverflow library tab & mini-lyric persistence (310 tests) |
| **Wave 07** | `06a9e30`, `2a3fe9c`, `debccb5` | Gapless playback in mpv, 10-band ISO Equalizer & ReplayGain, Sleep timer with 20s fade-out, Now Playing card deck cover animation & RGB background fade (331 tests) |
| **Wave 08** | `397af25`, `9110b2f`, `44a4900` | Plugin scrobbling & playback events, local IPC socket/pipe sandbox, WebDAV official plugin, scoped host.files, Test Connection probe (341 tests) |
| **Wave 09** | `96b11e0`, `17eb5c0`, `1f2278b`, `a1dd7ad` | Windows custom title bar, macOS Intel x64 support + per-arch updater, Dynamic Island notch mini-player & unified waveform, Release.xcconfig arm64e fix (342 tests) |
| **Wave 10** | `6676633`, `95d268b`, `1c9c0db`, `abf2152`, `c5b7157`, `c0e635e`, `54a6ab6` (7 audited, clean); `c660b56`, `2982e6c`, `bcbcfd4` (new) | Upstream audit of 7 landed commits (all clean), media-keys platform gating, artist on-demand discography cards, LRC offset tags applied anywhere — analyze 0 issues, 351 tests passing, Linux build + AppImage verified |
| **Wave 11** | `078998b`, `67a25b2`, `2781119`, `a28b20e`, `7b7d6ef`, `6190b8c`, `08db255`, `628f53b`, `172d4c9` | Queue relaunch order & distinct repeated entries, engine duration fallback + unified seek, local lyrics cache rescan, disc subfolder cover inheritance, enhanced LRC prefix text + nearest translation cue, MCP search truncation indicator, equalizer wheel/trackpad isolation, library song-list year rail via ValueNotifier, playlist card refresh + self-exclusion — analyze 0 issues, 381 tests passing |
| **Wave 12** | `c2d614c`, `1c580c5`, `d49b649`, `c5d12d7`, `57aff4c`, `7fccf1e`, `39256a5` | Space-separated LRC milliseconds, stable search mergeSort, prelude dimming, mpv `sub-auto=no`, gapless cleanup, dual About buttons, MP3 LAME duration & uppercase sidecars, TPE1/TPE2 split, multi-disc fallback, album header avatar, mini-player clearance, shelf spines, Windows SMTC + early hide-to-tray, plain-lyrics controls & forced synced race |
| **Wave 13** | `dae347b`, `6ffb279`, `9c7b07a`, `1e82515` | Playback restart guard, UTF-16 sidecar `.lrc`, localized count formatting & MCP artwork data URIs, artist bubble & centered hero layout, short-display Linux height cap, default library tab setting, plugin playlist saving, cached cover-art colors & startup image eviction fix, Windows taskbar media buttons + AUMID identity, cross-platform track notifications, dynamic `ScrollEdgeFade` across 14+ views (497 passed) |
| **Wave 14** | `c0b60fa`, `d43c4bc`, `e5c87b4`, `7de7510`, `e434d74` | Year scrubber top-tick alignment, 3-state `RepeatMode` persistence (`player.json`/MCP), plugin startup flash fix, dynamic capability-filtered search tabs, persistent `local_index.json` + incremental scan, customizable in-app/global shortcuts (`ShortcutsTab` + Win/macOS/Linux handlers), live 6-band capsule spectrum (`audio_tap.c`/`spectrum.{h,c}`/`Spectrum.swift`), shared 60 Hz `FrameClock` & repaint isolation, unified C `native/window_placement.h` across all runners — analyze 0 issues, 601 passed (1 skipped) |
| **Wave 15** | `42946d23`, `161a576b`, `0fdd3891`, `4e12cef9`, `74f31ffc` | Plugin host API expansion: local plugin sync + atomic replace + `.zip` install, diagnostics & call tracing, read-only player bridge, toast & dialog host API, scoped cache invalidation |
| **Wave 16** | `bfc279e2`, `b0e52f55`, `e560c55f`, `6a82e385`, `4567099b`, `c1ade285`, `24e0b04d`, `d9e15357` | Windows/Linux web sign-in + restored edit shortcuts, card context menus & safe submenu triangles, search suggestions, scroll-position restoration, song-list A-Z/Z-A sort, playlist management + drag reorder |
| **Wave 17** | `13169862`, `ba7f98dd`, `c4eaadaf`, `c5e318c1`, `b11c68f8`, `00843454`, `ae0e2bdb`, `cd9ece04`, `94a6152e` | Linux MPRIS D-Bus media session, macOS Dock playing-cover silhouette, queue lookahead prefetch, Now Playing lyrics virtualization & repaint isolation, shelf/row geometry caching, lazy single-category search, bounded cover-color preload — analyze 0 issues |
| **Wave 18** | `3dd68cd6`, `2813f001` | 8 new app locales (id, it, nl, pl, pt, th, tr, vi) for 17 total, macOS xcode-27 dual-arch (arm64 + x64) build with SDK gate — analyze 0 issues |
| **Wave 19** | `9dc87c0a`, `72983e5f`, `f03bc8da`, `4af42b03`, `b6f920da`, `872bfe07`, `c271cc79`, `0b5e7b8d`, `db7e4d3f`, `30154798`, `0ca592ef` | MPRIS node-info unref fix + `YesPlayMusic` bus name, debug/profile app-data isolation (`YesPlayMusic-dev`), Windows single instance, search hover-highlight clipping fix, skip-unavailable-tracks + library queue filtering, artist cloud→lazy list, year tick/spine layout caching, Linux status-notifier tray, plugin UI host test stabilization, UI E2E integration tests — analyze 0 issues |
| **Wave 20** | `cc2d320c`, `223e90aa`, `54349891`, `1a6d7c5f`, `ed73e725`, `da6eeb33`, `eedf4ca3` | Synced-lyrics per-track state isolation, offset-aware line seek, untimed/duplicate-cue guards, `_sync()` dispose race fix; karaoke 60 Hz `LyricsWallClock` drift/backward hysteresis, GPU per-visual-line word sweep + 500 ms exit fade, joined/RTL, KPoe `LyricsPlus` + `Unison` providers, diacritic/language matching, word-sync cache TTL — analyze 0 issues |
| **Wave 21** | `533496b6`, `b73ec9bf`, `6c8e39d4`, `cb13a616`, `6538345e`, `8e628614`, `120e4fff`, `9ca4b4c8` | Queued-lyrics prefetch fallback, Linux close-to-tray signal order, mouse drag/double-click text selection, scene-aware plugin image variants, plain-text selectable diagnostics log, removal of unimplemented protocol fields, resilient UI-host dialog test polling — analyze 0 issues |
| **Wave 22** | `fea5b77a`, `d45e424d`, `fd20311b`, `351f4c01`, `57be2ebc`, `b2953a45` | Upstream plugin install row grouping (`a242b7b4`) + `file_selector_platform_interface` dev support, stream-only plugin `lyricsLoading` fix, duet spatial alignment (`oppositeTurn` staging + sweep anchors), inline romanization & persisted `lyricMode` controls across 17 locales with matching-scale inactive-row stacking, prelude/interlude breathing-dots countdown (`lyricInterludeState`) — analyze 0 issues |
| **Wave 23** | `ccea6028`, `af708d4a`, `2c72d416`, `49c63734`, `46123d45`, `e0b18866` | Final upstream Flutter tail ported by content (`e48c6aa4` Windows IPC isolate helpers, `4510911b` keyed artist rows + bounded lazy avatars, `889c2cfc` ⌘W/Ctrl+W window close + Window menu), surgical `v3.2.0` backports (`2830783e` installer/uninstaller tray-process guard, `ff0f716c` read-only-source heart guard + `toastLikesReadOnly` across 17 ARBs, `d73d13f3` fixed 5% volume wheel steps), baseline marker advanced to `df823c20` with the Go/`mygo` rewrite stack (`654e7a56..df823c20`) intentionally skipped — analyze 0 issues |

---

## 4. Standard Verification Commands

```bash
# 1. Static analysis (must be 0 issues)
flutter analyze --no-fatal-infos

# 2. Automated test suite (all 1229+ tests must pass)
flutter test --exclude-tags=live

# 3. Release build verification
flutter build linux --release --build-name 4.0.0 --build-number 40000

# 4. AppImage packaging & local installation
VERSION=4.0.0 ./linux/packaging/build_appimage.sh
cp dist/YesPlayMusic-4.0.0-x86_64.AppImage ~/Applications/YesPlayMusic-4.0.0-x86_64.AppImage.new
chmod +x ~/Applications/YesPlayMusic-4.0.0-x86_64.AppImage.new
mv -f ~/Applications/YesPlayMusic-4.0.0-x86_64.AppImage.new ~/Applications/YesPlayMusic-4.0.0-x86_64.AppImage
ln -sfn /home/whocares/Applications/YesPlayMusic-4.0.0-x86_64.AppImage /home/whocares/Applications/YesPlayMusic.AppImage
```
