// 从链接安装插件。
//
// 支持的链接：
//   - GitHub 仓库：github.com/owner/repo（或 owner/repo）。有正式版时装最新
//     Release（优先用 Release 里的 .zip 附件，否则用源码包），没有就装默认分支。
//   - GitHub Release 页面：github.com/owner/repo/releases/tag/v1.2.0
//   - GitHub 目录或文件：github.com/owner/repo/tree/main/plugins/x、
//     .../blob/main/plugins/x/plugin.json
//   - .zip 链接：解压后找 plugin.json 所在的目录。
//   - plugin.json 链接：下载它、main 指向的入口，以及入口相对 import 的文件。
//
// 下载的东西先放在插件目录下的 .staging-*（以 . 开头，加载插件时会跳过），
// 用户在安装确认里看过权限和能力、点了「安装」才移到 plugins/<id>/。
// 确认之前不运行插件的任何代码：能力是从源码里的 export 看出来的。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../l10n/l10n.dart';
import '../net/proxy.dart';
import '../version.dart';
import 'manifest.dart';
import 'plugin_source.dart';

/// 下载好、还没安装的插件。
class PluginPackage {
  PluginPackage._({
    required this.dir,
    required this.stage,
    required this.manifest,
    required this.ops,
    required this.origin,
    required this.source,
    this.localSource,
    this.isLocalZip = false,
    this.release = '',
    this.published,
  });

  /// plugin.json 所在的目录（在暂存目录里）。
  final String dir;

  /// 暂存目录，装好或放弃后删掉。
  final String stage;
  final PluginManifest manifest;

  /// 源码里导出的、应用认识的功能（Op）。
  final Set<String> ops;

  /// 记下来用于检查更新的链接（规范化过）；从本地文件夹或 .zip 装的为空。
  final String origin;

  /// 给用户看的来源：github.com/owner/repo、链接路径、本地目录路径或 .zip 文件名。
  final String source;

  /// 从本地文件夹安装时记下的源目录路径，供一键同步使用；远程或 .zip 安装时为 null。
  final String? localSource;

  /// 是否从本地 .zip 压缩包解包。
  final bool isLocalZip;

  /// Release 的 tag；装的是分支或别的链接时为空。
  final String release;
  final DateTime? published;

  /// 当前应用版本装不了时的原因。
  String? get blocked =>
      manifest.minAppVersion.isNotEmpty &&
          compareVersions(appVersion, manifest.minAppVersion) < 0
      ? L.pluginErrMinAppVersion(manifest.minAppVersion, appVersion)
      : null;

  Future<void> discard() async {
    try {
      await Directory(stage).delete(recursive: true);
    } catch (_) {}
  }
}

/// 安装失败，[message] 可以直接给用户看。
class InstallError implements Exception {
  InstallError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// GitHub 上的位置。[ref] 是分支或提交，[tag] 是 Release；都空时用最新 Release。
class GitHubRef {
  const GitHubRef(this.owner, this.repo, {this.tag, this.ref, this.path = ''});
  final String owner, repo;
  final String? tag, ref;
  final String path;

  String get slug => '$owner/$repo';
}

/// 把用户填的链接解析成 GitHub 位置；不是 GitHub 仓库链接时返回 null。
GitHubRef? parseGitHub(String input) {
  var s = input.trim();
  // owner/repo 简写；GitHub 用户名里没有点，借此和 github.com/owner 区分开
  if (RegExp(r'^[\w-]+/[\w.-]+$').hasMatch(s)) s = 'github.com/$s';
  if (!s.contains('://')) s = 'https://$s';
  final u = Uri.tryParse(s);
  if (u == null) return null;
  final host = u.host.toLowerCase();
  if (host != 'github.com' && host != 'www.github.com') return null;
  final seg = u.pathSegments.where((x) => x.isNotEmpty).toList();
  if (seg.length < 2) return null;
  final owner = seg[0], repo = seg[1].replaceFirst(RegExp(r'\.git$'), '');
  if (seg.length == 2) return GitHubRef(owner, repo);
  switch (seg[2]) {
    case 'releases':
      if (seg.length >= 5 && seg[3] == 'tag') {
        return GitHubRef(owner, repo, tag: seg[4]);
      }
      if (seg.length == 3 || (seg.length == 4 && seg[3] == 'latest')) {
        return GitHubRef(owner, repo);
      }
      return null; // releases/download/... 是附件直链
    case 'tree' when seg.length >= 4:
      return GitHubRef(owner, repo, ref: seg[3], path: seg.skip(4).join('/'));
    case 'blob' when seg.length >= 5:
      final rest = seg.skip(4).toList();
      if (rest.last == 'plugin.json') rest.removeLast();
      return GitHubRef(owner, repo, ref: seg[3], path: rest.join('/'));
  }
  return null;
}

/// 两个安装链接是不是同一个插件：同一个 GitHub 仓库（任意分支、Release 或路径），
/// 否则同一个链接。两个本地文件夹安装（都为空）算同一个。
bool sameOrigin(String a, String b) {
  if (a == b) return true;
  final ga = parseGitHub(a), gb = parseGitHub(b);
  return ga != null &&
      gb != null &&
      ga.slug.toLowerCase() == gb.slug.toLowerCase();
}

/// 给用户看的安装链接：github.com/owner/repo，或链接的主机和路径。空保持为空。
String originLabel(String origin) {
  if (origin.isEmpty) return '';
  final gh = parseGitHub(origin);
  if (gh != null) return 'github.com/${gh.slug}';
  final u = Uri.tryParse(origin);
  return u == null || u.host.isEmpty ? origin : '${u.host}${u.path}';
}

/// [next] 是否要了 [current] 没有的权限：新的网络主机、程序、本机通道或播放器权限。这样的
/// 更新必须用户确认，所以永远不会自动安装。
bool permissionsGrow(PluginManifest current, PluginManifest next) {
  final hosts = current.network.toSet(),
      programs = current.process.toSet(),
      ipc = current.ipc.toSet(),
      player = current.player.toSet();
  final net =
      !hosts.contains('*') && next.network.any((h) => !hosts.contains(h));
  final proc =
      !programs.contains('*') && next.process.any((x) => !programs.contains(x));
  final localIpc = next.ipc.any((x) => !ipc.contains(x));
  final playerAccess = next.player.any((x) => !player.contains(x));
  return net || proc || localIpc || playerAccess;
}

bool _isLocalHost(Uri u) => u.host == 'localhost' || u.host == '127.0.0.1';

/// 下载地址只允许 HTTPS；明文 HTTP 仅限本机（localhost / 127.0.0.1）。
bool _isSecureUrl(Uri u) =>
    u.isScheme('https') || (u.isScheme('http') && _isLocalHost(u));

const _maxBytes = 50 * 1024 * 1024;

/// 解压后的总大小和文件数上限，防 zip 炸弹。
const _maxUnzippedBytes = 200 * 1024 * 1024;
const _maxUnzippedFiles = 5000;

/// 下载插件到 [pluginsRoot]/.staging-*，读出 plugin.json 和导出的功能。
Future<PluginPackage> fetchPlugin(
  String input, {
  required String pluginsRoot,
}) async {
  input = input.trim();
  if (input.isEmpty) throw InstallError(L.pluginErrEmptyLink);
  final stage = p.join(
    pluginsRoot,
    '.staging-${DateTime.now().microsecondsSinceEpoch}',
  );
  await Directory(stage).create(recursive: true);
  final http = _client();
  try {
    final gh = parseGitHub(input);
    if (gh != null) return await _fromGitHub(http, gh, stage);
    final url = input.contains('://') ? input : 'https://$input';
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty || !_isSecureUrl(u)) {
      throw InstallError(L.pluginErrInvalidLink);
    }
    if (u.path.toLowerCase().endsWith('.zip')) {
      await _unzip(await _get(http, u), stage);
      return await _package(
        stage,
        stage,
        origin: u.toString(),
        source: '${u.host}${u.path}',
      );
    }
    final dir = p.join(stage, 'plugin');
    await _fetchLoose(http, u, dir);
    return await _package(
      stage,
      dir,
      origin: u.toString(),
      source: '${u.host}${u.path}',
    );
  } catch (e) {
    try {
      await Directory(stage).delete(recursive: true);
    } catch (_) {}
    if (e is InstallError) rethrow;
    if (e is SocketException || e is HttpException || e is HandshakeException) {
      throw InstallError(
        L.pluginErrDownloadNetwork('${e is SocketException ? e.message : e}'),
      );
    }
    throw InstallError('$e');
  } finally {
    http.close(force: true);
  }
}

/// 从本地文件夹安装：复制到暂存目录，和链接安装走同一套确认。
Future<PluginPackage> fetchPluginFromFolder(
  String folder, {
  required String pluginsRoot,
}) async {
  final normalized = p.normalize(folder);
  final stage = p.join(
    pluginsRoot,
    '.staging-${DateTime.now().microsecondsSinceEpoch}',
  );
  try {
    await _copyDir(normalized, p.join(stage, 'plugin'));
    return await _package(
      stage,
      stage,
      origin: '',
      source: normalized,
      localSource: normalized,
    );
  } catch (e) {
    try {
      await Directory(stage).delete(recursive: true);
    } catch (_) {}
    if (e is InstallError) rethrow;
    throw InstallError('$e');
  }
}

/// 从本地 .zip 安装：安全解压到暂存目录并走同一套确认流程。
Future<PluginPackage> fetchPluginFromZip(
  String zipPath, {
  required String pluginsRoot,
}) async {
  final normalized = p.normalize(zipPath);
  final file = File(normalized);
  if (!await file.exists()) {
    throw InstallError(L.pluginErrNotFoundUrl(normalized));
  }
  final length = await file.length();
  if (length > _maxBytes) {
    throw InstallError(L.pluginErrTooLarge);
  }
  final stage = p.join(
    pluginsRoot,
    '.staging-${DateTime.now().microsecondsSinceEpoch}',
  );
  await Directory(stage).create(recursive: true);
  try {
    final bytes = await file.readAsBytes();
    await _unzip(bytes, stage);
    return await _package(
      stage,
      stage,
      origin: '',
      source: p.basename(normalized),
      isLocalZip: true,
    );
  } catch (e) {
    try {
      await Directory(stage).delete(recursive: true);
    } catch (_) {}
    if (e is InstallError) rethrow;
    throw InstallError('$e');
  }
}

/// 判断 [dir] 是否为符号链接目录（开发时直接软链到 `plugins/`）。
bool isSymlinkPluginDir(String dir) {
  try {
    return FileSystemEntity.isLinkSync(dir);
  } catch (_) {
    return false;
  }
}

/// 判断两个目录路径是否指向同一位置或互为父子目录（解析符号链接后）。
bool pluginPathsOverlap(String a, String b) {
  String resolve(String path) {
    final norm = p.normalize(p.absolute(path));
    try {
      return Directory(norm).resolveSymbolicLinksSync();
    } catch (_) {
      return norm;
    }
  }

  final ra = resolve(a);
  final rb = resolve(b);
  return p.equals(ra, rb) || p.isWithin(ra, rb) || p.isWithin(rb, ra);
}

/// 清理中断安装留下的 `.staging-*` 和 `.backup-*` 临时目录。
Future<void> cleanupPluginTempDirs(String pluginsRoot) async {
  final root = Directory(pluginsRoot);
  if (!await root.exists()) return;
  await for (final e in root.list(followLinks: false)) {
    final name = p.basename(e.path);
    if (!name.startsWith('.staging-') && !name.startsWith('.backup-')) {
      continue;
    }
    try {
      if (e is Link) {
        await e.delete();
      } else {
        await e.delete(recursive: true);
      }
    } catch (_) {}
  }
}

/// 原子安装 [pkg] 到 `plugins/<id>/`。已有目录会先移至 `.backup-<id>-<ts>`，
/// 失败时自动回滚，成功后清理备份。返回装好的目录。
Future<String> installPlugin(
  PluginPackage pkg, {
  required String pluginsRoot,
  String? replace,
}) async {
  final id = pkg.manifest.id;
  final ts = DateTime.now().microsecondsSinceEpoch;
  final target = p.join(pluginsRoot, id);
  final normTarget = p.normalize(target);
  final normReplace = replace == null ? null : p.normalize(replace);
  final toBackup = [
    target,
    if (normReplace != null && !p.equals(normReplace, normTarget)) normReplace,
  ];
  final backups = <({String orig, String backup, bool isLink})>[];

  Future<void> rollback() async {
    try {
      final t = FileSystemEntity.typeSync(target, followLinks: false);
      if (t == FileSystemEntityType.link) {
        await Link(target).delete();
      } else if (t != FileSystemEntityType.notFound) {
        await Directory(target).delete(recursive: true);
      }
    } catch (_) {}
    for (final b in backups.reversed) {
      try {
        if (b.isLink) {
          await Link(b.backup).rename(b.orig);
        } else {
          await Directory(b.backup).rename(b.orig);
        }
      } catch (_) {}
    }
  }

  try {
    for (final orig in toBackup) {
      final type = FileSystemEntity.typeSync(orig, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      final suffix = backups.isEmpty ? '' : '-${backups.length}';
      final backup = p.join(pluginsRoot, '.backup-$id-$ts$suffix');
      if (type == FileSystemEntityType.link) {
        await Link(orig).rename(backup);
        backups.add((orig: orig, backup: backup, isLink: true));
      } else {
        await Directory(orig).rename(backup);
        backups.add((orig: orig, backup: backup, isLink: false));
      }
    }
    try {
      await Directory(pkg.dir).rename(target);
    } on FileSystemException {
      await _copyDir(pkg.dir, target);
    }
  } catch (_) {
    await rollback();
    rethrow;
  }

  for (final b in backups) {
    try {
      if (b.isLink) {
        await Link(b.backup).delete();
      } else {
        await Directory(b.backup).delete(recursive: true);
      }
    } catch (_) {}
  }
  await pkg.discard();
  return target;
}

/// GitHub 仓库最新 Release 的版本号（去掉 v）；没有 Release 或查不到时 null。
/// [strict] 时请求失败会抛 [InstallError]，而不是返回 null。
Future<String?> latestGitHubVersion(GitHubRef gh, {bool strict = false}) async {
  final http = _client();
  try {
    final j = await _json(
      http,
      Uri.parse('https://api.github.com/repos/${gh.slug}/releases/latest'),
      allow404: true,
    );
    final tag = '${j?['tag_name'] ?? ''}';
    return tag.isEmpty ? null : tag.replaceFirst(RegExp(r'^v'), '');
  } catch (e) {
    if (strict) throw e is InstallError ? e : InstallError('$e');
    return null;
  } finally {
    http.close(force: true);
  }
}

// ───────────── GitHub ─────────────

Future<PluginPackage> _fromGitHub(
  HttpClient http,
  GitHubRef gh,
  String stage,
) async {
  final api = 'https://api.github.com/repos/${gh.slug}';
  Uri zip;
  var tag = '';
  DateTime? published;
  if (gh.ref != null) {
    zip = Uri.parse('$api/zipball/${Uri.encodeComponent(gh.ref!)}');
  } else {
    final rel = await _json(
      http,
      Uri.parse(
        gh.tag == null
            ? '$api/releases/latest'
            : '$api/releases/tags/${Uri.encodeComponent(gh.tag!)}',
      ),
      allow404: gh.tag == null,
    );
    if (rel == null) {
      // 还没有发布过：用默认分支。先确认仓库存在，错误信息才准确。
      if (await _json(http, Uri.parse(api), allow404: true) == null) {
        throw InstallError(L.pluginErrRepoNotFound(gh.slug));
      }
      zip = Uri.parse('$api/zipball');
    } else {
      tag = '${rel['tag_name'] ?? ''}';
      published = DateTime.tryParse('${rel['published_at'] ?? ''}');
      final assets = [
        for (final a in rel['assets'] as List? ?? const [])
          if (a is Map && '${a['name']}'.toLowerCase().endsWith('.zip')) a,
      ];
      zip = Uri.parse(
        assets.isNotEmpty
            ? '${assets.first['browser_download_url']}'
            : '${rel['zipball_url']}',
      );
    }
  }
  await _unzip(await _get(http, zip), stage);
  // GitHub 的源码包外面套了一层 owner-repo-sha/，plugin.json 按路径往下找
  var root = stage;
  if (gh.path.isNotEmpty) {
    final top = Directory(stage).listSync().whereType<Directory>().toList();
    final base = top.length == 1 ? top.first.path : stage;
    root = p.join(base, gh.path);
    if (!File(p.join(root, 'plugin.json')).existsSync()) {
      throw InstallError(L.pluginErrNoManifestInPath(gh.path));
    }
  }
  return _package(
    stage,
    root,
    origin:
        'https://github.com/${gh.slug}'
        '${gh.ref != null ? '/tree/${gh.ref}${gh.path.isEmpty ? '' : '/${gh.path}'}' : ''}',
    source: 'github.com/${gh.slug}',
    release: tag,
    published: published,
  );
}

// ───────────── 散装文件（plugin.json 链接） ─────────────

final _importRe = RegExp(
  r'''(?:import|export)\s*(?:[^'"]*?\sfrom\s*)?['"](\.{1,2}/[^'"]+)['"]''',
);

Future<void> _fetchLoose(HttpClient http, Uri manifestUrl, String dir) async {
  final text = utf8.decode(await _get(http, manifestUrl));
  final PluginManifest m;
  try {
    m = PluginManifest.parse(text);
  } on FormatException catch (e) {
    throw InstallError(e.message);
  }
  await Directory(dir).create(recursive: true);
  await File(p.join(dir, 'plugin.json')).writeAsString(text);
  // 入口和它相对 import 的文件；只在插件目录里
  final todo = [m.main], done = <String>{};
  while (todo.isNotEmpty && done.length < 200) {
    final rel = p.posix.normalize(todo.removeLast().replaceAll(r'\', '/'));
    if (!done.add(rel)) continue;
    final path = _inside(dir, rel);
    if (path == null) continue;
    final bytes = await _get(http, manifestUrl.resolve(rel));
    final out = File(path);
    await out.parent.create(recursive: true);
    await out.writeAsBytes(bytes);
    for (final mm in _importRe.allMatches(
      utf8.decode(bytes, allowMalformed: true),
    )) {
      todo.add(p.posix.join(p.posix.dirname(rel), mm[1]!));
    }
  }
  // 图标不是必需的，下载失败就算了
  if (m.icon.isNotEmpty) {
    final rel = p.posix.normalize(m.icon.replaceAll(r'\', '/'));
    final path = _inside(dir, rel);
    final bytes = path == null
        ? null
        : await _tryGet(http, manifestUrl.resolve(rel));
    if (path != null && bytes != null) {
      final out = File(path);
      await out.parent.create(recursive: true);
      await out.writeAsBytes(bytes);
    }
  }
}

/// 把以 `/` 分隔的相对路径 [rel] 放进 [dir]；会落到 [dir] 外面（`..`、绝对路径、
/// Windows 盘符或反斜杠）时返回 null。
String? _inside(String dir, String rel) {
  final segs = rel.replaceAll(r'\', '/').split('/');
  if (rel.startsWith('/') || segs.any((x) => x == '..' || x.contains(':'))) {
    return null;
  }
  final path = p.normalize(
    p.joinAll([dir, ...segs.where((x) => x.isNotEmpty && x != '.')]),
  );
  return p.isWithin(dir, path) ? path : null;
}

// ───────────── 读插件 ─────────────

Future<PluginPackage> _package(
  String stage,
  String searchRoot, {
  required String origin,
  required String source,
  String? localSource,
  bool isLocalZip = false,
  String release = '',
  DateTime? published,
}) async {
  final dir = _findManifest(searchRoot);
  if (dir == null) throw InstallError(L.pluginErrNoManifestInLink);
  final PluginManifest m;
  try {
    m = PluginManifest.parse(
      await File(p.join(dir, 'plugin.json')).readAsString(),
    );
  } on FormatException catch (e) {
    throw InstallError(e.message);
  }
  if (!File(p.join(dir, m.main)).existsSync()) {
    throw InstallError(L.pluginErrMissingEntry(m.main));
  }
  return PluginPackage._(
    dir: dir,
    stage: stage,
    manifest: m,
    ops: exportsOf(dir, m.main),
    origin: origin,
    source: source,
    localSource: localSource,
    isLocalZip: isLocalZip,
    release: release,
    published: published,
  );
}

/// 最浅的、有 plugin.json 的目录。
String? _findManifest(String root) {
  var level = [root];
  for (var depth = 0; depth < 4 && level.isNotEmpty; depth++) {
    level.sort();
    for (final d in level) {
      if (File(p.join(d, 'plugin.json')).existsSync()) return d;
    }
    level = [
      for (final d in level)
        for (final e in Directory(d).listSync())
          if (e is Directory &&
              !p.basename(e.path).startsWith('.') &&
              p.basename(e.path) != 'node_modules')
            e.path,
    ];
  }
  return null;
}

/// 从源码里看入口模块导出了哪些应用认识的函数（不运行插件）。
/// 跟着 `export * from` / `export {…} from` 进相对路径的模块。
Set<String> exportsOf(String dir, String main) {
  final names = <String>{};
  final seen = <String>{};
  void scan(String rel) {
    final file = p.normalize(p.join(dir, rel));
    if (!p.isWithin(dir, file) || !seen.add(file) || seen.length > 50) return;
    final String src;
    try {
      src = File(file).readAsStringSync();
    } catch (_) {
      return;
    }
    final code = src
        .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
        .replaceAll(RegExp(r'(^|[^:])//.*', multiLine: true), r'$1');
    for (final m in RegExp(
      r'export\s+(?:async\s+)?function\s*\*?\s*([A-Za-z_$][\w$]*)',
    ).allMatches(code)) {
      names.add(m[1]!);
    }
    for (final m in RegExp(
      r'export\s+(?:const|let|var)\s+([A-Za-z_$][\w$]*)',
    ).allMatches(code)) {
      names.add(m[1]!);
    }
    for (final m in RegExp(
      r'''export\s*\{([^}]*)\}(?:\s*from\s*['"]([^'"]+)['"])?''',
    ).allMatches(code)) {
      for (final part in m[1]!.split(',')) {
        final w = part.trim().split(RegExp(r'\s+as\s+'));
        if (w.last.trim().isNotEmpty) names.add(w.last.trim());
      }
    }
    for (final m in RegExp(
      r'''export\s*\*\s*from\s*['"](\.{1,2}/[^'"]+)['"]''',
    ).allMatches(code)) {
      scan(p.join(p.dirname(rel), m[1]!));
    }
  }

  scan(main);
  return names.intersection(PluginSource.knownOps);
}

// ───────────── 下载、解压 ─────────────

HttpClient _client() {
  final proxy = systemProxy();
  final http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = 'YesPlayMusic/$appVersion';
  if (proxy != null) http.findProxy = proxy.findProxy;
  return http;
}

Future<Uint8List> _get(HttpClient http, Uri url) async =>
    (await _tryGet(http, url)) ??
    (throw InstallError(L.pluginErrNotFoundUrl('$url')));

/// 404 时返回 null。
Future<Uint8List?> _tryGet(HttpClient http, Uri url) async {
  if (!_isSecureUrl(url)) throw InstallError(L.pluginErrInvalidLink);
  final req = await http.getUrl(url);
  if (url.host == 'api.github.com') {
    req.headers.set('Accept', 'application/vnd.github+json');
  }
  final res = await req.close().timeout(const Duration(seconds: 30));
  if (res.statusCode == 404) {
    await res.drain<void>();
    return null;
  }
  if (res.statusCode == 403 && url.host == 'api.github.com') {
    await res.drain<void>();
    throw InstallError(L.pluginErrGithubRateLimit);
  }
  if (res.statusCode != 200) {
    await res.drain<void>();
    throw InstallError(L.pluginErrDownloadHttp(res.statusCode));
  }
  final out = BytesBuilder(copy: false);
  await for (final chunk in res.timeout(const Duration(seconds: 60))) {
    out.add(chunk);
    if (out.length > _maxBytes) throw InstallError(L.pluginErrTooLarge);
  }
  return out.takeBytes();
}

Future<Map<String, Object?>?> _json(
  HttpClient http,
  Uri url, {
  bool allow404 = false,
}) async {
  final bytes = await _tryGet(http, url);
  if (bytes == null) {
    if (allow404) return null;
    throw InstallError(L.pluginErrNotFoundUrl('$url'));
  }
  final j = jsonDecode(utf8.decode(bytes));
  return j is Map<String, Object?> ? j : null;
}

Future<void> _unzip(Uint8List bytes, String dest) async {
  final Archive a;
  try {
    a = ZipDecoder().decodeBytes(bytes);
  } catch (_) {
    throw InstallError(L.pluginErrInvalidZip);
  }
  var total = 0;
  if (a.files.length > _maxUnzippedFiles) {
    throw InstallError(L.pluginErrTooLarge);
  }
  for (final f in a.files) {
    if (f.isSymbolicLink) continue;
    final name = p.posix.normalize(f.name.replaceAll('\\', '/'));
    if (name.startsWith('/') || name.split('/').contains('..')) continue;
    final path = _inside(dest, name);
    if (path == null) continue;
    if (f.isFile) {
      total += f.size;
      if (total > _maxUnzippedBytes) throw InstallError(L.pluginErrTooLarge);
      await File(path).parent.create(recursive: true);
      await File(path).writeAsBytes(f.content);
    } else {
      await Directory(path).create(recursive: true);
    }
  }
}

/// Copies regular files and directories only. Symlinks are skipped: a plugin folder
/// with a link like `data -> ~/.ssh` would otherwise copy files from outside it
/// into the plugin directory, where the plugin can read them.
Future<void> _copyDir(String from, String to) async {
  await Directory(to).create(recursive: true);
  await for (final e in Directory(
    from,
  ).list(recursive: true, followLinks: false)) {
    final rel = p.relative(e.path, from: from);
    if (e is Directory) {
      await Directory(p.join(to, rel)).create(recursive: true);
    } else if (e is File) {
      await File(p.join(to, rel)).parent.create(recursive: true);
      await e.copy(p.join(to, rel));
    }
  }
}
