# 插件开发指南

YesPlayMusic 本身不带任何在线音乐服务。除了本地音乐，所有音乐源都由插件提供：一个插件就是一个文件夹，里面有一份 `plugin.json` 和一个 JavaScript 模块。应用在内置的 QuickJS 引擎里运行插件，插件导出哪些函数，应用就显示哪些功能。

插件协议沿用 MyGo Music 的字段名，已有的 MyGo 插件改动很少就能移植。

> 安全提示：插件可以访问它声明的网站、读写自己的数据目录，经用户允许后还能启动本机程序。只安装你信任的插件。详见 [SECURITY.md](../SECURITY.md)。

## 目录

- [快速开始](#快速开始)
- [插件放在哪里](#插件放在哪里)
- [plugin.json](#pluginjson)
- [运行环境](#运行环境)
- [host API](#host-api)
- [导出的函数](#导出的函数)
- [数据结构](#数据结构)
  - [图片尺寸](#图片尺寸)
- [错误](#错误)
- [限制](#限制)
- [调试](#调试)

## 快速开始

新建一个文件夹 `hello`，放两个文件：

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

把文件夹放进插件目录（见下一节；设置 → 插件 →「打开插件目录」可以直接打开它），点「重新加载」，再在设置 → 插件 →「音乐来源」里选中它（或者点侧边栏左下角的头像切换），就能在搜索页搜到这首歌并播放。

## 插件放在哪里

| 系统 | 插件目录 | 插件数据 |
| --- | --- | --- |
| macOS | `~/Library/Application Support/YesPlayMusic/plugins/<id>/` | `~/Library/Application Support/YesPlayMusic/plugin-data/<id>/` |
| Windows | `%APPDATA%\YesPlayMusic\plugins\<id>\` | `%APPDATA%\YesPlayMusic\plugin-data\<id>\` |
| Linux | `$XDG_DATA_HOME/YesPlayMusic/plugins/<id>/`（默认 `~/.local/share/...`） | `$XDG_DATA_HOME/YesPlayMusic/plugin-data/<id>/` |

开发时可以把插件目录软链接过去。插件目录里以 `.` 开头的文件夹会被忽略。

## 安装插件

设置 → 插件 →「安装插件」，粘贴下面任意一种链接：

| 链接 | 装什么 |
| --- | --- |
| `github.com/作者/仓库`，或 `作者/仓库` | 最新 Release 里的 `.zip` 附件；没有附件就用 Release 的源码包；没有 Release 就用默认分支的代码 |
| `github.com/作者/仓库/releases/tag/v1.2.0` | 这个 Release |
| `github.com/作者/仓库/tree/分支/子目录` | 这个分支（或 tag、commit）下的这个目录 |
| `github.com/作者/仓库/blob/分支/.../plugin.json` | 这份 `plugin.json` 所在的目录 |
| 以 `.zip` 结尾的链接 | 下载解压，用里面最浅的那份 `plugin.json` |
| 以 `plugin.json` 结尾的链接 | 下载它和 `main` 指向的模块，以及模块里用相对路径 `import` 的文件 |

也可以点「从本地文件夹安装…」，选一个有 `plugin.json` 的文件夹，应用会把它复制进插件目录。

安装前应用会列出插件要的权限（`permissions`）和提供的能力。能力是从源码里的 `export` 语句读出来的，确认安装之前不会运行插件的任何代码。`minAppVersion` 比当前应用新时不能安装。已经装了同一个 id 的插件时，按钮变成「更新」，旧版本会被替换，设置和登录状态保留。

从 GitHub 仓库或 Release 装的插件会记下来源。每次打开插件设置页时，应用会查一次有没有更新的 Release（按 `version` 比较），有就在卡片上显示「更新」。指定了分支、子目录或其他链接安装的插件不检查更新。

插件卡片的 ⋯ 菜单里可以停用插件：停用的插件不运行，设置和数据都还在，卡片上点「启用」就能恢复。提供音乐库或搜索的插件才会出现在「音乐来源」里。卸载会删除插件目录和它的插件数据。

插件数据目录里有：

- `storage.json`：`host.storage` 存的东西。
- `settings.json`：用户在插件设置弹窗里填的设置。

## plugin.json

```json
{
  "id": "example",
  "name": "Example",
  "version": "1.0.0",
  "description": "一个示例插件。",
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
    { "key": "server", "label": "服务器地址", "help": "例如 http://127.0.0.1:4533" },
    { "key": "token", "label": "Token", "type": "password", "link": "https://example.com/token" },
    { "key": "hq", "label": "高音质", "type": "boolean" },
    {
      "key": "quality",
      "label": "音质",
      "type": "select",
      "options": [
        { "value": "", "label": "跟随播放器" },
        { "value": "lossless", "label": "无损" }
      ]
    }
  ]
}
```

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `id` | 是 | 小写字母、数字和 `. _ -`，最长 64 个字符。`local` 是保留的。不同插件的 id 不能重复。 |
| `name` | 是 | 显示给用户的名字。 |
| `version` | | 插件自己的版本。检查更新时拿它和 Release 的版本比较。 |
| `description` | | 一两句介绍，显示在插件卡片和安装弹窗里。 |
| `author` | | 作者，字符串或 `{ "name": "..." }`。 |
| `icon` | | 插件目录里的图标，`.png`、`.jpg` 或 `.webp`（不支持 SVG），建议 256×256 的正方形。显示在插件卡片和侧边栏头像上；不写就用名字首字母。 |
| `minAppVersion` | | 需要的最低应用版本，例如 `3.0.0`。应用版本更旧时插件不会加载，设置页会显示原因。 |
| `main` | | 入口模块，插件目录里的 `.js` 或 `.mjs` 文件，默认 `index.js`。 |
| `playback` | | `stream`（默认）：应用自己播放 `stream` 给的地址。`remote`：在别处播放，应用只做遥控（预留）。 |
| `permissions.network` | | `fetch` 能访问的主机，见下表。不写就不能联网。 |
| `permissions.process` | | `host.spawn` 能启动的程序，见 [host.spawn](#hostspawncommand-args)。`true` 等于 `["*"]`。 |
| `permissions.ipc` | | `host.ipc.connect` 能连接的本机通道，例如 `"discord-ipc-*"`。 |
| `permissions.player` | | 播放器访问权限，支持 `"state"`（当前歌曲、播放/暂停状态和进度）、`"lyrics"`（当前歌词与 `lyricsChanged` 事件）和 `"control"`（用 `host.player.play()` / `host.player.pause()` 播放/暂停当前歌曲；还需要在插件设置里得到用户逐插件授权，默认关闭）。未知值会使清单无效。 |
| `settings` | | 插件卡片上点「设置」打开的弹窗里显示的设置项。值始终是字符串（`boolean` 是 `"true"` / `""`）。`type` 可以是 `text`（默认）、`password`、`boolean`、`select`。`help` 是说明，`link` 是一个「去获取」链接。 |

`permissions.network` 的写法：

| 写法 | 匹配 |
| --- | --- |
| `api.example.com` | 只匹配这个主机 |
| `*.example.com` | 只匹配子域名（不含 `example.com` 本身） |
| `{setting:server}` | 设置项 `server` 里填的地址的主机，适合自建服务器 |
| `*` | 任意主机（请尽量不要用） |

重定向到列表外的主机会失败。

## 运行环境

- 插件跑在 [QuickJS-ng](https://github.com/quickjs-ng/quickjs) 里，支持 ES2023 和 ES 模块。入口模块可以 `import` 插件目录里的其他文件，不能读插件目录以外的文件。
- 没有 Node.js、DOM，也没有 `std` / `os` 模块，插件不能直接读写文件或启动进程。
- 每个插件跑在自己的线程里，互不影响；一个插件卡死或崩溃不会拖垮应用。

可用的全局对象：

| 名字 | 说明 |
| --- | --- |
| `fetch`、`Headers`、`Response` | 和浏览器的基本一致。`Response` 支持 `text()`、`json()`、`bytes()`、`arrayBuffer()`，不支持 `clone()` 和流式读取。`headers.getSetCookie()` 可以拿到所有 `Set-Cookie`。请求会走系统代理。跳转到别的域名（协议、主机或端口不同）时，`Authorization`、`Cookie` 和 `Proxy-Authorization` 请求头不会带过去。 |
| `URL`、`URLSearchParams` | |
| `TextEncoder`、`TextDecoder` | 只支持 UTF-8。 |
| `AbortController`、`AbortSignal` | 包括 `AbortSignal.timeout(ms)`，可以传给 `fetch`。 |
| `setTimeout`、`setInterval`、`clearTimeout`、`clearInterval` | |
| `console.log/info/warn/error/debug` | 见 [调试](#调试)。 |
| `atob`、`btoa` | |
| `host` | 应用提供的能力，见下一节。 |

## host API

| 名字 | 说明 |
| --- | --- |
| `host.platform` | `darwin`、`windows`、`linux`。 |
| `host.arch` | `arm64`、`amd64` 等。 |
| `host.dir` | 插件目录的绝对路径。 |
| `host.dataDir` | 插件数据目录的绝对路径。 |
| `host.storage.get(key)` / `.set(key, value)` / `.remove(key)` | 同步的键值存储，值是任意 JSON。存在 `storage.json`，适合放登录状态、缓存。 |
| `host.cache.invalidate(paths?)` | 让这个插件的缓存失效（不会碰其他源）：不传参数表示全部，也可以传一个字符串或字符串数组指定逻辑路径。见[缓存](#缓存)。 |
| `host.setting(key)` | 读用户在设置页填的值（字符串，没填是 `""`）。用户改设置后马上生效，不用重新加载。 |
| `host.language()` | 应用的界面语言，例如 `zh-CN`、`zh-TW`、`en`、`ja`。 |
| `host.t(text)` | 用插件目录里 `locales/<语言>.json` 翻译一句话（支持按前缀回退，例如 `zh-CN` → `zh`、`zh-TW` → `zh-Hant`、`en` → `en-US`），没有翻译时原样返回。同一份翻译表也会用于翻译 `plugin.json` 里的 `name`、`description`、`settings`（`label`、`help`、`options[].label`）。 |
| `host.openURL(url)` | 用系统浏览器打开一个 http(s) 地址。 |
| `host.crypto.md5(text)` | 返回十六进制字符串。 |
| `host.crypto.aesEcbEncrypt(key, text)` | AES-128-ECB + PKCS7，返回十六进制字符串。 |
| `host.signInPrompt({ qr, text })` | 在应用的登录弹窗里显示二维码（`qr` 是要编码的内容）和一句说明。在 `signIn` 里反复调用来更新状态（比如「已扫码，请在手机上确认」）。 |
| `host.webSignIn({ url, cookiesOf, until, userAgent })` | 在一个独立的小浏览器窗口里打开服务自己的登录页。等 `until` 里列的 Cookie 都出现后关窗，返回 `{ cookie }`（访问 `cookiesOf` 时会带的 `Cookie` 请求头）。`cookiesOf` 必须在 `permissions.network` 里。用户关掉窗口时抛错。支持 macOS、Windows、Linux。Windows 需要足够新的 WebView2 Runtime，应用不会替你安装；Linux 通过单独的小助手进程使用 WebKitGTK 4.1（运行时需要 `libwebkit2gtk-4.1-0`），没有它时只有 `host.webSignIn` 会失败，应用本身仍能运行。每次登录都用互不共享、不落盘的浏览状态。运行库缺失时请准备二维码或手动填 Cookie 的方案。 |
| `host.spawn(command, args)` | 见下文。 |
| `host.player.current()` | 只读当前播放状态快照，见下文；需要 `permissions.player` 包含 `"state"`。 |
| `host.player.lyrics()` | 只读当前歌词快照，见下文；需要 `permissions.player` 包含 `"lyrics"`。 |
| `host.player.play()` / `host.player.pause()` | 继续或暂停当前歌曲（不是切换开关）。需要 `permissions.player` 包含 `"control"` **且**用户逐插件授权；见下文。 |
| `host.ui.toast(text)` | 显示一条带插件名字的短提示。即发即忘，不需要权限。 |
| `host.ui.dialog(options)` | 显示带插件名字的确认弹窗，返回 `Promise<boolean>`。不需要权限。 |

### host.ui.toast(text) 和 host.ui.dialog(options)

这两个简单的界面能力对所有已安装插件开放，不需要在 `permissions` 里声明任何东西，也没有 `permissions.ui` 这项权限。

```js
host.ui.toast("歌单已同步");

const ok = await host.ui.dialog({
  title: "覆盖本地歌单？",
  message: "服务器上的版本多了 12 首歌。",
  confirmText: "覆盖",
  cancelText: "保留我的",
  danger: true,
});
if (ok) {
  // 用户明确点了确认按钮，或按下了 Enter。
}
```

`toast(text)` 是同步、即发即忘的：合法文本会立刻派发给宿主，不会等提示显示或消失。调用没有频率限制；调用很密集时，新提示可以像应用自己的提示一样替换正在显示的提示。提示文本会显示为 `插件名 · text`，插件名取插件的显示名称。

`dialog(options)` 返回 Promise。只有用户明确确认（点确认按钮或按 Enter）时才得到 `true`；点取消、按 Esc、点击遮罩，以及插件在弹窗显示或排队期间被停用、重新加载、卸载，都得到 `false`。每个已接受的请求只会完成一次。插件开始关闭后，不再接受新的弹窗请求；尚未被接受的调用会以 `ui.dialog: plugin is closing` 拒绝，不会显示或进入队列。

`options` 的形状：

| 字段 | 类型 | 限制 | 说明 |
| --- | --- | --- | --- |
| `title` | 字符串，必填 | 80 个字符 | 弹窗标题。缺失、为空或类型不对会抛错。 |
| `message` | 字符串，可选 | 1000 个字符 | 正文。按纯文本渲染，不支持 HTML 或 Markdown。 |
| `confirmText` | 字符串，可选 | 24 个字符 | 确认按钮文字；省略时使用应用界面语言的「确认」。 |
| `cancelText` | 字符串，可选 | 24 个字符 | 取消按钮文字；省略时使用应用界面语言的「取消」。 |
| `danger` | 布尔值，可选 | | 为 `true` 时使用危险操作的样式；默认 `false`。 |

类型不对、缺少标题、字符串超长都会抛错，不会静默截断。弹窗没有输入框，最多只有上面两个按钮，也不能使用插件提供的颜色或图标。每个弹窗都有应用固定渲染的来源标签，标明它来自哪个插件，插件不能隐藏。

弹窗会串行显示。同一时间最多显示一个插件弹窗；除正在显示的弹窗外，每个插件最多再排 2 个，全局最多排 5 个。超过限制的调用会抛错，不会进入队列。

### host.spawn(command, args)

启动本机程序，比如用 `yt-dlp` 取播放地址。需要同时满足：

1. `command` 在 `permissions.process` 里。列表项可以是程序名（在 PATH 和 Homebrew 等常见目录里找）、路径（含 `/`，相对插件目录或绝对路径），可以用 `*` 在一层目录内通配。
2. 用户在 设置 → 插件 里这个插件的菜单中勾选了「允许运行本机程序」（默认不允许）。

返回一个进程对象：

| 成员 | 说明 |
| --- | --- |
| `pid` | 进程 id。 |
| `write(text)` / `closeStdin()` | 写标准输入。 |
| `readLine()` | 读一行标准输出，返回 Promise；读完返回 `null`。 |
| `wait()` | 等进程结束，返回 Promise，值是退出码。 |
| `errorOutput()` | 到目前为止的标准错误输出。 |
| `kill()` | 结束进程。 |

子进程继承系统代理（`HTTPS_PROXY` 等）。插件停止时，它启动的程序会一起结束。同时最多 16 个。

### `host.player.current()` 和 `host.player.lyrics()`

这两个只读快照接口面向将播放状态转发给其他本地应用的桥接插件；它们**不提供**桌面悬浮窗、界面挂载或通用播放控制（没有 `playPause`、`next` 或 `seek` 宿主 API；下文的 `play()` / `pause()` 是仅有的播放动作，且需要 `"control"` 权限加用户授权）。

`host.player.current()` 需要 `permissions.player` 包含 `"state"`，返回 Promise，值形如：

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

什么都没在放时 `track` 是 `null`。`position` 和 `duration` 都是整数毫秒；时长未知时省略 `duration`。`updatedAt` 是组装快照时的 Unix epoch 毫秒。这里刻意不提供高频进度流；`playing` 为 true 时，外部应用可以用 `position + (now - updatedAt)` 估算当前进度。

`host.player.lyrics()` 需要 `permissions.player` 包含 `"lyrics"`，返回 Promise，值形如：

```js
{
  track: { /* 同一个公开 Track 形状，或 null */ },
  loading: false,
  lyrics: {
    lrc: "[00:12.00]第一句\n[00:15.50]第二句",
    translation: "[00:12.00]translation",
    lines: [
      {
        start: 12000,
        end: 15500,
        text: "第一句",
        translation: "translation",
        words: [{ start: 12000, end: 12400, text: "第" }]
      }
    ]
  }
}
```

什么都没在放时 `track` 是 `null`；什么都没在放、加载失败或没有歌词时 `lyrics` 是 `null`。只有应用还在抓取当前歌曲歌词时 `loading` 才是 true；该 API 不会等待抓取结束。返回内容仅包含公开歌曲和歌词数据，不含队列、设置、Cookie、凭据、插件存储或内部对象。当前歌词是没有时间戳的纯文本时，`lyrics` 对象会带 `untimed: true`，各行时间也就没有实际意义。

### `host.player.play()` 和 `host.player.pause()`

两者都需要 `permissions.player` 包含 `"control"`，返回 `Promise<void>`。除此之外还要求用户在插件设置里打开逐插件的「允许播放和暂停」开关（默认关闭、按插件持久保存）。撤销开关、卸载插件或插件停止都会立即生效，包括已经在途的请求。两者都不是切换开关：已在播放时 `play()` 无动作，已暂停时 `pause()` 无动作，队列为空时也是无动作。权限或授权缺失、已被撤销、插件已停止时 Promise 会拒绝。授权只在「同一安装来源的更新、且新清单仍声明 `"control"`」时保留；全新安装、来源不同的替换、清单去掉 `"control"` 以及卸载都会清掉授权。

桥接插件可通过已获准的本地通道（`permissions.ipc`）转发 newline-delimited JSON：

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

## 导出的函数

插件用 ES 模块的 `export` 导出函数，函数名就是操作名。应用只调用插件导出了的函数，没导出的功能界面上不显示。每个函数收到一个参数对象（没有参数时是 `{}`），可以是 `async` 的，返回值必须能转成 JSON。

### 账号

| 函数 | 参数 | 返回 | 说明 |
| --- | --- | --- | --- |
| `account` | | `Account \| null` | 当前登录的账号，没登录返回 `null`。应用启动和加载插件时调用。 |
| `signIn` | | `Account \| null` | 登录。最长可以等 10 分钟（等用户扫码或在网页里操作）。 |
| `signOut` | | | 退出登录，清掉保存的登录状态。 |
| `profile` | | `Profile` | 登录账号的个人主页（点侧边栏左下角头像打开）。 |

### 发现

| 函数 | 参数 | 返回 | 说明 |
| --- | --- | --- | --- |
| `home` | | `Browse` | 首页。不提供时侧边栏不显示「首页」。 |
| `browse` | `{ page }` | `Browse` | 发现页（`page` 为空）和插件自己的其他页面（`page` 是你在 `Choice` 里给的字符串）。不提供时侧边栏不显示「发现」。 |
| `search` | `{ query, kind, offset }` | `SearchResult` | `kind` 是 `tracks`、`albums`、`artists`、`playlists`、`shows`。`offset` 是已经拿到的条数，用于翻页；还有下一页时返回 `more: true`。 |
| `suggest` | `{ query }` | `string[]` | 搜索联想。 |
| `hotSearches` | | `(string \| { word, hint })[]` | 搜索框空着时显示的热门搜索。 |

### 音乐库

| 函数 | 参数 | 返回 | 说明 |
| --- | --- | --- | --- |
| `library` | `{ kind, offset }` | `SearchResult` | 整个曲库（自建服务器这类「曲库就是用户的」源）。`kind` 是 `tracks`、`albums`、`artists`、`playlists`，分页同 `search`。有它时音乐库页用它，否则用 `liked`、`savedAlbums`、`playlists`。 |
| `liked` | `{ offset }` | `TrackPage` | 喜欢的歌。 |
| `isLiked` | `{ ids }` | `{ [id]: boolean }` 或与 `ids` 一一对应的 `boolean[]` | |
| `like` | `{ id, on }` | | 喜欢 / 取消喜欢。 |
| `savedAlbums` | `{ offset }` | `Album[]` 或 `{ albums, more }` | 收藏的专辑。 |
| `saveAlbum` | `{ id, on }` | | |
| `followArtist` | `{ id, on }` | | |
| `followedArtists` | `{ offset, limit }` | `Artist[]` 或 `{ artists, more }` | 用户关注的艺人，分页返回（`Artist[]` 时非空即还有下一页）。导出它时，音乐库「艺人」页只列这些艺人。没有 `followedArtists` 的插件保持原有行为（应用从 `library({ kind: "artists" })` 和你的歌曲/专辑派生艺人页），老插件不会丢艺人页和关注按钮。 |
| `recent` | | `Track[]` | 最近播放。 |
| `played` | `{ id }` | | 一首歌播放了，可以用来上报听歌记录。出错会被忽略。 |

### 专辑、歌手、歌单

| 函数 | 参数 | 返回 |
| --- | --- | --- |
| `album` | `{ id }` | `{ album: Album, tracks: Track[] }` |
| `artist` | `{ id }` | `{ artist: Artist, tracks: Track[], albums: Album[], related: Artist[] }` |
| `playlists` | | `Playlist[]`（自己创建的和收藏的） |
| `playlist` | `{ id }` | `Playlist`（带 `tracks`） |
| `savePlaylist` | `{ id, on }` | |
| `createPlaylist` | `{ name }` | `Playlist` |
| `renamePlaylist` | `{ id, name }` | |
| `deletePlaylist` | `{ id }` | |
| `addToPlaylist` | `{ id, trackIds }` | |
| `removeFromPlaylist` | `{ id, trackIds }` | |
| `movePlaylistTrack` | `{ id, from, to }` | |

在 `movePlaylistTrack` 中，`to` 是移除 `from` 处的项目后，被移动项目最终所在的从零开始的位置。

### 播放

| 函数 | 参数 | 返回 | 说明 |
| --- | --- | --- | --- |
| `stream` | `{ id, quality }` | `AudioStream` | 播放地址。`quality` 是 `standard`、`high`、`lossless` 之一，按你有的返回最接近的。最长等 60 秒。 |
| `lyrics` | `{ id }` | `Lyrics` | |
| `lookupLyrics` | `{ title, artists, album, duration }` | `Lyrics` 或 `null` | 独立歌词提供者：只按元数据找歌词，应用绝不会发歌曲 id、文件路径或链接。找不到返回 `null`；找到可返回 `{ format, text, translation? }`、`{ lrc, translation? }` 或 `{ lines }`。格式支持 `text`/`plain`（无时间戳）、`lrc`/`elrc`、`yrc`、`qrc` 和有界的 `ttml` 媒体时间子集。结果在解析前先限界（序列化 256 KiB、2048 行、每行 1024 个词；超限或格式错误都算未命中）。用户在 设置 → 歌词 → 歌词来源 里选一个提供者（默认原有歌词，绝不自动选）。在线歌曲先问选中的提供者；本地歌曲先用旁侧/标签歌词。未命中或出错时回落到歌曲源的 `lyrics`，再回落到应用内置的多来源歌词引擎。队列预取或索引时绝不会调用提供者，结果也只留在内存里。 |
| `similar` | `{ id }` | `Track[]` | 正在播放页的「相似歌曲」。 |
| `station` | `{ id, seed }` | `TrackPage` | 电台的下一批歌。`id` 来自 `Mode.station` 或 `menuAction`；`seed` 是接着哪首歌放，可以为空。 |
| `dislike` | `{ id, station }` | | 不喜欢这首歌（以后少推荐）。 |
| `nowPlaying` | `{ track }` | | 一首歌开始播放时触发，不管歌来自哪个源。 |
| `scrobble` | `{ track, startedAt, played }` | | 听够了（半首或 4 分钟，30 秒内的短歌除外）触发一次；`startedAt` 是开始播放的 UTC ISO 时间，`played` 是实际听到的毫秒数。 |
| `playEnded` | `{ track, startedAt, played }` | | 一遍播放播完、被跳过或停止时触发一次；`played` 是这一遍实际听到的毫秒数，哪怕没达到上报门槛。3.2.0 起可用。暂停和拖进度不会结束这一遍，重复播放算新的一遍，流中断后自动恢复也不会结束它；不要把 `scrobble` 和 `playEnded` 当成两次收听重复上报。 |
| `lyricsChanged` | `{ track, loading, lyrics }` | | 当前歌曲歌词加载结束（成功、为空或失败）或清空队列时触发；形状同 `host.player.lyrics()`。需要插件导出它且 `permissions.player` 包含 `"lyrics"`。 |

### 评论

| 函数 | 参数 | 返回 |
| --- | --- | --- |
| `comments` | `{ id, sort, offset }` | `CommentPage`。`sort` 是 `hot` 或 `new`。 |
| `postComment` | `{ id, text, replyTo }` | 发出去的 `Comment`，拿不到就返回 `null`。 |
| `likeComment` | `{ id, commentId, on }` | |

### 歌曲右键菜单

| 函数 | 参数 | 返回 | 说明 |
| --- | --- | --- | --- |
| `trackMenu` | `{ track, playlist }` | `MenuEntry[]` 或 `{ items: MenuEntry[], hide: string[] }` | 给这首歌的右键菜单加条目、藏起自带条目。菜单打开时会等它（最多 2 秒），请只看歌曲数据决定，不要联网。`hide` 可以是 `play`、`next`、`queue`、`like`、`addToPlaylist`、`album`、`artist`、`similar`、`dislike`、`remove`。 |
| `menuAction` | `{ id, track, playlist }` | `MenuResult` | 用户点了你加的条目。 |

## 数据结构

所有字段都可以不填，应用会用空值。时间长度一律是毫秒，日期用 ISO 8601 字符串。id 只需要在你的插件里唯一。

```ts
type Images = { small?: string; medium?: string; large?: string };  // 见下文「图片尺寸」

type Artist = { id: string; name: string; imageUrl?: string; images?: Images; following?: boolean };

type Album = {
  id: string; name: string; imageUrl?: string; images?: Images; artists?: Artist[];
  released?: string;          // "2024-03-01" 或 "2024"
  kind?: "album" | "single" | "ep" | "compilation";
  trackCount?: number; saved?: boolean;
  added?: string;             // 加进音乐库的时间
  copyright?: string;         // 版权行，原样显示在专辑页底部，例如 "℗ 2024 XX Records"
};

type Track = {
  id: string; name: string; artists?: Artist[]; album?: Album;
  duration?: number;          // 毫秒
  url?: string;               // 歌曲在服务上的网页，用于分享
  unavailable?: boolean;      // 放不了（版权、VIP…）：显示成灰色、不能双击播放
  added?: string;
};

type Playlist = {
  id: string; name: string; imageUrl?: string; images?: Images; description?: string;
  owner?: string; subtitle?: string; trackCount?: number; plays?: number;
  mine?: boolean;             // 自己创建的
  saved?: boolean;            // 收藏的别人的
  fixed?: boolean;            // 自己的但不能改（比如「我喜欢的音乐」）
  tracks?: Track[];
};

type Account = { id: string; name: string; imageUrl?: string; images?: Images };

type SearchResult = {
  tracks?: Track[]; albums?: Album[]; artists?: Artist[]; playlists?: Playlist[];
  more?: boolean; total?: number;
};

type TrackPage = { tracks: Track[]; more?: boolean };

type AudioStream = {
  url: string;                // http(s)://，或插件目录 / 数据目录里的 file://
  type?: string;              // mp3、flac、m4a…
  quality?: string; bitRate?: number; size?: number;
  headers?: Record<string, string>;  // 播放器请求音频时带的请求头
  expiresAt?: number; // 打开该地址的截止时间（Unix 毫秒）
};

`expiresAt` 可不填。只有在安全整数范围内的有限正整数毫秒才被接受，`file://` 地址永远没有期限，其它值都忽略。截止时间已过时，应用会在开播或跳转前向你的 `stream` 重新要一次新地址，而不是直接失败。已下载到本地的缓存文件没有期限，不受影响。

type Lyrics = {
  untimed?: boolean;          // 纯文本歌词（无时间戳）
  lrc?: string;               // LRC 文本
  translation?: string;       // 翻译的 LRC 文本
  lines?: { start: number; end?: number; text?: string; translation?: string;
            words?: { start: number; end: number; text: string }[] }[];  // 有 lines 时优先用它，可以逐字
};

type Browse = {
  sections: Section[];
  tabs?: Choice[];            // 顶部一排 tab，点了用它的 page 调 browse
  filters?: Choice[][];       // tab 下面的标签行
};

type Choice = { title: string; page?: string; selected?: boolean;
                groups?: { title: string; options: Choice[] }[]; images?: string[] };

type Section = {
  title?: string; subtitle?: string;
  style?: "modes" | "shelf" | "songs" | "charts" | "grid";
  tracks?: Track[]; albums?: Album[]; artists?: Artist[]; playlists?: Playlist[];
  modes?: Mode[];
};

type Mode = {                 // 首页顶部的特殊模式卡片（每日推荐、私人电台…）
  title: string; subtitle?: string; note?: string; imageUrl?: string; images?: Images;
  tracks?: Track[];           // 一组歌
  playlist?: string;          // 或者一个歌单 id
  station?: string;           // 或者一个电台 id，交给 station() 一批批取歌
};

type Profile = {
  name: string; imageUrl?: string; images?: Images; signature?: string;
  badges?: string[];                          // 名字旁边的小标签，例如 "Lv.9"
  facts?: { label: string; value: string }[]; // 例如 { label: "关注", value: "32" }
  stats?: { label: string; value: number; unit?: string;
            link?: "songs" | "albums" | "playlists" | "artists" }[];  // 统计卡片，最多三张
  topArtists?: { artist: Artist; plays: number }[];
  topTracks?: { title?: string; tracks: (Track & { plays?: number })[] };
  playlists?: Playlist[];                     // 自己创建的歌单
};

type Comment = { id: string; text: string; user?: { id?: string; name?: string; imageUrl?: string; images?: Images };
                 time?: number; likes?: number; liked?: boolean;
                 replyTo?: { id?: string; user?: { name: string }; text: string } };
type CommentPage = { comments: Comment[]; total?: number; more?: boolean };

type MenuEntry = { id: string; title: string; icon?: string; danger?: boolean };
type MenuResult = {
  toast?: string;                             // 提示一句话
  copy?: string;                              // 复制到剪贴板
  open?: { kind: "album" | "artist" | "playlist"; id: string };
  tracks?: Track[]; name?: string;            // 播放这些歌
  station?: { id: string; seed?: string };    // 放这个电台
};
```

`Section.style` 决定首页怎么排：

| style | 显示 |
| --- | --- |
| `modes` | 特殊模式卡片，前两个是大卡片，其余是小行 |
| `shelf` | 卡片（歌单、专辑、歌曲；歌手是圆头像），多了排两行、横向滚动 |
| `songs` | 歌曲翻页网格（3 列 × 4 行） |
| `charts` | 排行榜卡片，歌单的 `tracks` 是前几名 |
| `grid` | 卡片铺满一行、往下排 |
| 空 | 普通列表和卡片 |

### 图片尺寸

`Artist`、`Album`、`Playlist`、`Account`、`Mode`、`Profile` 和 `Comment.user` 可以在 `imageUrl` 旁边带一个可选的 `images` 对象，这样列表行下载小图，正在播放页下载大图。所有字段都可以省略，只给 `imageUrl` 的插件照常工作。

| 档位 | 建议的原图尺寸 | 图片显示宽度 |
| --- | --- | --- |
| `small` | 256 × 256 px | 不超过 256 设备像素 |
| `medium` | 512 × 512 px | 257–512 设备像素 |
| `large` | 1024 × 1024 px 或更大 | 超过 512 设备像素 |

显示宽度按设备像素算：屏幕上的尺寸 × 屏幕像素比 × 缩放（2 倍屏上 44 pt 的列表行是 88 px，用 `small`）。应用按这个宽度选档位；这一档没给就用更大的一档，再没有就用 `imageUrl`，最后才用比它小的最大一档。只要有更大的图，大尺寸的地方就不会用 `small`。应用不知道显示宽度时（系统媒体控制、封面取色）用 `imageUrl`。

请继续给 `imageUrl`：它是完整的原图，也是应用存进播放队列、在自己页面以外显示的地址。不给的话，用你给的最大一档代替。各档应该是同一张图的不同尺寸，应用不会检查。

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

`Choice.images`（分组卡片右边叠放的封面）仍然是普通的地址列表。

## 错误

抛出带 `code` 的对象或 `Error`，应用会按 `code` 处理，`message` 直接显示给用户：

```js
const e = new Error("请先登录");
e.code = "signIn";
throw e;
```

| code | 含义 | 应用的处理 |
| --- | --- | --- |
| `signIn` | 需要先登录 | 提示登录 |
| `setup` | 缺少必要的设置（服务器地址、Token…） | 提示去设置 |
| `unavailable` | 这首歌放不了 | 提示并跳过 |
| `unsupported` | 不支持这个操作 | 当作没有这个功能 |
| 其他 / 不写 | 其他失败 | 显示 `message`，可以重试 |

## 缓存

应用会缓存插件返回的数据，下次打开先显示旧数据、后台再取新的：首页 5 分钟、专辑 1 天、歌手 1 小时、歌单 10 分钟、歌词很久、搜索 5 分钟（不存盘）；喜欢的歌、自己的歌单、音乐库和个人主页每次打开都重取。换账号后缓存会分开。插件自己不需要做页面级的缓存。

### `host.cache.invalidate`

当远端数据变了——比如在另一台设备上改了歌单、服务方调整了首页——插件可以让应用里缓存的旧副本失效，而不是等它自然过期：

```js
host.cache.invalidate();                   // 这个插件的所有缓存
host.cache.invalidate("playlist/123");     // 某一个歌单
host.cache.invalidate(["home", "browse"]); // 一次失效多条路径
```

- 参数可以省略：不传、一个字符串或字符串数组（最多 32 条）都可以，其他类型会抛 `TypeError`；空数组什么都不做。
- 失效范围仅限调用者自己：永远不会碰本地音乐或其他插件的缓存，也不会删除插件自己的 storage、设置、文件或登录状态。
- 匹配跨越所有账号和界面语言的命名空间：失效 `playlist/123` 会同时清掉其他账号、其他界面语言下的副本。账号隔离本身不变——新数据仍按账号分别拉取和存放。
- 路径按前缀匹配：`playlist` 让所有歌单详情失效，`playlist/123` 只针对一个（不会匹配 `playlist/1234`）；`browse` 让所有浏览页失效，`browse/charts` 只针对该页。支持的根：

| 路径 | 覆盖范围 |
| --- | --- |
| `home` | 首页（没有子路径） |
| `browse`、`browse/<page>` | 浏览页 |
| `profile` | 插件自己的个人主页（没有子路径） |
| `hotSearches` | 热搜（没有子路径） |
| `library`、`library/tracks`、`library/albums`、`library/artists`、`library/playlists` | 音乐库；同时丢弃内存里的音乐库快照，下次打开会重新加载 |
| `album/<id>`、`artist/<id>`、`playlist/<id>` | 详情页；裸根可以当前缀用（`artist` 覆盖所有歌手） |
| `lyrics/<id>`、`similar/<id>` | 歌词和相似歌曲；裸根可以当前缀用 |
| `stream`、`stream/<trackId>` | 缓存的音频文件：`stream/<trackId>` 针对一首歌，`stream` 覆盖插件的所有音频缓存。同时丢弃匹配的预加载流并取消进行中的匹配下载 |

- 非法路径、未知的根、`home`/`profile`/`hotSearches` 的子路径都会同步抛错，拼写错误在开发时就能发现。
- 调用是即发即忘的：宿主接受失效请求后就返回，不会等重新拉取。页面会在下次显示时按原有的新鲜度规则重新拉取——失效不会为没人看的页面引发请求风暴。
- 突发调用会被合并和限速：100 毫秒内的调用合并成一次失效，每个插件每秒最多应用一次（后来的调用排队而不是丢弃），排队中不同路径超过 64 条时折叠成对整个插件缓存的失效。

## 限制

| 项 | 限制 |
| --- | --- |
| 一次调用 | 30 秒（`stream` 60 秒，`signIn` 10 分钟） |
| 加载入口模块 | 有超时，请不要在模块顶层做网络请求 |
| 内存 | 128 MB |
| 连接超时 | 15 秒；读响应 60 秒没有数据就断开 |
| 重定向 | 最多 10 次 |
| 响应体 | 32 MB |
| 同时存在的定时器 | 1000 个 |
| 同时运行的程序 | 16 个 |

插件陷入死循环时会被停止，设置页会显示原因。

## 调试

- `console.*` 的输出带着插件 id 打印在应用的标准输出里。从终端启动应用就能看到：
  - macOS：`/Applications/YesPlayMusic.app/Contents/MacOS/YesPlayMusic`
  - Windows：在 PowerShell 里运行 `YesPlayMusic.exe`
  - Linux：在终端运行 `yesplaymusic`
- 在 设置 → 插件 → 插件菜单 →「诊断日志」里可以查看这个插件本次运行期间的日志。里面包括 `console.*` 输出、生命周期事件（加载、加载失败、自动重启、停止原因），以及应用调用插件操作的记录：操作名、耗时、成功或失败。日志以纯文本显示：每条开头一行写明时间、类型、级别/事件/操作名、耗时、ok/failed 状态和重复次数（`×N`），下面是完整消息，以及插件调用栈（如果有）。文本可以直接选中，「复制」会复制整份日志。
- 诊断日志有上限（每个插件最多 300 条或 256 KiB，连续重复会合并计数），只保存在内存里，应用退出后清空，也不会发送到统计。调用追踪永远不会记录参数和返回值，所以登录数据、Cookie、令牌、歌曲数据和评论内容不会出现在里面。不过 `console.*` 的内容由插件自己控制，仍然可能包含敏感信息，请不要把它们写进日志。
- 改了插件代码后，在 设置 → 插件 里点「重新加载」。
- 插件加载失败（`plugin.json` 写错、入口模块语法错误、`minAppVersion` 不满足等）的原因会显示在设置页的插件卡片上。
