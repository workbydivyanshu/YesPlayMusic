# Changelog

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [4.0.0] - 2027-01-01

### Features & Enhancements

- **Liked Songs Persistence & Tab**: Likes now persist in `liked.json` (atomic writes, corrupt-file quarantine) and seed from loaded libraries. Added a dedicated Liked tab with filtering, sorting, multi-select, queue support, scroll restoration, and a default-tab setting across all 17 locales.
- **Sage + Cream Theme**: Added a light, AA-contrast Sage + Cream palette alongside the default dark theme, with persisted selection, settings picker, and broad surface contrast fixes. Default theme tokens remain unchanged.
- **Listening Stats & History**: Added `playlog.json` with 50% listen-time event semantics, repeat-one refire, seek/duration/interruption guards, a 10,000-event cap, Stats and History pages, top tracks/artists/albums, last-30-days bars, and clear-with-confirm.
- **Local Playlists & Interchange**: Added the `playlists.json` store with copied covers, pin ordering, per-playlist sort overrides, drag reorder, and M3U/CSV export plus M3U import with a bounded import report.
- **Queue Enhancements**: Added a session queue lock (blocking queue-replacing edits with localized feedback), drag reorder, queue filter, and save-queue-as-playlist for local and plugin sources.
- **Backup & Restore**: Added ZIP backup/restore with manifest hashes, schema validation before writes, scrubbed preferences, pre-restore snapshots, live reload of stores/settings, credential retention, and rollback on write failure.
- **Audio Controls**: Added output-device selection with missing-device fallback and device-loss auto-pause, playback speed (0.5×–2.0×) with `scaletempo` in the mpv filter chain, and Linux system volume via `pactl`.
- **AutoEQ Profiles**: Added an AutoEQ profile picker backed by the live-probed index and `ParametricEQ.txt` files, log-nearest 10-band PK mapping with collision summing and EQ clamping, profile persistence, and Clear-to-flat.
- **Lyrics Upgrades**: Added opt-in Genius and BiniLyrics providers (`lyrics-api.binimum.org`; existing default race unchanged), optional per-line MyMemory translation with timestamp preservation and line-sync degradation, a 1200×630 lyrics share card with hashed filename, karaoke text scaling (0.8–1.6), and auto-hiding lyrics controls.
- **Diagnostics & Exclusions**: Added Settings → About diagnostics ZIP export (`logs.txt`, scrubbed prefs, system info, optional plugin diagnostics snapshot; plugin settings excluded), local folder exclusions and hidden tracks that hide library surfaces without breaking playlist/queue resolution.
- **Command Palette & Motion**: Added a keyboard-first Ctrl/Cmd+K command palette for navigation, playback, theme switching, filter focus, search handoff, and track matches. Added an app-wide Reduce Motion preference combined with the OS setting.
- **Linux Single Instance**: Added Linux runner activation-socket single-instance handling with stale-socket recovery and existing-window presentation.
- **Hardening**: Plugin settings are restricted to owner-only permissions, remote plugin installs require HTTPS (localhost/127.0.0.1 excepted), preference/store writes use serialized atomic replacement, caches are LRU-bounded, and local library surfaces received null-guards and incremental-scan stability fixes.
- **Localization**: All new UI strings are translated across 17 locales.

### Release & Packaging

- Version 4.0.0, build 40000; final release with 6 binary assets plus `SHA256SUMS` (AppImage, Windows setup, macOS arm64/x64 zip+dmg), draft-first release publishing, and no portable ZIP/tarball/legacy `latest*.yml` artifacts.
- macOS and Windows downloads are unsigned; see README for Gatekeeper/SmartScreen bypass notes.

### Not Included

- Crossfade / dual-deck playback and DJ automix.
- Exclusive bit-perfect output, independent pitch shift, and LUFS meter.
- 15-band EQ extension (the 10-band EQ + AutoEQ profiles ship instead).
- Ear Calibration wizard, Vocal/Reverb FX, and Studio Clarity DSP.
- LAN companion HTTPS and skip-silence (no LastWave backend).
- Tag editing, floating mini-player window, plugin themes, acrylic haze, and UI scale/font pickers.
- Lyrics contribution upload and YouTube-captions lyrics provider.
- System volume control on Windows/macOS (Linux ships).
- Single-instance support on macOS (Linux and Windows ship).
- Libre.fm scrobbler (Last.fm and ListenBrainz remain).
- Megalobiz lyrics provider (live probe returned HTTP 410 Gone pointing to a non-allowlisted host; no toggle or host was added).

## [3.1.5] - 2026-12-21

### Improvements & Fixes

- **Window Close Shortcut**: Added `⌘W` on macOS and `Ctrl+W` on Windows and Linux via `yesplaymusic/window` so keyboard close follows the close button (`keepRunning` hide-to-tray, fullscreen order-out on macOS, or closing a frontmost sign-in window first). Includes the macOS Window menu Close item.
- **Library Artists**: Keyed artist rows so artwork stays matched to each artist across refreshes, and bounded lazy portrait lookups to four concurrent requests.
- **Read-Only Source Hearts**: Toggling the heart on a track from a read-only plugin source leaves it unchanged and shows a toast explaining why; local tracks and the `local` source continue toggling normally.
- **Desktop Volume Wheel**: Mouse wheel events over the volume control now move volume in fixed 5% steps regardless of OS scroll multipliers, while trackpad scrolls stay smooth and capped at 5% per event.
- **Windows IPC & Installer Guard**: Extracted top-level worker helpers in `ipc.dart` so `Isolate.run` does not capture `_PipeConnection`, and updated Windows setup/uninstaller scripts to stop running tray instances in `{app}` cleanly without affecting portable copies.
- **Upstream Baseline**: Ported upstream's final Flutter fixes through `4510911b` and skipped the Go/`mygo` stack rewrite (`654e7a56..df823c20`), keeping Flutter Enhanced Edition.

## [3.1.4] - 2026-12-08

### Features & Enhancements

- **Plugin Install Grouping**: Local folder and .zip installs are grouped settings-style rows in the install dialog (upstream `a242b7b4`), with `file_selector_platform_interface` test support.
- **Stream-Only Lyrics Loading**: Plugins without `Op.lyrics` no longer flash the no-lyrics view while online lyrics load.
- **Duet Spatial Alignment**: Multi-singer lines stage left/center/right (`oppositeTurn` and related agents) with matching sweep scale anchors; solo tracks are unchanged.
- **Inline Romanization & Lyric Mode**: Optional romanization renders between the main line and its translation, with persisted `lyricMode` / `showRomanization` controls in the lyrics dialog across all 17 locales; inactive-row romanization and translation stack at matching scales.
- **Breathing-Dots Countdown**: Prelude and interlude gaps show a breathing-dots countdown computed by `lyricInterludeState`, without shifting lyric rows.

## [3.1.3] - 2026-12-06

### Features & Enhancements

- **Queued-Lyrics Prefetch Fallback**: Load online lyrics when a prefetched queue source has none (`533496b6`).
- **Wave 21**: Linux close-to-tray signal order, mouse drag/double-click text selection, scene-aware plugin image variants, plain-text selectable diagnostics log, removal of unimplemented protocol fields, resilient UI-host dialog test polling.

## [3.1.2] - 2026-12-04

### Features & Enhancements

- **Wave 20 Synced-Lyrics Fixes**: Per-track synced-lyrics state isolation, offset-aware line seek, and untimed/duplicate-cue guards, plus a `_sync()` dispose race fix.
- **Karaoke Word-Sync Overhaul**: 60 Hz `LyricsWallClock` drift/backward hysteresis, GPU per-visual-line word sweep with a 500 ms exit fade, joined/RTL line handling, KPoe `LyricsPlus` + `Unison` providers, diacritic/language matching, and a word-sync cache TTL.

## [3.1.1] - 2026-12-04

### Features & Enhancements

- **Linux MPRIS & Desktop Integration**: Fixed a node-info unref leak in the MPRIS D-Bus media session and claimed the `YesPlayMusic` bus name; added a native Linux status-notifier tray.
- **App-Data Isolation**: Debug and profile builds now use a separate `YesPlayMusic-dev` app-data directory so they no longer collide with the release install.
- **Windows Single Instance**: Added single-instance handling on Windows so a second launch focuses the existing window instead of starting a duplicate process.
- **Search & Queue Fixes**: Fixed search hover-highlight clipping and added skip-unavailable-tracks handling plus library queue filtering.
- **Artist & Layout Performance**: Switched the artist cloud view to a lazy list and cached year tick/spine layout geometry.
- **Plugin & Test Stability**: Stabilized the plugin UI host isolate startup, and added UI-driven E2E integration tests with a CI job.

## [3.1.0] - 2026-12-03

### Features & Enhancements

- **Plugin Toast & Dialog Host API**: Added a host toast/dialog API so plugins can surface notifications and modal prompts, alongside a read-only player bridge, plugin diagnostics with call tracing, local plugin sync with atomic replace and `.zip` install, and scoped cache invalidation.
- **Web Sign-In on Windows & Linux**: Added plugin `host.webSignIn` support on Windows and Linux (with restored edit shortcuts in the sign-in flow), plus a Linux MPRIS D-Bus media session and a macOS Dock icon that renders the playing cover masked to the app silhouette.
- **Expanded Localization**: Added 8 new app locales (id, it, nl, pl, pt, th, tr, vi) for 17 total, with the `settingsDockArt` key synced across all catalogs.
- **macOS xcode-27 Dual-Arch Builds**: Added arm64 and x64 macOS builds on xcode-27 with an SDK gate.
- **Wave 15-17 Items**: Song-list A-Z/Z-A sorting, playlist management actions with drag reorder, card context menus with safe submenu triangles, search suggestions, cross-navigation scroll-position restoration, Now Playing lyrics virtualization and repaint isolation, queue lookahead prefetch, shelf/row geometry caching, lazy single-category search, and bounded cover-color preload concurrency.

## [3.0.6] - 2026-11-29

### Features & Enhancements

- **Live Capsule Spectrum & Frame Clock**: Added native CoreAudio/WASAPI audio tap + shared C DSP analyzer (`native/audio_tap.c`, `native/spectrum.{h,c}`), macOS menu bar `Spectrum.swift`, shared 60 Hz `FrameClock` pausing automatically when hidden, repaint boundary isolation in shell/mini-player, and smooth playing-bar animations.
- **Customizable Keyboard & Global Shortcuts**: Added customizable in-app and global shortcuts (`ShortcutsTab` in Settings) with conflict resolution popover, hotkey capture, and native handlers across Windows (`WM_HOTKEY`), macOS (`Carbon.HIToolbox`), and Linux (`yesplaymusic/hotkeys` channel).
- **Persistent Local Library Index**: Persisted local library metadata in `local_index.json` for instant startup hydration with incremental scan validation (modified timestamp + file size) and `rescan_local_library` MCP force-full trigger.
- **Unified Cross-Platform Window Placement**: Shared pure-C window placement engine (`native/window_placement.h`) across Linux, Windows, and macOS persisting `window.json` (debounced 500 ms), ignoring maximized/fullscreen/minimized/tiled states, and recovering cleanly onto the primary monitor on display changes while keeping Linux short-display height limits.
- **Dynamic Scroll Edge Fades & Visual Polish**: Applied smooth dynamic `ScrollEdgeFade` fades across 14+ views, aligned the library year scrubber indicator to the top tick, centered hero & artist bubble layout, prevented plugin startup source flashes, and cached cover-art color extraction (`CoverColors`) with startup image eviction guard.
- **Default Library Tab, Plugin Playlist Saving & Search Tabs**: Added default library tab preference (`Settings → General`), playlist saving support for plugin sources, dynamic capability-filtered search tabs, and persisted 3-state `RepeatMode` (`off` / `all` / `one`) across `player.json` and MCP tools.
- **Taskbar Controls & Track Notifications**: Added Windows taskbar thumbnail toolbar media buttons + AppUserModelID (`0xTangerine.YesPlayMusic`) identity registration, plus cross-platform debounced track-change notifications with downscaled artwork on Linux (D-Bus), macOS (`UserNotifications`), and Windows.
- **Plain Lyrics & Stability Hardening**: Retained track header and lyrics control dialog access when displaying plain lyrics with forced synced-race reset on switch; hardened playback restart generation tokens, UTF-16 sidecar `.lrc` decoding, localized count formatting, and MCP artwork data URIs.

## [3.0.5] - 2026-11-26

### Features & Enhancements

- **Playback & Lyrics Engine**: Added space-separated millisecond LRC timestamp parsing, stable `mergeSort` candidate ordering, intro lyric prelude dimming, mpv `sub-auto=no` subtitle suppression, and gapless duplicate queue cleanup.
- **Local Scanner & Metadata**: Added CBR MP3 LAME/Xing info duration parsing, uppercase `.LRC`/`.TXT` sidecar matching, split `TPE1`/`TPE2` album-artist inheritance, and multi-disc cover fallback.
- **Platform & UI**: Added Windows System Media Transport Controls (SMTC) with early `WM_CLOSE` hide-to-tray interception and downscaled artwork, album header avatar, mini-player clearance, shelf spines, and dual repository buttons in `Settings → About`.

## [3.0.4] - 2026-11-25

### Improvements & Fixes

- **Queue Relaunch Order**: Preserve the unshuffled queue order across relaunches and keep repeated entries as distinct queue items.
- **Playback Duration Fallback**: Fall back to the engine-reported duration when track metadata is missing and unify all seek paths through a single clamped seek.
- **Local Lyrics Rescan**: Refresh cached local lyrics after a library rescan and discard stale asynchronous lyric results.
- **Disc Subfolder Covers**: Inherit album artwork from the parent folder for tracks stored in disc subfolders such as `CD1` or `Disc 2`.
- **Enhanced LRC Parsing**: Keep prefix text before the first inline timestamp and match the nearest translation cue within 100 ms.
- **MCP Search Truncation**: Report `more: true` when search results are truncated to the result limit.
- **Equalizer Scroll Isolation**: Isolate equalizer slider wheel and trackpad gestures so adjusting a band does not scroll the settings page.
- **Library Year Rail**: Drive the song-list year indicator through a `ValueNotifier` so scrolling does not rebuild the list.
- **Playlist Card Refresh**: Refresh playlist cards when a playlist changes and exclude the current playlist from the Add to Playlist menu.

## [3.0.3] - 2026-11-25

### Improvements & Fixes

- **Artist Discography Virtualization**: Render album and EP cards on demand with `ListView.separated` on artist details pages, eliminating UI lag on artists with large discographies.
- **Media Keys Platform Safeguard**: Safely hide global media key configuration on platforms where the desktop environment does not support global shortcut interception.
- **LRC Parser Robustness**: Correctly parse and apply `[offset:+/-ms]` time-shift tags anywhere in LRC lyric files, with overflow-safe numeric handling.
- **Library Albumless Songs Display**: Properly count and display local tracks that lack album metadata in library views.
- **Local Search Exact Match Count**: Report accurate total match count across filtered local tracks and paginated results.
- **Empty Search States**: Display dedicated empty-state illustrations and messages when search categories have no results.
- **Accent Color Persistence**: Reliably preserve custom accent swatch selections across application restarts.
- **macOS Build & Architecture Fixes**: Resolved Xcode `arm64e` framework resolution and automated ephemeral config generation.
- **Windows Title Bar**: Native window caption buttons and unified dark styling on Windows 10/11.


## [3.0.1] - 2026-11-24

### Fixes & Enhancements

- **Linux Crash Fix**: Resolved SIGSEGV startup crash on Linux distributions caused by symbol collision between system LuaJIT and Flutter's bundled LLVM unwinder by linking `libgcc_s.so.1` ahead of the Flutter engine. ([#2532](https://github.com/qier222/YesPlayMusic/issues/2532))
- **Linux Window Geometry Persistence**: Restored and persisted window size, coordinates, and maximized state across launches (`~/.config/yesplaymusic/window_state.json`), with unmaximized dimension guard and 500ms write debouncing. ([#2526](https://github.com/qier222/YesPlayMusic/issues/2526))
- **Album Shelf Virtualization & Edge Safety**: Virtualized large album shelf rendering with sliding layout window (`[pos - 16 .. pos + 16]`); eliminated division-by-zero (0/0 = NaN) crash on boundary scroll. ([#2531](https://github.com/qier222/YesPlayMusic/issues/2531))
- **Single-Track Repeat Mode**: Added 3-state `RepeatMode` (`off` / `all` / `one`) cycling through Repeat All, Repeat One, and Repeat Off, with queue looping, UI dot badges, and 8-language localization with full ARB catalog synchronization. ([#2534](https://github.com/qier222/YesPlayMusic/issues/2534))
- **Multi-Source Lyrics Engine**:
  - Integrated 6-provider lyrics race engine (Apple Music, Lrc.Red, BetterLyrics, Kugou KRC, LRCLIB, Musixmatch) with word-sync race and 4-second head-start.
  - Added Now Playing lyrics source badge and control dialog (source switching, persistent `±0.25s` offset adjustments, manual query search, local `.lrc` file export).
  - Added smooth scroll plain-text lyrics fallback.
- **Packaging**: Added official standalone `.AppImage` build target and script for Linux.

## [3.0.0] - 2026-11-24

Initial release of YesPlayMusic rewritten in Flutter.

- Multi-platform support: macOS (Apple Silicon), Windows, and Linux.
- Local music: scan music folders, parse tags, embedded covers, and lyrics.
- Plugins: online music services provided by third-party plugins running in an isolated QuickJS sandbox with explicit permission declarations. See [Plugin Guide](docs/plugins.md).
- Plugin manager: 1-click installation for official plugins (Jellyfin, Emby, Plex, Subsonic), support for GitHub repository, Release, or .zip links, and local folder installation.
- Automatic plugin recovery: automatically restarts crashed plugins once and reports failure diagnostics in Settings.
- Dynamic navigation: Home, Explore, Search, Album, Artist, Playlist, and Comments dynamically served by the active music source.
- User profile: account details, play history charts, top artists, and user playlists (when supported by plugin).
- Library: Songs, Albums (record shelf), Playlists, Artists (bubbles), and 3D Coverflow browsing.
- Now Playing: synchronized lyrics and translations, play queue, and similar tracks.
- Smart prefetching: preloads audio URLs and lyrics for next track; offline audio caching for streamed tracks.
- Multi-language UI: Simplified Chinese, Traditional Chinese, English, Japanese, Korean, German, French, Spanish, Russian.
- System integration: macOS Control Center Now Playing, lock screen metadata, media key support, system proxy detection.
- Keyboard shortcuts: global navigation and player controls with input focus suppression.
- Accessibility: screen reader semantics for buttons, sliders, switches, and selection states.
- Auto-updates: macOS and Windows automatic update checks and installation; Linux update prompts in Settings.
- AI Assistant (MCP): built-in Model Context Protocol server enabling AI agents (Claude, Cursor) to search, control playback, and manage queues.
- Local logging: diagnostic logs written to local storage, accessible in Settings → About.
- Anonymous analytics: opt-out usage statistics in Settings → About.

[Unreleased]: https://github.com/codebyvianca/YesPlayMusic/compare/v4.0.0...HEAD
[4.0.0]: https://github.com/codebyvianca/YesPlayMusic/compare/v3.1.5...v4.0.0
[3.1.5]: https://github.com/codebyvianca/YesPlayMusic/compare/v3.1.4...v3.1.5
[3.1.4]: https://github.com/codebyvianca/YesPlayMusic/compare/v3.1.3...v3.1.4
[3.1.3]: https://github.com/codebyvianca/YesPlayMusic/compare/v3.1.2...v3.1.3
[3.0.6]: https://github.com/codebyvianca/YesPlayMusic/compare/v3.0.5...v3.0.6
[3.0.5]: https://github.com/codebyvianca/YesPlayMusic/compare/v3.0.4...v3.0.5
[3.0.4]: https://github.com/codebyvianca/YesPlayMusic/compare/v3.0.3...v3.0.4
[3.0.1]: https://github.com/codebyvianca/YesPlayMusic/compare/v3.0.0...v3.0.1
[3.0.0]: https://github.com/codebyvianca/YesPlayMusic/releases/tag/v3.0.0
