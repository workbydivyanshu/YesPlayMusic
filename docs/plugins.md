# Plugin Development Guide

YesPlayMusic does not include built-in online music services. Beyond local audio playback, all music sources are provided by plugins. A plugin is a directory containing a `plugin.json` manifest and an ES module JavaScript bundle. The application executes plugins within an embedded QuickJS engine; the app dynamically surfaces features based on the functions exported by the plugin.

The plugin protocol adopts the MyGo Music specification, allowing existing MyGo plugins to be ported with minimal changes.

> **Security Notice**: Plugins can access declared network hosts, read and write their own data directories, and, when explicitly granted by the user, launch local binaries. Only install plugins from trusted sources. For details, see [SECURITY.md](../SECURITY.md).

---

## Table of Contents

- [Quick Start](#quick-start)
- [Plugin Directories](#plugin-directories)
- [Installing Plugins](#installing-plugins)
- [plugin.json](#pluginjson)
- [Runtime Environment](#runtime-environment)
- [Host API](#host-api)
- [Exported Functions](#exported-functions)
- [Data Structures](#data-structures)
  - [Image sizes](#image-sizes)
- [Error Handling](#error-handling)
- [Caching](#caching)
- [Resource Limits](#resource-limits)
- [Debugging](#debugging)

---

## Quick Start

Create a directory named `hello` with two files:

`plugin.json`
```json
{
  "id": "hello",
  "name": "Hello",
  "version": "0.1.0",
  "minAppVersion": "3.0.0",
  "main": "index.js",
  "permissions": { "network": ["example.com"] }
}
```

`index.js`
```js
const tracks = [
  {
    id: "1",
    name: "Hello World",
    artists: [{ id: "a1", name: "Example Artist" }],
    album: { id: "al1", name: "Example Album", imageUrl: "https://example.com/cover.jpg" },
    duration: 180000,
  },
];

export async function search({ query }) {
  return { tracks: tracks.filter((t) => t.name.toLowerCase().includes(query.toLowerCase())) };
}

export async function stream({ id }) {
  return { url: `https://example.com/audio/${id}.mp3`, type: "mp3" };
}
```

Place the folder into the plugins directory (Settings → Plugins → **Open Plugins Directory**). Click **Reload**, select the plugin under Settings → Plugins → **Music Source** (or click the avatar in the lower left corner), and you can search for and play the track.

---

## Plugin Directories

| Operating System | Plugins Directory | Plugin Data Directory |
| --- | --- | --- |
| macOS | `~/Library/Application Support/YesPlayMusic/plugins/<id>/` | `~/Library/Application Support/YesPlayMusic/plugin-data/<id>/` |
| Windows | `%APPDATA%\YesPlayMusic\plugins\<id>\` | `%APPDATA%\YesPlayMusic\plugin-data\<id>\` |
| Linux | `$XDG_DATA_HOME/YesPlayMusic/plugins/<id>/` (default `~/.local/share/...`) | `$XDG_DATA_HOME/YesPlayMusic/plugin-data/<id>/` |

During development, you can symlink your workspace into the plugins directory. Directories starting with `.` are ignored.

---

## Installing Plugins

Navigate to Settings → Plugins → **Install Plugin**, and paste one of the following URL formats:

| URL Format | Resolution |
| --- | --- |
| `github.com/owner/repo` or `owner/repo` | Latest Release `.zip` asset; if none, release source tarball; if no release, default branch code |
| `github.com/owner/repo/releases/tag/v1.2.0` | Exact release package |
| `github.com/owner/repo/tree/branch/subpath` | Exact subdirectory under specified branch/tag/commit |
| `github.com/owner/repo/blob/branch/.../plugin.json` | Directory containing the specified `plugin.json` |
| URLs ending in `.zip` | Downloaded, extracted, and resolved to the top-level directory containing `plugin.json` |
| URLs ending in `plugin.json` | Downloads the manifest, the `main` module, and relative imports |

You can also click **Install from local folder...** to select any directory containing a `plugin.json`.

Before installation, the application displays the requested permissions and discovered capabilities (parsed statically from `export` declarations without executing plugin code). If `minAppVersion` exceeds the current application version, installation is blocked. Re-installing an existing ID replaces the code while preserving `plugin-data/<id>/` storage and settings.

Plugin data directory contents:
- `storage.json`: Key-value store written by `host.storage`.
- `settings.json`: User configurations saved from the plugin settings dialog.

---

## plugin.json

```json
{
  "id": "example",
  "name": "Example",
  "version": "1.0.0",
  "description": "An example plugin.",
  "author": "Example",
  "icon": "icon.png",
  "minAppVersion": "3.0.0",
  "main": "index.js",
  "playback": "stream",
  "permissions": {
    "network": ["api.example.com", "*.example-cdn.net", "{setting:server}"],
    "process": ["yt-dlp"]
  },
  "settings": [
    { "key": "server", "label": "Server URL", "help": "e.g. http://127.0.0.1:4533" },
    { "key": "token", "label": "Token", "type": "password", "link": "https://example.com/token" },
    { "key": "hq", "label": "High Quality", "type": "boolean" },
    {
      "key": "quality",
      "label": "Quality",
      "type": "select",
      "options": [
        { "value": "", "label": "Follow Player" },
        { "value": "lossless", "label": "Lossless" }
      ]
    }
  ]
}
```

| Field | Required | Description |
| --- | --- | --- |
| `id` | Yes | Lowercase letters, numbers, and `._-`, max 64 chars. `local` is reserved. |
| `name` | Yes | Display name shown in UI. |
| `version` | No | Semantic version string. |
| `description` | No | Short description shown in cards and install modals. |
| `author` | No | Author string or `{ "name": "..." }`. |
| `icon` | No | Square image (`.png`, `.jpg`, `.webp`, 256×256 recommended). Defaults to initials. |
| `minAppVersion` | No | Minimum application version required (e.g. `3.0.0`). |
| `main` | No | Entry point module (defaults to `index.js`). |
| `playback` | No | `stream` (default, audio played by app) or `remote` (remote playback control). |
| `permissions.network` | No | Allowed network hosts for `fetch`. |
| `permissions.process` | No | Allowed host executable names/paths for `host.spawn`. `true` equals `["*"]`. |
| `permissions.ipc` | No | Local channels `host.ipc.connect` may access (e.g., `"discord-ipc-*"`). |
| `permissions.player` | No | Player access. Supported values are `"state"` (current track, play/pause, and position), `"lyrics"` (current lyrics and the `lyricsChanged` event), and `"control"` (play/pause the current track via `host.player.play()` / `host.player.pause()`; additionally requires the user's per-plugin grant in plugin settings, off by default). Unknown values make the manifest invalid. |
| `settings` | No | Configurable parameters shown in plugin settings modal. Values are stored as strings. Supported types: `text` (default), `password`, `boolean`, `select`. |
| `searchKinds` | No | Search categories the plugin supports: any of `tracks`, `albums`, `artists`, `playlists`. When omitted, they are inferred from the exported functions (`tracks` always; `album` / `artist` / `playlist` add the matching category). Unsupported categories hide their tab on the search page. |

### Network Permissions

| Syntax | Match Behavior |
| --- | --- |
| `api.example.com` | Matches exact host |
| `*.example.com` | Matches subdomains (excludes root `example.com`) |
| `{setting:server}` | Dynamically matches host from the `server` setting parameter |
| `*` | Matches any host (discouraged) |

HTTP redirects to undeclared hosts are blocked.

---

## Runtime Environment

- Plugins execute in [QuickJS-ng](https://github.com/quickjs-ng/quickjs) with ES2023 and ES module support.
- No Node.js runtime, DOM, or `std`/`os` modules. File system access and process creation are sandboxed.
- Each plugin runs on an isolated background worker thread.

### Available Globals

| Global | Description |
| --- | --- |
| `fetch`, `Headers`, `Response` | Standard Fetch API. `Response` supports `.text()`, `.json()`, `.bytes()`, `.arrayBuffer()`. Requests inherit system proxy settings. Cross-origin redirects strip sensitive headers (`Authorization`, `Cookie`). |
| `URL`, `URLSearchParams` | Standard URL utilities. |
| `TextEncoder`, `TextDecoder` | UTF-8 encoding and decoding. |
| `AbortController`, `AbortSignal` | Includes `AbortSignal.timeout(ms)`. |
| `setTimeout`, `setInterval`, `clearTimeout`, `clearInterval` | Standard timers. |
| `console.log/info/warn/error/debug` | Outputs formatted messages to application stdout with `[plugin <id>]` prefix. |
| `atob`, `btoa` | Base64 utilities. |
| `host` | Application capability bridge. |

---

## Host API

| Method / Property | Description |
| --- | --- |
| `host.platform` | Operating system: `'darwin'`, `'windows'`, or `'linux'`. |
| `host.arch` | CPU architecture: `'arm64'`, `'amd64'`, etc. |
| `host.dir` | Absolute path to plugin directory. |
| `host.dataDir` | Absolute path to plugin persistent data directory. |
| `host.storage.get(key)` / `.set(key, val)` / `.remove(key)` | Synchronous JSON storage stored in `storage.json`. |
| `host.cache.invalidate(paths?)` | Invalidates this plugin's cached data (never another source's): no argument for everything, a string or an array of strings for specific logical paths. See [Caching](#caching). |
| `host.setting(key)` | Reads current setting value as configured by user. |
| `host.language()` | Current application locale (e.g. `'en'`, `'zh-CN'`, `'ja'`). |
| `host.t(text)` | Localizes string using `locales/<lang>.json` in plugin directory with fallback prefix matching. |
| `host.openURL(url)` | Opens HTTP/HTTPS URL in default web browser. |
| `host.crypto.md5(text)` | Computes MD5 hash as hex string. |
| `host.crypto.aesEcbEncrypt(key, text)` | AES-128-ECB + PKCS7 encryption, returns hex string. |
| `host.signInPrompt({ qr, text })` | Displays QR code or instructions inside app login dialog. |
| `host.webSignIn({ url, cookiesOf, until, userAgent })` | Opens the sign-in page in a separate browser window and returns `{ cookie }` once every cookie in `until` is present. `cookiesOf` must be allowed by `permissions.network`. Throws if the user closes the window. Supported on macOS, Windows and Linux. Windows needs an up-to-date WebView2 Runtime (the app does not install it); Linux uses a separate helper process linked to WebKitGTK 4.1 (`libwebkit2gtk-4.1-0` at runtime) and the app still runs without it. Every sign-in uses isolated, non-persistent browsing state. Provide a QR-code or manual cookie fallback when the runtime is missing. |
| `host.spawn(command, args)` | Launches allowed local executable. |
| `host.player.current()` | Read-only current playback snapshot; see below. Requires `permissions.player` to contain `"state"`. |
| `host.player.lyrics()` | Read-only current lyrics snapshot; see below. Requires `permissions.player` to contain `"lyrics"`. |
| `host.player.play()` / `host.player.pause()` | Resume or pause the current track (not toggles). Requires `permissions.player` to contain `"control"` **and** the user's per-plugin grant; see below. |
| `host.ui.toast(text)` | Shows a short toast attributed to the plugin. Fire-and-forget; no permission required. |
| `host.ui.dialog(options)` | Shows a confirmation dialog attributed to the plugin and returns `Promise<boolean>`. No permission required. |

### host.ui.toast(text) and host.ui.dialog(options)

These two small UI affordances are available to every installed plugin. They do not require any entry in `permissions`; there is no `permissions.ui` capability.

```js
host.ui.toast("Playlist synchronized");

const ok = await host.ui.dialog({
  title: "Replace local playlist?",
  message: "The server version has 12 newer tracks.",
  confirmText: "Replace",
  cancelText: "Keep mine",
  danger: true,
});
if (ok) {
  // The user explicitly chose the confirm button or pressed Enter.
}
```

`toast(text)` is synchronous and fire-and-forget: valid text is dispatched to the host without waiting for the toast to be displayed or to disappear. Toast calls are not rate-limited; when calls arrive close together, a newer toast may replace the visible one, like the app's own toasts. The app presents the toast as `Plugin name · text`, using the plugin's display name.

`dialog(options)` returns a Promise. It resolves `true` only when the user explicitly confirms (the confirm button or Enter). It resolves `false` for the cancel button, Escape, clicking the backdrop, and when the plugin is disabled, reloaded or uninstalled while its dialog is active or queued. Every accepted request settles exactly once. Once plugin shutdown starts, no further dialog requests are accepted; calls that have not already been accepted reject with `ui.dialog: plugin is closing` instead of appearing or entering the queue.

`options` has this shape:

| Field | Type | Limit | Description |
| --- | --- | --- | --- |
| `title` | string, required | 80 characters | Dialog title. Missing, empty or non-string values throw. |
| `message` | string, optional | 1000 characters | Additional body text. Rendered as plain text, not HTML or Markdown. |
| `confirmText` | string, optional | 24 characters | Confirm button label; the app's localized Confirm label is used when omitted. |
| `cancelText` | string, optional | 24 characters | Cancel button label; the app's localized Cancel label is used when omitted. |
| `danger` | boolean, optional | | Uses dangerous-action styling when `true`; defaults to `false`. |

Invalid types, a missing title and over-limit strings throw; input is never silently truncated. Dialogs have no input fields, at most the two buttons above, and no plugin-supplied colors or icons. Every dialog carries a fixed app-rendered label saying which plugin it comes from.

Dialogs are serialized. At most one plugin dialog is visible at a time, each plugin can have at most two queued dialogs in addition to its active one, and at most five dialogs can be queued globally. Calls beyond those limits throw instead of being queued.

### Process Execution (`host.spawn`)

Requires:
1. `command` matched in `permissions.process`.
2. User explicitly enabled **Allow running local programs** in plugin options.

Returns process handle:
- `pid`: Process ID.
- `write(text)` / `closeStdin()`: Standard input control.
- `readLine()`: Reads a line from stdout (returns Promise resolving to string or `null`).
- `wait()`: Awaits process exit (returns exit code).
- `errorOutput()`: Captured stderr output.
- `kill()`: Terminates process.

### `host.player.current()` and `host.player.lyrics()`

These two read-only snapshot APIs are for bridge plugins that forward state to another local app; they do **not** provide desktop windows, overlay UI, arbitrary plugin UI, or general playback control (there is no `playPause`, `next`, or `seek` host API; `play()` / `pause()` below are the only playback actions, and only with the `"control"` permission plus the user's grant).

`host.player.current()` requires `"state"` in `permissions.player` and returns a Promise like:

```js
{
  track: {
    source: "netease",
    id: "123",
    name: "Song",
    artists: [{ id: "a", name: "Artist" }],
    album: { id: "al", name: "Album", imageUrl: "https://example.com/cover.jpg" },
    duration: 213000,
    url: "https://example.com/track/123"
  },
  playing: true,
  position: 62340,
  duration: 213000,
  updatedAt: 1795952400000
}
```

`track` is the public `Track` JSON shape, or `null` when nothing is playing. `position` and `duration` are integer milliseconds (`duration` is omitted when unknown). `updatedAt` is the Unix epoch time in milliseconds when the snapshot was assembled. There is no high-frequency position stream; while `playing` is true, an external app can estimate the current position as `position + (now - updatedAt)`.

`host.player.lyrics()` requires `"lyrics"` in `permissions.player` and returns a Promise like:

```js
{
  track: { /* same public Track shape, or null */ },
  loading: false,
  lyrics: {
    lrc: "[00:12.00]Line 1\n[00:15.50]Line 2",
    translation: "[00:12.00]Translation",
    lines: [
      {
        start: 12000,
        end: 15500,
        text: "Line 1",
        translation: "Translation",
        words: [{ start: 12000, end: 12400, text: "Line" }]
      }
    ]
  }
}
```

`track` is `null` when nothing is playing; `lyrics` is `null` when nothing is playing, lyrics loading failed, or the track has no lyrics. `loading` is `true` only while the host is still fetching the current track's lyrics; the API does not wait for that fetch. Payloads contain only public track and lyric data — never queue contents, settings, cookies, credentials, plugin storage, or internal objects. When the current lyrics are untimed plain text, the `lyrics` object carries `untimed: true` and its lines have no meaningful timestamps.

### `host.player.play()` and `host.player.pause()`

Both require `"control"` in `permissions.player` and return `Promise<void>`. They additionally require the user to turn on the per-plugin **Allow play and pause** switch in the plugin's settings (off by default, persisted per plugin). Revoking the switch, uninstalling the plugin, or the plugin stopping takes effect immediately, including for requests already in flight. Neither call toggles: `play()` resumes only when paused, `pause()` pauses only when playing, and both are no-ops when the queue is empty. They reject when the permission or grant is missing, revoked, or the plugin has stopped. The grant survives an update only when the update comes from the same recorded install origin (or local folder) and the new manifest still declares `"control"`; a fresh or different-origin install, a manifest that drops `"control"`, and uninstall all clear it.

A bridge plugin can forward newline-delimited JSON over an allowed local IPC channel (`permissions.ipc`):

```json
{
  "permissions": {
    "player": ["state", "lyrics"],
    "ipc": ["example-lyrics"]
  }
}
```

```js
const encoder = new TextEncoder();
let conn;

async function send(type, payload) {
  try {
    conn ??= await host.ipc.connect("example-lyrics");
    await conn.write(encoder.encode(JSON.stringify({ type, ...payload }) + "\n"));
  } catch (e) {
    try { conn?.close(); } catch {}
    conn = null;
  }
}

setTimeout(async () => send("lyrics", await host.player.lyrics()), 0);

export async function lyricsChanged(snapshot) {
  await send("lyrics", snapshot);
}

export async function playback() {
  await send("state", await host.player.current());
}
```

---

## Exported Functions

Plugins export functions via standard ES module `export`. Functions receive a parameters object and may be `async`.

### Authentication & Profile
- `account()`: Returns `Account | null`. Called on app launch and plugin activation.
- `signIn()`: Handles interactive login (up to 10 min timeout for QR/web flows).
- `signOut()`: Clears credentials and active session.
- `profile()`: Returns `Profile` model for profile view.

### Discovery & Search
- `home()`: Returns `Browse` structure for Home view.
- `browse({ page })`: Returns `Browse` structure for custom sections or explore pages.
- `search({ query, kind, offset })`: Returns `SearchResult`. `kind` can be `tracks`, `albums`, `artists`, `playlists`, `shows`.
- `suggest({ query })`: Returns string array for search query autocomplete.
- `hotSearches()`: Returns trending search keywords.

### Library & Collection
- `library({ kind, offset })`: Comprehensive catalog for self-hosted libraries.
- `liked({ offset })`: Liked tracks page.
- `isLiked({ ids })`: Map or array of liked boolean states.
- `like({ id, on })`: Toggle track like status.
- `savedAlbums({ offset })`: Saved album collection.
- `saveAlbum({ id, on })`: Toggle album save status.
- `followArtist({ id, on })`: Toggle artist follow status.
- `followedArtists({ offset, limit })`: The artists the user follows, as `Artist[]` (`more` when non-empty) or `{ artists, more }`, a page at a time. When exported, the Library Artists tab lists only these artists. Plugins without `followedArtists` keep the previous behavior (the app derives the tab from `library({ kind: "artists" })` and your songs/albums), so nothing breaks for older plugins.
- `renamePlaylist({ id, name })`: Rename a user-owned playlist.
- `deletePlaylist({ id })`: Delete a user-owned playlist.
- `movePlaylistTrack({ id, from, to })`: Move a playlist track from index `from` to its final zero-based index `to` after removing the item at `from`.
- `recent()`: Returns recently played tracks.
- `played({ id })`: Scrobble / play count notification.

### Playback & Metadata
- `stream({ id, quality })`: Returns `AudioStream` containing audio playback URL and HTTP headers.
- `lyrics({ id })`: Returns synchronized LRC or syllable-timed `Lyrics`.
- `lookupLyrics({ title, artists, album, duration })`: Standalone lyrics-provider lookup by metadata only; the app never sends a track id, file path, or URL. Returns `null` for a miss, or `{ format, text, translation? }`, `{ lrc, translation? }`, or `{ lines }`. Formats: `text`/`plain` (untimed), `lrc`/`elrc`, `yrc`, `qrc`, and a bounded `ttml` media-time subset. Results are bounded before parsing (256 KiB serialized, 2048 lines, 1024 words per line; oversized or malformed results are misses). The user selects one provider in Settings → Lyrics → Lyrics source (default: original lyrics, never auto-selected). For non-local tracks the selected provider is asked first; for local files the sidecar/tag lyrics win first. On a miss or error the app falls back to the track source's `lyrics`, then to its built-in multi-provider engine. Provider lookups never run during queue prefetch or indexing, and results stay in memory only.
- `similar({ id })`: Returns related recommendations for Now Playing page.
- `station({ id, seed })`: Fetches subsequent batch of tracks for radio station.
- `dislike({ id, station })`: Marks track as disliked.

### Playback Events (All Sources)
- `nowPlaying({ track })`: Called when a track starts playing regardless of source.
- `scrobble({ track, startedAt, played })`: Called once half the track or four minutes has actually played (tracks under 30s excluded).
- `playEnded({ track, startedAt, played })`: Called once when a play finishes, is skipped, or stops; `played` is the final listened time in milliseconds for that play, even below the scrobble threshold. Available since 3.2.0.
- `playback({ track, playing, position })`: Debounced playback state updates (`track` is `null` when stopped). Does not require `permissions.player`.
- `lyricsChanged(snapshot)`: Called once per lyrics load settlement or track/clear change with the same `{ track, loading, lyrics }` shape as `host.player.lyrics()`. Requires exporting `lyricsChanged` and `"lyrics"` in `permissions.player`.

Use `playEnded` instead of `scrobble` if your service records time listened. Pausing and seeking do not end a play, repeating a track starts a new one, and temporary stream recovery (re-resolving an interrupted or expired stream) does not end it either. Do not submit both callbacks as two listens.

---

## Data Structures

```ts
type Images = { small?: string; medium?: string; large?: string };  // See Image sizes below

type Artist = { id: string; name: string; imageUrl?: string; images?: Images; following?: boolean };

type Album = {
  id: string; name: string; imageUrl?: string; images?: Images; artists?: Artist[];
  released?: string;
  kind?: "album" | "single" | "ep" | "compilation";
  trackCount?: number; saved?: boolean;
  added?: string;
  copyright?: string;
};

type Track = {
  id: string; name: string; artists?: Artist[]; album?: Album;
  duration?: number;
  url?: string;
  unavailable?: boolean;
  added?: string;
};

type Playlist = {
  id: string; name: string; imageUrl?: string; images?: Images; description?: string;
  owner?: string; subtitle?: string; trackCount?: number; plays?: number;
  mine?: boolean;
  saved?: boolean;
  fixed?: boolean;
  tracks?: Track[];
};

type Account = { id: string; name: string; imageUrl?: string; images?: Images };

type SearchResult = {
  tracks?: Track[]; albums?: Album[]; artists?: Artist[]; playlists?: Playlist[];
  more?: boolean; total?: number;
};

type TrackPage = { tracks: Track[]; more?: boolean };

type AudioStream = {
  url: string;
  type?: string;
  quality?: string; bitRate?: number; size?: number;
  headers?: Record<string, string>;
  expiresAt?: number; // Unix milliseconds deadline for opening the URL
};

`expiresAt` is optional. Only finite, positive, integer millisecond timestamps within the safe-integer range are accepted, and never for `file://` URLs; anything else is ignored. When the deadline has passed, the app asks your `stream` for a fresh URL once before opening or seeking, instead of failing playback. Completed local cache files carry no deadline and are unaffected.

type Lyrics = {
  untimed?: boolean;
  lrc?: string;
  translation?: string;
  lines?: {
    start: number;
    end?: number;
    text?: string;
    translation?: string;
    words?: { start: number; end: number; text: string }[];
  }[];
};

type Browse = {
  sections: Section[];
  tabs?: Choice[];
  filters?: Choice[][];
};

type Section = {
  title?: string; subtitle?: string;
  style?: "modes" | "shelf" | "songs" | "charts" | "grid";
  tracks?: Track[]; albums?: Album[]; artists?: Artist[]; playlists?: Playlist[];
  modes?: Mode[];
};
```

### Image sizes

`Artist`, `Album`, `Playlist`, `Account`, `Mode`, `Profile` and `Comment.user` can carry an optional `images` object next to `imageUrl`, so the app downloads a small image for a list row and a large one for Now Playing. Every field is optional, and plugins that only send `imageUrl` work as before.

| Tier | Recommended source size | Used when the image is drawn at |
| --- | --- | --- |
| `small` | 256 × 256 px | up to 256 device pixels wide |
| `medium` | 512 × 512 px | 257–512 device pixels wide |
| `large` | 1024 × 1024 px or larger | more than 512 device pixels wide |

The drawn width is in device pixels: the on-screen size × the display's pixel ratio × any zoom (a 44 pt list row on a 2× display is 88 px, so it uses `small`). The app picks the tier for that width; if it's missing, it uses the next larger tier, then `imageUrl`, then the largest smaller tier. A large view is never forced onto `small` while a larger image exists. When the app doesn't know the drawn width (system media controls, cover colors), it uses `imageUrl`.

Keep sending `imageUrl`: it's the full image, and it's what the app stores in queues and shows outside its own pages. If you leave it out, the largest tier you send takes its place. Each tier should be the same image at a different size; the app doesn't check that.

```js
album: {
  id: "al1", name: "Example Album",
  imageUrl: "https://example.com/cover.jpg",
  images: {
    small: "https://example.com/cover-256.jpg",
    medium: "https://example.com/cover-512.jpg",
    large: "https://example.com/cover-1024.jpg",
  },
}
```

`Choice.images` (the stacked covers on a group card) stays a plain list of URLs.

---

## Error Handling

Throw an Error object with an attached `code` property:

```js
const err = new Error("Please sign in first");
err.code = "signIn";
throw err;
```

| Error Code | Meaning | App Behavior |
| --- | --- | --- |
| `signIn` | Authentication required | Prompts user to log in |
| `setup` | Missing required configuration | Opens plugin settings dialog |
| `unavailable` | Track cannot be played | Shows notification and skips track |
| `unsupported` | Action not supported | Gracefully suppresses feature |

---

## Caching

The app caches plugin data and can show it on the next visit while refetching in the background. Home data stays fresh for 5 minutes, albums for 1 day, artists for 1 hour, playlists for 10 minutes, lyrics for much longer, and searches for 5 minutes (memory only). Liked songs, the user's own playlists, the library and profiles are refetched each time they open. Accounts have separate caches. Plugins don't need their own page-level caches.

### `host.cache.invalidate`

When remote data changes — a playlist edited on another device, a reorganized home page — a plugin can invalidate the app's cached copies instead of waiting for them to expire:

```js
host.cache.invalidate();                   // everything cached for this plugin
host.cache.invalidate("playlist/123");     // one playlist
host.cache.invalidate(["home", "browse"]); // several paths at once
```

- The argument is optional: no argument, a single string, or an array of strings (at most 32). Anything else throws a `TypeError`; an empty array does nothing.
- Invalidation is scoped to the calling plugin: it never touches local music or another plugin's cache, and it never deletes the plugin's own storage, settings, files or sign-in state.
- Matching spans all account and UI-language namespaces at once: invalidating `playlist/123` also drops copies stored for other accounts and other UI languages. Account separation itself is unchanged — new data is still fetched and stored per account.
- Paths are prefixes: `playlist` invalidates every playlist detail while `playlist/123` targets one (`playlist/1234` is not matched); `browse` invalidates every browse page, `browse/charts` just that one. Supported roots:

| Path | Covers |
| --- | --- |
| `home` | Home page (no subpaths) |
| `browse`, `browse/<page>` | Browse pages |
| `profile` | The plugin's own profile (no subpaths) |
| `hotSearches` | Hot searches (no subpaths) |
| `library`, `library/tracks`, `library/albums`, `library/artists`, `library/playlists` | The user's library; also drops the in-memory library snapshot so it is reloaded |
| `album/<id>`, `artist/<id>`, `playlist/<id>` | Detail pages; the bare roots work as prefixes (`artist` covers every artist) |
| `lyrics/<id>`, `similar/<id>` | Lyrics and similar tracks; the bare roots work as prefixes |
| `stream`, `stream/<trackId>` | Cached audio files: `stream/<trackId>` covers one track, `stream` all cached audio of the plugin. Also drops a matching preloaded stream and cancels matching downloads in progress |

- Invalid paths, unknown roots and subpaths of `home`/`profile`/`hotSearches` throw synchronously, so typos surface during development.
- The call is fire-and-forget: it returns once the host has accepted the invalidation, not after anything is refetched. Pages refetch when they are next shown, following the usual freshness rules — invalidating never triggers a stampede of requests for pages nobody is looking at.
- Bursts are coalesced and rate-limited: calls within 100 ms merge into one invalidation, at most one invalidation per second is applied per plugin (later calls are queued, not dropped), and more than 64 distinct pending paths collapse into a full invalidation of the plugin's cache.

---

## Resource Limits

| Scope | Quota |
| --- | --- |
| Invocation Timeout | 30s (60s for `stream`, 10 min for `signIn`) |
| Memory Quota | 128 MB |
| Connection Timeout | 15s (60s response read timeout) |
| Max Redirects | 10 |
| Max Response Body | 32 MB |
| Concurrent Timers | 1,000 |
| Concurrent Processes | 16 |

---

## Debugging

- Inspect plugin stdout/stderr in your terminal by launching YesPlayMusic directly:
  - **macOS**: `/Applications/YesPlayMusic.app/Contents/MacOS/YesPlayMusic`
  - **Windows**: Run `YesPlayMusic.exe` from PowerShell
- **Settings → Plugins → the plugin's menu → Diagnostics** shows a session-only log for that plugin. It records `console.*` output, lifecycle events (load, failure, automatic restart, stop reason), and host-to-plugin operation calls with the operation name, duration and success/failure. It reads as a plain-text log: each line carries the time, kind, level or event or operation, duration, ok/failed status and repeat count (`×N`), followed by the full message and, when available, the plugin stack. The text can be selected directly, and Copy copies the whole log.
- Diagnostics are bounded (at most 300 entries or 256 KiB per plugin, with consecutive duplicates collapsed), kept only in memory, cleared when the app exits, and never sent to analytics. Operation arguments and return values are never recorded, so sign-in data, cookies, tokens, track payloads and comments do not appear in call traces. Console output is plugin-controlled and may still contain sensitive values; keep them out of plugin logs.
  - **Linux**: Run `yesplaymusic` from shell
- Click **Reload** in Settings → Plugins to reload code changes instantly.
- Load-time errors (malformed manifest, syntax errors, missing requirements) are reported directly on the plugin card in Settings.
