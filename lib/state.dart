import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:flutter/foundation.dart'
    show kDebugMode, kProfileMode, listEquals, visibleForTesting;
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, MethodChannel;
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'analytics.dart';
import 'atomic_file.dart';
import 'backup.dart';
import 'cover_color.dart';
import 'liked_store.dart';
import 'local_playlist_store.dart';
import 'data.dart';
import 'l10n/l10n.dart';
import 'library_pagination.dart';
import 'log.dart';
import 'lyrics/lyrics_models.dart' as lm;
import 'lyrics/lyrics_repository.dart' as lr;
import 'lyrics/lyrics_providers.dart' as lp;
import 'lyrics/lyrics_translation.dart' as lt;
import 'music/local/local_index.dart';
import 'music/local/local_source.dart';
import 'music/lrc.dart' as lrc;
import 'cache/audio_cache.dart';
import 'cache/image_cache.dart';
import 'cache/playlist_mutations.dart';
import 'cache/requests.dart';
import 'cache/swr.dart';
import 'comments.dart';
import 'mcp/config.dart';
import 'mcp/mcp_server.dart';
import 'music/autoeq.dart';
import 'music/models.dart' as m;
import 'music/eq.dart';
import 'music/player.dart';
import 'music/replay_gain.dart';
import 'music/scrobble.dart';
import 'music/source.dart';
import 'player_state_store.dart';
import 'playlog.dart';
import 'playlist_io.dart';
import 'plugin/cache_invalidation.dart';
import 'plugin/diagnostics.dart';
import 'plugin/installer.dart';
import 'plugin/locale.dart';
import 'plugin/manifest.dart';
import 'plugin/plugin_source.dart';
import 'plugin/ui_controller.dart';
import 'shortcut_config.dart';
import 'system.dart';
import 'system_volume.dart';
import 'theme.dart';
import 'ui.dart' show showToast;
import 'ui/scroll_restoration.dart';
import 'version.dart' show appVersion, compareVersions;
import 'web_sign_in.dart';

enum NpTab { lyrics, queue, similar, comments }

enum LyricMode { original, both, trans }

/// 主歌词字体：wide 是原来的宽体特粗，standard 是标准半粗。
/// 设置里没存或存了未知值时用 wide。
enum LyricFont { wide, standard }

enum RepeatMode { off, all, one }

/// Default tab opened when entering the Library page.
enum LibraryDefaultTab { songs, liked, albums, playlists }

/// Cache categories that can be cleared individually.
enum CacheCategory { images, audio, api, coverColors }

/// Current disk usage of each managed cache category, in bytes.
class CacheSizes {
  const CacheSizes({
    required this.api,
    required this.images,
    required this.audio,
    required this.coverColors,
  });

  final int api;
  final int images;
  final int audio;
  final int coverColors;

  int get total => api + images + audio + coverColors;

  int operator [](CacheCategory c) => switch (c) {
    CacheCategory.images => images,
    CacheCategory.audio => audio,
    CacheCategory.api => api,
    CacheCategory.coverColors => coverColors,
  };

  int sumOf(Iterable<CacheCategory> categories) =>
      categories.fold(0, (sum, c) => sum + this[c]);
}

/// [AppState.syncLocalPlugin] 的结果状态。
enum LocalSyncStatus { synced, needsReview, missingSource }

/// [AppState.syncLocalPlugin] 返回的结果。
class LocalSyncResult {
  const LocalSyncResult._(this.status, {this.package, this.version = ''});
  const LocalSyncResult.synced(String version)
    : this._(LocalSyncStatus.synced, version: version);
  const LocalSyncResult.needsReview(PluginPackage package)
    : this._(LocalSyncStatus.needsReview, package: package);
  const LocalSyncResult.missingSource() : this._(LocalSyncStatus.missingSource);

  final LocalSyncStatus status;
  final PluginPackage? package;
  final String version;
}

/// 整个界面的状态：路由、音乐来源、播放器、设置。
class AppState extends ChangeNotifier {
  AppState() {
    ImageDiskCache.instance.setDir(p.join(_cacheRoot, 'images'));
    ImageDiskCache.instance.maxBytes = _cacheLimitBytes;
    final coverColorsPath = p.join(_cacheRoot, 'cover_colors.json');
    if (CoverColors.instance.diskPath != null &&
        CoverColors.instance.diskPath != coverColorsPath) {
      CoverColors.instance.initDiskCache(coverColorsPath);
    }
    // 启动后过一会儿看看磁盘缓存有没有超过上限或过期
    _trimTimer = Timer(const Duration(seconds: 20), () {
      trimCaches().ignore();
    });
    // 旧版只存首页、发现页的 page-cache，已经由 cache/api 取代
    Directory(p.join(supportDir(), 'page-cache'))
        .delete(recursive: true)
        .then((_) {}, onError: (_) {});
    liked.addAll(_loadLiked());
    playEvents.addAll(_loadPlaylog());
    localPlaylists.addAll(_loadLocalPlaylists());
    _syncLocalSavedPlaylists();
    audioDeviceApplier = _applyAudioDeviceAfterRestore;
    _restorePlayer();
    _loadSearchHistory();
    pos.addListener(_savePlayerSoon);
  }

  Timer? _trimTimer;

  @override
  void notifyListeners() {
    super.notifyListeners();
    if (_playerStructureDirty) {
      _playerStructureDirty = false;
      _savePlayer();
    }
    _trackPage();
  }

  // ───── 匿名统计 ─────
  String _trackedPage = '';

  /// 换了页面（或正在播放的标签）就记一次；只记页面种类，不带 id 和参数。
  void _trackPage() {
    final page = npOpen ? '/now-playing/${npTab.name}' : pageKind(path);
    if (page == _trackedPage) return;
    _trackedPage = page;
    Analytics.instance.event('page_open', {'app_page': page});
  }

  /// `/album/@源/id` → `/album`，`/library/albums` 保留第二段。
  static String pageKind(String path) {
    final s = path.split('?').first.split('/').where((x) => x.isNotEmpty);
    if (s.isEmpty) return '/';
    return s.first == 'library' && s.length > 1
        ? '/library/${s.elementAt(1)}'
        : '/${s.first}';
  }

  /// 每天随 app_active 发一次：设置偏好和装了哪些插件。
  List<AnalyticsEvent> analyticsSnapshot() => [
    (
      'settings_state',
      {
        'ui_language': lang,
        'music_source': sourceId,
        'mini_lyric': '$miniLyric',
        'minimize_to_tray': '$tray',
        'mcp_enabled': '${mcpConfig.enabled}',
        'plugin_count': plugins.length + disabledPlugins.length,
      },
    ),
    for (final s in plugins)
      (
        'plugin_state',
        {
          'plugin_id': s.id,
          'plugin_version': s.info.version,
          'plugin_enabled': 'true',
        },
      ),
    for (final m in disabledPlugins.values)
      (
        'plugin_state',
        {
          'plugin_id': m.id,
          'plugin_version': m.info.version,
          'plugin_enabled': 'false',
        },
      ),
  ];

  // ───── 路由 ─────
  // 调试用：--dart-define=ROUTE=/search 直接打开某页，NP=lyrics|queue|similar 打开正在播放，TRACK=n 选队列第 n 首
  // 启动页：有首页进首页，否则进发现，再否则进音乐库。插件加载完才知道，
  // 先用上次算出来的，加载完再改（用户还没点别处时）。
  final List<String> _stack = [
    _initialStartPath(),
    if (const String.fromEnvironment('ROUTE').isNotEmpty)
      const String.fromEnvironment('ROUTE'),
  ];
  String get path => _stack.last;
  bool get canBack => _stack.length > 1;
  int navSerial = 0; // 每次跳转加一，用来驱动页面切换动画
  bool navBack = false;

  /// 后退过的页面，⌘] 前进用；跳到新页面时清空。
  final List<String> _forward = [];
  bool get canForward => _forward.isNotEmpty;

  void go(String p) {
    if (path == p) return;
    _forward.clear();
    _stack.add(p);
    navSerial++;
    navBack = false;
    _refreshLibraryIfShown();
    notifyListeners();
  }

  void replace(String p) {
    if (path == p) return;
    _stack[_stack.length - 1] = p;
    navSerial++;
    navBack = false;
    _refreshLibraryIfShown();
    notifyListeners();
  }

  void back() {
    if (!canBack) return;
    _forward.add(_stack.removeLast());
    navSerial++;
    navBack = true;
    _refreshLibraryIfShown();
    notifyListeners();
  }

  void forward() {
    if (!canForward) return;
    _stack.add(_forward.removeLast());
    navSerial++;
    navBack = false;
    _refreshLibraryIfShown();
    notifyListeners();
  }

  /// 侧边栏第 [i] 个页面（0 首页、1 发现、2 音乐库、3 搜索），和侧边栏按钮去同一个地方。
  /// 当前源没有首页或发现（本地模式两个都没有）时去音乐库。
  void goTab(int i) => go(switch (i) {
    0 when !hasHome => defaultLibraryPath,
    1 when !hasDiscover => defaultLibraryPath,
    0 => '/home',
    1 => '/discover',
    2 => defaultLibraryPath,
    _ => '/search',
  });

  /// 侧边栏上显示的一级页面（goTab 的序号）。⌘1～4 按这个顺序。
  List<int> get visibleTabs => [if (hasHome) 0, if (hasDiscover) 1, 2, 3];

  /// 当前源有没有首页（插件提供 home）。本地音乐没有；插件还在加载时
  /// 先当作有（显示骨架），加载完再看插件给不给。
  bool get hasHome => _hasTab(Op.home);

  /// 当前源有没有发现页（插件提供 browse）。规则同 [hasHome]。
  bool get hasDiscover => _hasTab(Op.browse);

  bool _hasTab(String op) {
    if (localMode) return false;
    final s = remote ? sources[sourceId] : null;
    return s == null ? !pluginsLoaded : s.can(op);
  }

  /// 换源后回到新源的起始页（首页、发现或音乐库），前后历史都清掉（是上一个源的页面）。
  /// 在设置里换的就留在设置，后退回到起始页。
  void _resetToStart() {
    final start = _startPath;
    final cur = path;
    _stack
      ..clear()
      ..addAll([start, if (cur.startsWith('/settings')) cur]);
    _forward.clear();
    navSerial++;
    navBack = false;
  }

  /// 换了源以后还停在它没有的首页或发现：换到音乐库。
  void _leaveMissingTabs() {
    if ((path == '/home' && !hasHome) ||
        (path == '/discover' && !hasDiscover)) {
      replace(defaultLibraryPath);
    }
  }

  /// ⌘F：去搜索页并让搜索框获得焦点（已经在搜索页也会重新聚焦）。
  final ValueNotifier<int> searchFocus = ValueNotifier(0);
  final ValueNotifier<int> searchRequest = ValueNotifier(0);
  void focusSearch() {
    go('/search');
    searchFocus.value++;
  }

  /// Set by the command palette to prefill the next/active search page.
  String? pendingSearchQuery;

  void searchFor(String query) {
    final q = query.trim();
    if (q.isEmpty) return;
    pendingSearchQuery = q;
    searchRequest.value++;
    closeCommandPalette();
    go('/search');
    searchFocus.value++;
  }

  // ───── 正在播放 ─────
  bool npOpen = const String.fromEnvironment('NP').isNotEmpty;
  NpTab npTab = NpTab.values.firstWhere(
    (t) => t.name == const String.fromEnvironment('NP'),
    orElse: () => NpTab.lyrics,
  );
  LyricMode lyricMode = LyricMode.values.firstWhere(
    (m) => m.name == _prefs()['lyricMode'],
    orElse: () => LyricMode.both,
  );

  void setLyricMode(LyricMode mode) {
    lyricMode = mode;
    _savePrefs({'lyricMode': mode.name});
    notifyListeners();
  }

  LyricFont lyricFont = _prefs()['lyricFont'] == LyricFont.standard.name
      ? LyricFont.standard
      : LyricFont.wide;

  void setLyricFont(LyricFont font) {
    lyricFont = font;
    _savePrefs({'lyricFont': font.name});
    notifyListeners();
  }

  /// Inline romanization under the main lyric line (off by default).
  bool showRomanization = _prefs()['showRomanization'] == true;

  /// 音乐库是否显示「文件夹」页签（仅本地音乐）。默认关闭。
  bool showLibraryFolders = _prefs()['showLibraryFolders'] == true;

  void setShowLibraryFolders(bool v) {
    showLibraryFolders = v;
    _savePrefs({'showLibraryFolders': v});
    notifyListeners();
  }

  void setShowRomanization(bool v) {
    showRomanization = v;
    _savePrefs({'showRomanization': v});
    notifyListeners();
  }

  // ───── Opt-in lyric providers (default OFF) ─────
  List<String> lyricsExtraProviders = [
    for (final x in (_prefs()['lyricsExtraProviders'] as List? ?? const []))
      if (x is String &&
          (x == lp.geniusProviderId || x == lp.biniLyricsProviderId))
        x,
  ];

  bool extraLyricsProviderEnabled(String id) =>
      lyricsExtraProviders.contains(id);

  void setExtraLyricsProvider(String id, bool on) {
    if (id != lp.geniusProviderId && id != lp.biniLyricsProviderId) return;
    final next = [...lyricsExtraProviders];
    if (on) {
      if (!next.contains(id)) next.add(id);
    } else {
      next.remove(id);
    }
    if (next.length == lyricsExtraProviders.length &&
        next.every(lyricsExtraProviders.contains)) {
      return;
    }
    lyricsExtraProviders = next;
    _savePrefs({'lyricsExtraProviders': next});
    notifyListeners();
  }

  // ───── Lyric translation (opt-in, default OFF) ─────
  bool lyricsTranslation = _prefs()['lyricsTranslation'] == true;
  String lyricsTranslationLang =
      _prefs()['lyricsTranslationLang'] as String? ?? '';

  String get effectiveLyricsTranslationLang {
    if (lt.lyricsTranslationTargets.contains(lyricsTranslationLang)) {
      return lyricsTranslationLang;
    }
    return lt.lyricsTranslationCodeForAppLang(lang == 'system' ? 'en' : lang);
  }

  @visibleForTesting
  static Future<List<LyricLine>?> Function(
    List<LyricLine> lines,
    String targetLang,
  )?
  lyricsTranslatorOverride;

  void setLyricsTranslation(bool on) {
    if (lyricsTranslation == on) return;
    lyricsTranslation = on;
    _savePrefs({'lyricsTranslation': on});
    notifyListeners();
    if (on) {
      final t = track;
      if (_lyricsBase.isNotEmpty && _lyricsKey == t.key) {
        unawaited(_applyLyricsTranslation(t, _lyricsBase));
      }
    } else {
      _lyricsTranslationGen++;
      if (_lyricsKey == track.key) _lyrics = _lyricsBase;
      notifyListeners();
    }
  }

  void setLyricsTranslationLang(String code) {
    if (!lt.lyricsTranslationTargets.contains(code)) return;
    if (lyricsTranslationLang == code) return;
    lyricsTranslationLang = code;
    _savePrefs({'lyricsTranslationLang': code});
    notifyListeners();
    if (lyricsTranslation) {
      final t = track;
      if (_lyricsBase.isNotEmpty && _lyricsKey == t.key) {
        unawaited(_applyLyricsTranslation(t, _lyricsBase));
      }
    }
  }

  // ───── Karaoke scale + lyric auto-hide controls ─────
  static double _lyricTextScaleOf(Object? raw) {
    final v = raw is num ? raw.toDouble() : 1.0;
    if (!v.isFinite) return 1.0;
    return ((v * 10).round() / 10).clamp(0.8, 1.6).toDouble();
  }

  double lyricTextScale = _lyricTextScaleOf(_prefs()['lyricTextScale']);

  void setLyricTextScale(double v) {
    final next = _lyricTextScaleOf(v);
    if (next == lyricTextScale) return;
    lyricTextScale = next;
    _savePrefs({'lyricTextScale': next});
    notifyListeners();
  }

  bool lyricAutoHide = _prefs()['lyricAutoHide'] == true;

  void setLyricAutoHide(bool v) {
    if (lyricAutoHide == v) return;
    lyricAutoHide = v;
    _savePrefs({'lyricAutoHide': v});
    notifyListeners();
  }

  /// App-wide reduce-motion preference (OR-ed with the OS setting in main).
  bool reduceMotion = _prefs()['reduceMotion'] == true;

  void setReduceMotion(bool v) {
    if (reduceMotion == v) return;
    reduceMotion = v;
    _savePrefs({'reduceMotion': v});
    notifyListeners();
  }

  // ───── Command palette ─────
  bool commandPaletteOpen = false;

  void openCommandPalette() {
    if (commandPaletteOpen) return;
    commandPaletteOpen = true;
    notifyListeners();
  }

  void closeCommandPalette() {
    if (!commandPaletteOpen) return;
    commandPaletteOpen = false;
    notifyListeners();
  }

  final ValueNotifier<int> songsFilterFocus = ValueNotifier(0);

  void focusSongsFilter() {
    closeCommandPalette();
    go('/library/songs');
    // Defer until the Library page (re)mounts and attaches its listener.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      songsFilterFocus.value++;
    });
  }

  /// 用户选中的独立歌词提供者插件 id；空表示原有歌词（默认，永不自动选）。
  String lyricsProvider = _prefs()['lyricsProvider'] as String? ?? '';

  /// 导出了 lookupLyrics 的插件。
  List<PluginSource> get lyricsProviderPlugins => [
    for (final s in plugins)
      if (s.can(Op.lookupLyrics)) s,
  ];

  PluginSource? _selectedLyricsProvider() {
    if (lyricsProvider.isEmpty) return null;
    for (final s in plugins) {
      if (s.id == lyricsProvider &&
          s.can(Op.lookupLyrics) &&
          s.stopped == null) {
        return s;
      }
    }
    return null;
  }

  /// 选歌词来源：保存后重取当前歌曲的歌词，不动播放进度。
  void setLyricsProvider(String id) {
    if (lyricsProvider == id) return;
    lyricsProvider = id;
    _savePrefs({'lyricsProvider': id});
    notifyListeners();
    _loadLyrics(track, force: true);
  }

  void openNowPlaying([NpTab? tab]) {
    if (tab != null) npTab = tab;
    npOpen = true;
    notifyListeners();
  }

  void closeNowPlaying() {
    npOpen = false;
    notifyListeners();
  }

  void setNpTab(NpTab t) {
    npTab = t;
    notifyListeners();
  }

  // ───── 音乐来源 ─────
  final Sources sources = Sources();
  LocalSource? local;

  /// 本地专辑（书架用）。
  List<Album> libraryAlbums = const [];
  final Map<String, List<Track>> _albumTracks = {};

  bool get hasLibrary => (local?.trackCount ?? 0) > 0;
  Album? albumOf(String id) {
    final remote = _remoteAlbums.remove(id);
    if (remote != null) {
      _remoteAlbums[id] = remote;
      return remote;
    }
    return libraryAlbums.where((a) => a.id == id).firstOrNull;
  }

  /// 专辑的曲目；没加载过的返回 null。
  List<Track>? albumTracks(String id) => _albumTracks[id];

  /// 专辑页路由。真实专辑的 id 里可能有 / 等字符，要编码。插件的专辑
  /// （id 是 `@源/id`）去插件专辑页，没加载过曲目也能打开。
  static String albumRoute(String id) {
    final i = id.indexOf('/');
    if (id.startsWith('@') && i > 1) {
      return remoteRoute('album', id.substring(1, i), id.substring(i + 1));
    }
    return '/album/${Uri.encodeComponent(id)}';
  }

  static String get _home => homeDir;

  /// 默认扫描的文件夹：~/Music 和 ~/Documents/Music（存在的那些）。
  /// 也可以用 --dart-define=MUSIC_DIRS=/a:/b 指定（Windows 上用 ; 分隔）。
  static List<String> defaultMusicFolders() {
    const env = String.fromEnvironment('MUSIC_DIRS');
    final dirs = env.isNotEmpty
        ? env.split(Platform.isWindows ? ';' : ':')
        : [p.join(_home, 'Music'), p.join(_home, 'Documents', 'Music')];
    return dirs.where((d) => Directory(d).existsSync()).toList();
  }

  /// `flutter test` 下的数据目录：每个测试进程一个临时目录。否则测试里的
  /// AppState 会读写用户真实的 prefs.json、player.json（比如把当前源改成测试用的假源）。
  static final String? _testRoot =
      Platform.environment['FLUTTER_TEST'] == 'true'
      ? Directory.systemTemp.createTempSync('ypm_test_').path
      : null;

  /// debug/profile 构建下应用数据与缓存目录的后缀，让开发用的二进制永远
  /// 不碰已安装发行版的数据。原生侧同步实现：native/app_dir_name.h，按构建
  /// 模式注入（macOS 用 Xcode 工程的 SWIFT_ACTIVE_COMPILATION_CONDITIONS，
  /// Linux 和 Windows 用 CMake 的 `$<CONFIG:Debug|Profile>`）。
  static String get _appDirName =>
      kDebugMode || kProfileMode ? 'YesPlayMusic-dev' : 'YesPlayMusic';

  static String _cacheDir() {
    if (_testRoot case final t?) return p.join(t, 'cache');
    final env = Platform.environment;
    if (Platform.isMacOS && _home.isNotEmpty) {
      return p.join(_home, 'Library', 'Caches', _appDirName);
    }
    if (Platform.isWindows && (env['LOCALAPPDATA'] ?? '').isNotEmpty) {
      return p.join(env['LOCALAPPDATA']!, _appDirName, 'Cache');
    }
    if (Platform.isLinux && _home.isNotEmpty) {
      final xdg = env['XDG_CACHE_HOME'] ?? '';
      return p.join(
        xdg.isNotEmpty ? xdg : p.join(_home, '.cache'),
        _appDirName,
      );
    }
    return p.join(Directory.systemTemp.path, _appDirName);
  }

  /// 正在扫描本地音乐。扫描期间音乐库为空也不显示空状态，免得启动时闪一下。
  bool scanning = false;

  /// 正在进行的扫描已经读了多少个文件。
  int scanProgress = 0;

  /// 上一次扫描因为读不了或没有响应而跳过的音乐文件夹。
  List<String> unreadableFolders = const [];

  /// 每次 [loadLibrary] 都会加一；编号过期的扫描会丢弃自己的结果。
  int _scanGen = 0;
  LocalSource? _scanSrc;

  /// 本会话里是否已经完成过一次 [musicFolders] 的磁盘同步。
  bool _localSynced = false;

  /// 启动时处于插件模式、把首次本地扫描推迟到进入本地模式后再做时置位。
  bool _localDeferred = false;

  static String _localIndexPath() => p.join(supportDir(), 'local_index.json');

  /// 本地音乐要扫描的文件夹，存在 prefs 里；没设置过时用 [defaultMusicFolders]。
  late List<String> musicFolders = [
    for (final x
        in (_prefs()['musicFolders'] as List?) ?? defaultMusicFolders())
      '$x',
  ];

  /// Library-only exclusions (local source): scanner skips excluded folders;
  /// hidden tracks are filtered from library surfaces, while playlists/queue
  /// keep resolving them.
  List<String> excludedFolders = [
    for (final x in (_prefs()['excludedFolders'] as List? ?? const []))
      if (x is String && x.trim().isNotEmpty) p.normalize(x),
  ];
  List<String> hiddenTracks = [
    for (final x in (_prefs()['hiddenTracks'] as List? ?? const []))
      if (x is String && x.isNotEmpty) x,
  ];

  Set<String> get _hiddenLocalPaths => {
    for (final k in hiddenTracks)
      if (k.startsWith('local:')) k.substring(6),
  };

  LocalSource _newLocalSource(List<String> folders) => LocalSource(
    folders: folders,
    cacheDir: _cacheDir(),
    hiddenPaths: _hiddenLocalPaths,
    excludedFolders: excludedFolders,
  );

  bool isFolderExcluded(String path) {
    final n = p.normalize(path);
    return excludedFolders.any((f) => f == n);
  }

  void _refreshLocalFilter() {
    final l = local;
    if (l != null) {
      l.hiddenPaths = _hiddenLocalPaths;
      l.excludedFolders = excludedFolders;
      libraryAlbums = _buildLocalShelf(l);
    }
    _libraries.remove('local');
    notifyListeners();
  }

  Future<void> setFolderExcluded(String path, bool excluded) async {
    final n = p.normalize(path);
    final next = [...excludedFolders]..removeWhere((f) => f == n);
    if (excluded) next.add(n);
    if (next.length == excludedFolders.length &&
        next.every(excludedFolders.contains)) {
      return;
    }
    excludedFolders = next;
    _savePrefs({'excludedFolders': excludedFolders});
    _refreshLocalFilter();
  }

  void hideTrack(Track t) {
    final r = t.ref;
    if (r == null || r.source != 'local') return;
    if (hiddenTracks.contains(t.key)) return;
    hiddenTracks = [...hiddenTracks, t.key];
    _savePrefs({'hiddenTracks': hiddenTracks});
    _refreshLocalFilter();
  }

  void unhideTrack(String key) {
    if (!hiddenTracks.contains(key)) return;
    hiddenTracks = hiddenTracks.where((k) => k != key).toList();
    _savePrefs({'hiddenTracks': hiddenTracks});
    _refreshLocalFilter();
  }

  String hiddenTrackLabel(String key) {
    final l = local;
    if (l != null && key.startsWith('local:')) {
      final path = key.substring(6);
      for (final e in l.entries) {
        if (e.path == path) return e.title;
      }
    }
    return key;
  }

  /// 启动时先从磁盘缓存水合本地音乐库，再仅在本地模式处于激活状态时跑增量扫描
  /// （插件模式则推迟磁盘扫描，等需要时再做）。
  Future<void> initLocalLibrary() async {
    hydrateLocalLibrary();
    if (localMode) {
      _localDeferred = false;
      await loadLibrary();
    } else {
      _localDeferred = true;
    }
  }

  /// 同步地从 `local_index.json` 填充 [local] 和书架（如果存在）。
  @visibleForTesting
  void hydrateLocalLibrary() {
    if (local != null || musicFolders.isEmpty) return;
    final cached = loadLocalIndex(_localIndexPath());
    if (cached.isEmpty) return;
    final src = _newLocalSource(musicFolders)..hydrate(cached);
    if (src.trackCount == 0) return;
    local = src;
    sources.add(src);
    final out = _buildLocalShelf(src);
    libraryAlbums = out;
    _libraries.remove('local');
    if (out.isNotEmpty && !out.any((a) => a.id == shelfId)) {
      shelfId = out.first.id;
    }
    notifyListeners();
    unawaited(CoverColors.instance.preload(out.map((a) => a.cover)));
  }

  /// 加一个音乐文件夹并做增量扫描。已经在列表里（或在已有文件夹里面）就不加。
  Future<void> addMusicFolder(String dir) async {
    dir = p.normalize(dir);
    if (musicFolders.any((f) => f == dir || p.isWithin(f, dir))) {
      showToast(L.sourceFolderAlreadyScanned);
      return;
    }
    // 新加的文件夹包含了已有的，就把已有的去掉
    musicFolders = [...musicFolders.where((f) => !p.isWithin(dir, f)), dir];
    _savePrefs({'musicFolders': musicFolders});
    if (await loadLibrary() && !hasLibrary) showToast(L.sourceNoMusicFound);
  }

  Future<void> removeMusicFolder(String dir) async {
    musicFolders = musicFolders.where((f) => f != dir).toList();
    _savePrefs({'musicFolders': musicFolders});
    await loadLibrary();
  }

  /// 手动「重新扫描」：强制完整重读标签与封面，扫完还是空的就提示一下。
  Future<void> rescanLibrary() async {
    if (await loadLibrary(forceFull: true) && !hasLibrary) {
      showToast(L.sourceNoMusicFound);
    }
  }

  /// 停止正在进行的扫描；音乐库保留扫描前的内容。
  void cancelScan() => _scanSrc?.cancelScan();

  /// 扫描本地音乐，生成书架；有歌时把播放队列换成第一张专辑（不自动播放）。
  /// 新的调用会取代正在进行的扫描。扫描被取消或被取代时返回 false。
  Future<bool> loadLibrary({
    List<String>? folders,
    bool forceFull = false,
  }) async {
    final gen = ++_scanGen;
    _scanSrc?.cancelScan();
    scanning = true;
    scanProgress = 0;
    notifyListeners();
    try {
      return await _scanLocal(folders, gen, forceFull: forceFull);
    } on ScanCancelled {
      return false;
    } finally {
      if (gen == _scanGen) {
        _scanSrc = null;
        scanning = false;
        notifyListeners();
      }
    }
  }

  List<Album> _buildLocalShelf(LocalSource src) {
    final found = src.albums;
    final out = <Album>[];
    _albumTracks.clear();
    for (final a in found) {
      final tracks = src.tracksOfAlbum(a.id);
      _albumTracks[a.id] = tracks.map(Track.of).toList();
      out.add(
        Album(
          id: a.id,
          title: a.name,
          artist: a.artists.map((x) => x.name).join(', '),
          artistImage: a.artists.firstOrNull?.imageUrl ?? '',
          cover: a.imageUrl,
          year: a.year ?? 0,
          added: DateTime.tryParse(a.added)?.toLocal(),
          released: DateTime.tryParse(a.released),
          copyright: a.copyright,
          contentRating: a.contentRating,
          // 书脊宽度随曲目数变化，和设计稿的 42~64 区间一致
          spine: 42 + tracks.length.clamp(0, 22).toDouble(),
        ),
      );
    }
    out.sort((a, b) {
      final c = a.artist.toLowerCase().compareTo(b.artist.toLowerCase());
      return c != 0 ? c : a.year.compareTo(b.year);
    });
    return out;
  }

  Future<bool> _scanLocal(
    List<String>? folders,
    int gen, {
    bool forceFull = false,
  }) async {
    final customFolders = folders != null;
    final targetFolders = folders ?? musicFolders;
    final prevEntries = (local != null && local!.entries.isNotEmpty)
        ? local!.entries
        : (customFolders
              ? const <LocalEntry>[]
              : loadLocalIndex(_localIndexPath()));
    final src = _newLocalSource(targetFolders);
    _scanSrc = src;
    final sinceNotify = Stopwatch()..start();
    await src.scan(
      cached: prevEntries,
      forceFull: forceFull,
      onProgress: (n) {
        scanProgress = n;
        // 每个文件都重建界面太浪费，200ms 通知一次。
        if (sinceNotify.elapsedMilliseconds >= 200) {
          sinceNotify.reset();
          notifyListeners();
        }
      },
    );
    if (gen != _scanGen) return false;
    if (!customFolders) _localSynced = true;

    final entriesUnchanged =
        local != null && sameLocalEntries(local!.entries, src.entries);
    if (!customFolders &&
        (forceFull ||
            !sameLocalEntries(prevEntries, src.entries) ||
            !File(_localIndexPath()).existsSync())) {
      try {
        saveLocalIndex(_localIndexPath(), src.entries);
      } catch (e) {
        debugPrint('local_index: $e');
      }
    }

    final unreadableUnchanged = listEquals(unreadableFolders, src.unreadable);
    unreadableFolders = src.unreadable;
    if (src.unreadable.isNotEmpty) {
      showToast(L.sourceFoldersUnreadable(src.unreadable.length));
    }

    // 增量扫描后什么都没变：保留已水合的书架，不重建界面。
    if (!forceFull && entriesUnchanged && unreadableUnchanged) {
      return true;
    }

    if (local != null) await sources.remove(local!.id);
    local = src;
    sources.add(src);
    final lyricsPrefix = '${src.id}/lyrics/';
    _direct.removeWhere((key, _) => key.startsWith(lyricsPrefix));
    _directInflight.removeWhere((key, _) => key.startsWith(lyricsPrefix));
    final current = track;
    final ref = current.ref;
    if (ref != null &&
        ref.source == src.id &&
        !src.unreadable.any((folder) => p.isWithin(folder, ref.id))) {
      _lyricsKey = null;
      unawaited(_loadLyrics(current));
    }

    final out = _buildLocalShelf(src);
    if (gen != _scanGen) return false;
    libraryAlbums = out;
    _libraries.remove('local');
    await CoverColors.instance.preload(out.map((a) => a.cover));

    if (out.isNotEmpty) {
      if (!out.any((a) => a.id == shelfId)) shelfId = out.first.id;
    }
    notifyListeners();
    return true;
  }

  // ───── 插件 ─────
  // 插件由第三方提供，应用本身不带任何插件。每个插件是 plugins/<id>/ 下的一个目录。

  /// 已加载的插件。
  List<PluginSource> plugins = const [];

  final PluginDiagnosticsStore _pluginDiagnostics = PluginDiagnosticsStore();

  PluginDiagnostics pluginDiagnostics(String dir) => _pluginDiagnostics[dir];

  PluginDiagnostics? existingPluginDiagnostics(String dir) =>
      _pluginDiagnostics.existing(dir);

  void _pluginConsole(String dir, String level, String message) {
    pluginDiagnostics(dir).console(level, message);
    debugPrint('[plugin ${p.basename(dir)}] $level: $message');
  }

  void _instrumentPlugin(PluginSource s) {
    s.onLog = (level, message) => _pluginConsole(s.dir, level, message);
    s.onTrace = pluginDiagnostics(s.dir).call;
  }

  /// Serialized UI requested by plugins (host.ui). Owned here so plugin
  /// lifecycle cleanup and the Shell dialog layer share the same state.
  final pluginUi = PluginUiController();

  void _closePluginUiForId(String id) {
    for (final s in plugins) {
      if (s.id == id) pluginUi.closePlugin(s);
    }
  }

  /// 设置里选的源，插件还没加载完时也有。
  String get chosenSource => _sourceId;

  /// 选中的插件源还在等第一次加载插件完成。
  bool get pendingPluginSource =>
      !pluginsLoaded &&
      chosenSource != 'local' &&
      sources[chosenSource] == null;

  /// 界面上代表的源：等第一次加载插件完成时是 [chosenSource]，否则是 [sourceId]（会退回 `'local'`）。
  String get effectiveSourceId => pendingPluginSource ? chosenSource : sourceId;

  /// 本地模式：当前源是本地音乐（插件还在加载时按设置里选的算）。
  /// 没有首页和发现。
  bool get localMode => effectiveSourceId == 'local';

  /// 第一次加载插件结束了（之前插件的页面先显示骨架）。
  bool pluginsLoaded = false;

  /// 当前源的起始页：有首页去首页，否则发现，再否则音乐库。
  String get _startPath {
    final s = remote ? sources[sourceId] : null;
    return s != null && s.can(Op.home)
        ? '/home'
        : s != null && s.can(Op.browse)
        ? '/discover'
        : defaultLibraryPath;
  }

  void _pickStart() {
    final start = _startPath;
    _savePrefs({'start': start});
    if (_stack.length == 1 && _stack.first != start) _stack[0] = start;
  }

  // 每个源的首页上次有哪些区块（「样式:数量」），加载时照着画骨架，内容到了布局不跳。
  final Map<String, List<String>> _homeLayouts = {
    for (final e in ((_prefs()['homeLayout'] as Map?) ?? const {}).entries)
      '${e.key}': [for (final x in e.value as List) '$x'],
  };

  List<String> homeLayout(String key) =>
      _homeLayouts[key] ??
      (key.endsWith('/discover')
          ? const ['shelf:14', 'songs:12']
          : const ['modes:5', 'shelf:10', 'songs:12']);

  /// 记过的布局；没记过是 null（不给默认的）。
  List<String>? savedHomeLayout(String key) => _homeLayouts[key];

  void rememberHomeLayout(String source, List<String> layout) {
    if (listEquals(_homeLayouts[source], layout)) return;
    _homeLayouts[source] = layout;
    _savePrefs({'homeLayout': _homeLayouts});
  }

  /// 没能加载的插件：目录 → 原因。
  Map<String, String> pluginErrors = const {};

  /// 应用数据目录：macOS 上是 ~/Library/Application Support/YesPlayMusic。
  /// debug/profile 构建走带 `-dev` 后缀的 [_appDirName]，开发版与发行版的数据
  /// 互不干扰；发行版行为不变。
  static String supportDir() {
    if (_testRoot case final t?) return p.join(t, 'support');
    if (Platform.isMacOS) {
      return p.join(_home, 'Library', 'Application Support', _appDirName);
    }
    if (Platform.isWindows) {
      return p.join(Platform.environment['APPDATA'] ?? _home, _appDirName);
    }
    final xdg = Platform.environment['XDG_DATA_HOME'] ?? '';
    return p.join(
      xdg.isNotEmpty ? xdg : p.join(_home, '.local', 'share'),
      _appDirName,
    );
  }

  static String pluginsDir() => p.join(supportDir(), 'plugins');

  PluginAsk? _pluginAsk;
  PluginClosing? _pluginClosing;

  /// （重新）加载插件目录里的所有插件。
  Future<void> loadPlugins() async {
    _pluginGen++;
    for (final s in plugins) {
      _bumpPlaybackGen(s.id);
      pluginDiagnostics(s.dir).lifecycle('reload', 'Stopped for reload');
      await sources.remove(s.id);
    }
    Directory(pluginsDir()).createSync(recursive: true);
    if (!pluginsLoaded) {
      await cleanupPluginTempDirs(pluginsDir());
    }
    PluginSource.onClosing = _pluginClosing = (plugin) =>
        pluginUi.closePlugin(plugin);
    PluginSource.onAsk = _pluginAsk = (plugin, op, args) => switch (op) {
      'webSignIn' => webSignIn(args),
      'signInPrompt' => _signInPrompted(plugin, args),
      'cache.invalidate' => _pluginCacheInvalidate(plugin, args),
      'player.current' => _playerAsk(plugin, 'state'),
      'player.lyrics' => _playerAsk(plugin, 'lyrics'),
      'player.play' => _playerControl(plugin, true),
      'player.pause' => _playerControl(plugin, false),
      'ui.toast' => Future.value(_pluginToast(plugin, args)),
      'ui.dialog' => _pluginDialog(plugin, args),
      _ => throw StateError('$op is not available'),
    };
    // 插件跟应用界面语言走（host.language()、host.t() 和插件报错文案）
    clearPluginLocaleCache();
    PluginSource.language = bcp47Of(currentLocale);
    onGlobalLocaleChanged ??= (loc) {
      final tag = bcp47Of(loc);
      if (tag == PluginSource.language) return;
      PluginSource.language = tag;
      for (final s in plugins) {
        s.setLanguage(tag);
      }
      _scheduleRefresh(Duration.zero);
      _notifySoon();
    };
    final failed = <String, String>{};
    final failedDetails = <String, String>{};
    final skipped = <String, PluginManifest>{};
    final list = await startPlugins(
      pluginsDir(),
      dataRoot: p.join(supportDir(), 'plugin-data'),
      allowPrograms: allowPrograms,
      disabled: _disabledIds,
      skipped: skipped,
      failed: failed,
      failedDetails: failedDetails,
      onLog: _pluginConsole,
    );
    for (final s in list.toList()) {
      s.onStopped = _pluginStopped;
      try {
        sources.add(s);
        _instrumentPlugin(s);
        pluginDiagnostics(s.dir).lifecycle('loaded', 'Loaded');
      } on StateError {
        list.remove(s);
        failed[s.dir] = L.pluginErrIdTaken(s.id);
        await s.close();
      }
    }
    for (final e in failed.entries) {
      pluginDiagnostics(e.key)
          .lifecycle('loadFailed', e.value, detail: failedDetails[e.key] ?? '');
    }
    plugins = list;
    // 启动期间界面语言可能刚同步过来，再发一次（没变时插件那边忽略）
    for (final s in list) {
      s.setLanguage(PluginSource.language);
    }
    pluginErrors = failed;
    disabledPlugins = skipped;
    if (!pluginsLoaded) {
      pluginsLoaded = true;
      _pickStart();
      _schedulePluginUpdates();
      if (localMode && _localDeferred && !_localSynced && !scanning) {
        _localDeferred = false;
        unawaited(loadLibrary());
      }
    }
    _leaveMissingTabs();
    _direct.clear();
    _scheduleRefresh(const Duration(seconds: 1));
    _libraries.removeWhere((k, _) => k != 'local');
    accounts.clear();
    notifyListeners();
    for (final s in list) {
      if (s.can(Op.account)) _refreshAccount(s);
    }
    // 上次放的歌是插件的：插件到了才知道喜欢没有、才取得到歌词
    final last = track.ref;
    if (hasQueue && last != null && last.source != 'local') {
      checkLiked([track]);
      if (_lyrics.isEmpty) _loadLyrics(track);
    }
  }

  /// 每次 loadPlugins 加一：自动重启途中整体重新加载过，重启出来的就作废。
  int _pluginGen = 0;

  /// 插件目录 → 上次自动重启的时间。
  final _pluginRestarts = <String, DateTime>{};

  /// 插件运行中途停掉（死循环、内存用尽、进程崩溃）：先自动重启一次；
  /// 60 秒内又停掉就移到设置页的失败卡片，显示原因，用户点「重新加载」再启动。
  /// 音乐源的选择不动。
  void _pluginStopped(PluginSource s) {
    if (!plugins.contains(s)) return;
    pluginUi.closePlugin(s);
    pluginDiagnostics(s.dir)
        .lifecycle('stopped', s.stopped ?? L.pluginErrStopped(s.info.name));
    final now = DateTime.now();
    final last = _pluginRestarts[s.dir];
    if (last == null || now.difference(last) > const Duration(seconds: 60)) {
      _pluginRestarts[s.dir] = now;
      _restartPlugin(s);
      return;
    }
    _dropPlugin(s, s.stopped ?? L.pluginErrStopped(s.info.name));
  }

  /// 把停掉的插件移到失败卡片。
  void _dropPlugin(PluginSource s, String why) {
    pluginDiagnostics(s.dir).lifecycle('broken', why);
    plugins = [...plugins]..remove(s);
    if (identical(sources[s.id], s)) sources.remove(s.id).ignore();
    accounts.remove(s.id);
    pluginErrors = {...pluginErrors, s.dir: why};
    showToast(why);
    _leaveMissingTabs();
    notifyListeners();
  }

  /// 重新启动停掉的插件。重启期间旧的那个留在原处（调用会直接失败），
  /// 新的起来后原地换掉：插件卡片、当前音乐源、账号都不会闪一下。
  Future<void> _restartPlugin(PluginSource old) async {
    final gen = _pluginGen;
    pluginDiagnostics(old.dir).lifecycle('autoRestart', 'Automatic restart');
    final PluginSource s;
    try {
      s = await PluginSource.start(
        old.dir,
        dataRoot: p.join(supportDir(), 'plugin-data'),
        allowPrograms: allowPrograms.contains(old.id),
        onLog: (level, msg) => _pluginConsole(old.dir, level, msg),
      );
    } catch (e) {
      if (gen == _pluginGen && plugins.contains(old)) {
        final why = e is SourceError ? e.reason : '$e';
        pluginDiagnostics(old.dir).lifecycle(
          'restartFailed',
          why,
          detail: e is SourceError ? e.detail : '$e',
        );
        _dropPlugin(old, why);
      }
      return;
    }
    // 重启期间整体重新加载过，或者旧的已经被移走了：这个不要了
    if (gen != _pluginGen || !plugins.contains(old)) {
      await s.close();
      return;
    }
    if (identical(sources[old.id], old)) sources.remove(old.id).ignore();
    try {
      sources.add(s);
    } on StateError {
      await s.close();
      _dropPlugin(old, L.pluginErrIdTaken(s.id));
      return;
    }
    s.onStopped = _pluginStopped;
    _instrumentPlugin(s);
    pluginDiagnostics(s.dir)
        .lifecycle('loaded', 'Loaded after automatic restart');
    s.setLanguage(PluginSource.language);
    plugins = [for (final x in plugins) identical(x, old) ? s : x];
    if (s.id != old.id) accounts.remove(old.id);
    notifyListeners();
    if (s.can(Op.account)) _refreshAccount(s);
  }

  /// 用户允许运行本机程序的插件（host.spawn）。改了要重新加载插件才生效。
  Set<String> get allowPrograms => {
    for (final x in _prefs()['allowPrograms'] as List? ?? const []) '$x',
  };

  Future<void> setAllowPrograms(String id, bool on) async {
    final s = allowPrograms;
    on ? s.add(id) : s.remove(id);
    _savePrefs({'allowPrograms': s.toList()..sort()});
    await loadPlugins();
  }

  /// 用户允许用播放器接口播放/暂停当前歌曲的插件（host.player.play/pause）。
  /// 默认关闭；见 [setAllowPlayback]，也见安装时同源更新才保留授权的规则。
  Set<String> get allowPlayback => {
    for (final x in _prefs()['allowPlayback'] as List? ?? const []) '$x',
  };

  /// 每插件的过程内播放控制代数：撤销、卸载、替换、重载时递增，让排队中
  /// 的旧请求不能在授权变化后仍改播放状态。授权本身存 prefs，代数不存。
  final _playbackGen = <String, int>{};

  /// 撤销写盘失败的插件：本次会话内继续阻断，直到再次明确授权。
  final _playbackBlocked = <String>{};

  void _bumpPlaybackGen(String id) =>
      _playbackGen[id] = (_playbackGen[id] ?? 0) + 1;

  bool isPlaybackAllowed(String id) =>
      !_playbackBlocked.contains(id) && allowPlayback.contains(id);

  /// 授权落盘成功才生效；撤销先在内存里断开，写盘失败则本会话继续阻断，
  /// 写盘失败抛 [StateError]。单靠 id 不足以授权：若给了 [expectedManifest]，
  /// 必须与当前加载的清单是同一个对象，且清单声明了 'control'。
  Future<void> setAllowPlayback(
    String id,
    bool on, {
    PluginManifest? expectedManifest,
  }) async {
    final current = _manifestOf(id);
    if (current == null ||
        (expectedManifest != null && !identical(current, expectedManifest)) ||
        !current.player.contains('control')) {
      throw StateError(
        'player control: permission not granted for this plugin',
      );
    }
    if (isPlaybackAllowed(id) == on && !_playbackBlocked.contains(id)) return;
    _bumpPlaybackGen(id);
    final s = allowPlayback;
    on ? s.add(id) : s.remove(id);
    try {
      _savePrefs({'allowPlayback': s.toList()..sort()});
    } catch (_) {
      if (!on) _playbackBlocked.add(id);
      rethrow;
    }
    if (allowPlayback.contains(id) != on) {
      if (!on) _playbackBlocked.add(id);
      throw StateError(
        'player control: permission not granted for this plugin',
      );
    }
    _playbackBlocked.remove(id);
  }

  /// 用户停用的插件：目录 → plugin.json。不启动，只在设置页显示。
  Map<String, PluginManifest> disabledPlugins = const {};

  Set<String> get _disabledIds => {
    for (final x in _prefs()['disabledPlugins'] as List? ?? const []) '$x',
  };

  /// 启用或停用插件。停用当前音乐源时切回本地音乐。
  Future<void> setPluginEnabled(String id, bool on) async {
    final s = _disabledIds;
    on ? s.remove(id) : s.add(id);
    _savePrefs({'disabledPlugins': s.toList()..sort()});
    Analytics.instance.event(on ? 'plugin_enable' : 'plugin_disable', {
      'plugin_id': id,
    });
    if (!on) {
      _closePluginUiForId(id);
      if (_sourceId == id) setSource('local');
    }
    await loadPlugins();
  }

  /// 插件是从哪个链接装的（检查更新用）：id → 链接。手动放进目录的没有。
  Map<String, String> get pluginOrigins => {
    for (final e in ((_prefs()['pluginOrigins'] as Map?) ?? const {}).entries)
      '${e.key}': '${e.value}',
  };

  /// 从本地文件夹安装的插件记下的源目录路径：id → 规范化路径。
  Map<String, String> get pluginLocalSources => {
    for (final e
        in ((_prefs()['pluginLocalSources'] as Map?) ?? const {}).entries)
      if ('${e.value}'.isNotEmpty) '${e.key}': p.normalize('${e.value}'),
  };

  /// 已安装的插件 [id] 是否是符号链接目录。
  bool isSymlinkPlugin(String id) {
    final dir = _installedDir(id);
    return dir != null && isSymlinkPluginDir(dir);
  }

  /// 有新版本的插件：id → 版本号。
  final Map<String, String> pluginUpdates = {};
  var _pluginUpdatesChecked = false;

  /// 在后台安装新版本的插件（存在 prefs 里）。
  Set<String> get autoUpdatePlugins => {
    for (final x in _prefs()['autoUpdatePlugins'] as List? ?? const []) '$x',
  };

  void setAutoUpdatePlugin(String id, bool on) {
    final s = autoUpdatePlugins;
    on ? s.add(id) : s.remove(id);
    _savePrefs({'autoUpdatePlugins': s.toList()..sort()});
    notifyListeners();
    if (on) _autoUpdatePlugins();
  }

  /// 检查更新和更新用的链接：prefs 里记下的安装来源，没记时退回 plugin.json
  /// 里声明的 `repository`。
  String? pluginUpdateOrigin(String id) {
    final origin = pluginOrigins[id];
    if (origin != null && origin.isNotEmpty) return origin;
    final repo = _manifestOf(id)?.repository ?? '';
    return repo.isEmpty ? null : repo;
  }

  /// [id] 能不能检查更新：从 GitHub 仓库或 Release 装的，或在 plugin.json 里
  /// 声明了 GitHub 仓库。装的是某个分支时没有「新版本」可言。
  bool canCheckPluginUpdate(String id) {
    final gh = parseGitHub(pluginUpdateOrigin(id) ?? '');
    return gh != null && gh.ref == null;
  }

  /// 已安装插件（运行或停用）的 manifest。
  PluginManifest? _manifestOf(String id) =>
      plugins.where((s) => s.id == id).firstOrNull?.manifest ??
      disabledPlugins.values.where((m) => m.id == id).firstOrNull;

  /// 检查一个插件有没有新的 Release。返回新版本，已是最新时 null。
  /// GitHub 连不上时抛 [InstallError]。
  Future<String?> checkPluginUpdate(String id) async {
    final gh = parseGitHub(pluginUpdateOrigin(id) ?? '');
    final cur = _manifestOf(id)?.info.version;
    if (gh == null || gh.ref != null || cur == null) return null;
    final v = await latestGitHubVersion(gh, strict: true);
    if (v != null && compareVersions(v, cur) > 0) {
      pluginUpdates[id] = v;
    } else {
      pluginUpdates.remove(id);
    }
    notifyListeners();
    return pluginUpdates[id];
  }

  /// 检查从 GitHub 装的（或声明了 GitHub 仓库的）插件有没有新的 Release
  /// （每次启动查一次，除非 [force]），然后安装开了自动更新的。
  Future<void> checkPluginUpdates({bool force = false}) async {
    if (_pluginUpdatesChecked && !force) return;
    _pluginUpdatesChecked = true;
    final ids = {
      for (final s in plugins) s.id,
      for (final m in disabledPlugins.values) m.id,
    };
    for (final id in ids) {
      if (!canCheckPluginUpdate(id)) continue;
      try {
        await checkPluginUpdate(id);
      } on InstallError catch (e) {
        debugPrint('[plugin $id] update check failed: $e');
      }
    }
    await _autoUpdatePlugins();
  }

  /// 应用运行期间，开了自动更新的插件多久检查一次。
  static const _pluginUpdateInterval = Duration(hours: 6);
  Timer? _pluginUpdateTimer;

  /// 开始后台检查更新：启动片刻后查一次，之后每 [_pluginUpdateInterval] 一次。
  /// 没有插件开自动更新时不发请求。
  void _schedulePluginUpdates() {
    void tick() {
      if (autoUpdatePlugins.isNotEmpty) checkPluginUpdates(force: true);
    }

    _pluginUpdateTimer?.cancel();
    _pluginUpdateTimer = Timer(const Duration(seconds: 10), () {
      tick();
      _pluginUpdateTimer = Timer.periodic(_pluginUpdateInterval, (_) => tick());
    });
  }

  var _autoUpdating = false;

  /// 安装开了自动更新的插件的可用更新。这几种情况留给用户手动更新：
  /// 要新权限的版本、要求更新应用版本的，以及正在播放它的歌的插件。
  Future<void> _autoUpdatePlugins() async {
    if (_autoUpdating) return;
    _autoUpdating = true;
    try {
      for (final id in autoUpdatePlugins) {
        final origin = pluginUpdateOrigin(id);
        final current = _manifestOf(id);
        if (!pluginUpdates.containsKey(id) || origin == null) continue;
        if (current == null || (playing && track.ref?.source == id)) continue;
        PluginPackage? pkg;
        try {
          pkg = await fetchPluginPackage(origin);
          if (pkg.blocked != null ||
              pkg.manifest.id != id ||
              pluginIdConflict(pkg) != null ||
              permissionsGrow(current, pkg.manifest)) {
            await pkg.discard();
            continue;
          }
          final version = pkg.manifest.info.version;
          await installPluginPackage(pkg);
          final s = plugins.where((s) => s.id == id).firstOrNull;
          showToast(
            L.pluginAutoUpdatedToast(
              s?.tr(s.info.name) ?? current.info.name,
              version,
            ),
          );
        } catch (e) {
          debugPrint('[plugin $id] auto update failed: $e');
          await pkg?.discard();
        }
      }
    } finally {
      _autoUpdating = false;
    }
  }

  /// 下载插件、读出权限和能力，等用户确认。
  Future<PluginPackage> fetchPluginPackage(String link) =>
      fetchPlugin(link, pluginsRoot: pluginsDir());

  Future<PluginPackage> fetchPluginFolder(String folder) =>
      fetchPluginFromFolder(folder, pluginsRoot: pluginsDir());

  Future<PluginPackage> fetchPluginZip(String zipPath) =>
      fetchPluginFromZip(zipPath, pluginsRoot: pluginsDir());

  /// 已安装插件（运行或停用）的目录；没装时 null。
  String? _installedDir(String id) => [
    for (final s in plugins)
      if (s.id == id) s.dir,
    for (final e in disabledPlugins.entries)
      if (e.value.id == id) e.key,
  ].firstOrNull;

  /// 已装了同 id 但来源不同的插件时，返回那个插件的来源（给用户看的链接；
  /// 来源不明时为空，比如本地文件夹或手动放进目录的）。没有同 id 的插件，
  /// 本地导入，或就是同一个插件（更新）时返回 null。
  String? pluginIdConflict(PluginPackage pkg) {
    final id = pkg.manifest.id;
    if (_installedDir(id) == null) return null;
    if (pkg.origin.isEmpty) return null;
    final old = pluginUpdateOrigin(id) ?? '';
    return sameOrigin(old, pkg.origin) ? null : originLabel(old);
  }

  /// 装好（或更新）确认过的插件并重新加载。替换同 id 但来源不同的插件
  /// （[pluginIdConflict]）时按全新安装处理：旧插件的设置、登录状态和已授予的
  /// 权限都会清掉。
  Future<void> installPluginPackage(PluginPackage pkg) async {
    final id = pkg.manifest.id;
    final old = _installedDir(id);
    final replace = pluginIdConflict(pkg) != null;
    // 先停掉旧插件，避免它的 isolate 和子进程在替换目录时占着文件句柄。
    await sources.remove(id);
    // 播放控制授权只跨同一安装来源的更新、且新清单仍声明 'control' 时保留；
    // 全新安装、来源不同的替换、清单去掉 'control' 都清掉并递增代数。
    final sameOrigin =
        (pkg.origin.isNotEmpty && pluginOrigins[id] == pkg.origin) ||
        (pkg.localSource != null &&
            pkg.localSource!.isNotEmpty &&
            pluginLocalSources[id] == p.normalize(pkg.localSource!));
    final keepPlayback =
        old != null &&
        !replace &&
        sameOrigin &&
        pkg.manifest.player.contains('control');
    if (!keepPlayback) {
      _bumpPlaybackGen(id);
      _playbackBlocked.remove(id);
      if (!replace && allowPlayback.contains(id)) {
        _savePrefs({
          'allowPlayback': (allowPlayback..remove(id)).toList()..sort(),
        });
      }
    }
    if (replace) {
      try {
        await Directory(p.join(supportDir(), 'plugin-data', id))
            .delete(recursive: true);
      } on FileSystemException {
        // 没存过东西
      }
      _savePrefs({
        'disabledPlugins': (_disabledIds..remove(id)).toList()..sort(),
        'allowPrograms': (allowPrograms..remove(id)).toList()..sort(),
        'allowPlayback': (allowPlayback..remove(id)).toList()..sort(),
        'autoUpdatePlugins': (autoUpdatePlugins..remove(id)).toList()..sort(),
      });
      _dropCache(id);
    }
    try {
      await installPlugin(pkg, pluginsRoot: pluginsDir(), replace: old);
    } catch (_) {
      if (old != null && !replace) {
        await loadPlugins();
      }
      rethrow;
    }
    Analytics.instance.event('plugin_install', {
      'plugin_id': id,
      'plugin_version': pkg.manifest.info.version,
      'is_update': '${old != null && !replace}',
      'is_replace': '$replace',
    });
    final origins = pluginOrigins;
    pkg.origin.isEmpty ? origins.remove(id) : origins[id] = pkg.origin;
    final localSources = pluginLocalSources;
    if (pkg.localSource != null && pkg.localSource!.isNotEmpty) {
      localSources[id] = p.normalize(pkg.localSource!);
    } else if (pkg.origin.isNotEmpty) {
      localSources.remove(id);
    }
    _savePrefs({'pluginOrigins': origins, 'pluginLocalSources': localSources});
    pluginUpdates.remove(id);
    await loadPlugins();
  }

  /// 从记忆的本地目录（或 [sourceDir]）一键同步已安装插件。
  Future<LocalSyncResult> syncLocalPlugin(
    String id, {
    String? sourceDir,
  }) async {
    final installedDir = _installedDir(id);
    final current = _manifestOf(id);
    if (installedDir == null || current == null) {
      throw InstallError(L.sourceNotFound);
    }
    if (isSymlinkPluginDir(installedDir)) {
      throw InstallError(L.pluginErrSyncSymlink);
    }
    final rawDir = sourceDir ?? pluginLocalSources[id];
    if (rawDir == null || rawDir.isEmpty) {
      return const LocalSyncResult.missingSource();
    }
    final srcDir = p.normalize(rawDir);
    final dir = Directory(srcDir);
    if (!await dir.exists()) {
      return const LocalSyncResult.missingSource();
    }
    try {
      dir.listSync(followLinks: false);
    } on FileSystemException {
      return const LocalSyncResult.missingSource();
    }
    final targetDir = p.join(pluginsDir(), id);
    if (pluginPathsOverlap(srcDir, installedDir) ||
        pluginPathsOverlap(srcDir, targetDir)) {
      throw InstallError(L.pluginErrSyncOverlap);
    }
    final pkg = await fetchPluginFolder(srcDir);
    if (pkg.manifest.id != id) {
      await pkg.discard();
      throw InstallError(L.pluginErrSyncIdMismatch(id, pkg.manifest.id));
    }
    if (pkg.blocked != null || permissionsGrow(current, pkg.manifest)) {
      return LocalSyncResult.needsReview(pkg);
    }
    final version = pkg.manifest.info.version;
    try {
      await installPluginPackage(pkg);
    } catch (_) {
      await pkg.discard();
      rethrow;
    }
    return LocalSyncResult.synced(version);
  }

  /// 卸载插件：删掉插件目录和它的数据（设置、登录状态、缓存）。
  Future<void> uninstallPlugin(String id, String dir) async {
    if (id.isNotEmpty) {
      _bumpPlaybackGen(id);
      _playbackBlocked.remove(id);
    }
    _closePluginUiForId(id);
    if (_sourceId == id) setSource('local');
    if (id.isNotEmpty) {
      Analytics.instance.event('plugin_uninstall', {'plugin_id': id});
    }
    // id 为空（没能加载、读不出 id 的插件）时只删插件目录
    for (final d in [
      dir,
      if (id.isNotEmpty) p.join(supportDir(), 'plugin-data', id),
    ]) {
      try {
        await Directory(d).delete(recursive: true);
      } on FileSystemException {
        // 已经没有了
      }
    }
    _savePrefs({
      'disabledPlugins': (_disabledIds..remove(id)).toList()..sort(),
      'allowPrograms': (allowPrograms..remove(id)).toList()..sort(),
      'allowPlayback': (allowPlayback..remove(id)).toList()..sort(),
      'autoUpdatePlugins': (autoUpdatePlugins..remove(id)).toList()..sort(),
      'pluginOrigins': pluginOrigins..remove(id),
      'pluginLocalSources': pluginLocalSources..remove(id),
    });
    pluginUpdates.remove(id);
    _dropCache(id);
    await loadPlugins();
    _pluginDiagnostics.remove(dir);
  }

  // ───── 插件账号 ─────

  /// 插件里登录的账号；没登录的不在这里。
  final Map<String, m.Account> accounts = {};

  /// 正在登录的插件。
  final Set<String> signingIn = {};

  Future<void> _refreshAccount(Source s) async {
    try {
      final a = await s.account();
      a == null ? accounts.remove(s.id) : accounts[s.id] = a;
      // 确认了是谁（或者没登录）才换缓存的命名空间；取账号出错时不动
      _rememberAccount(s.id, a);
    } catch (e) {
      accounts.remove(s.id);
    }
    notifyListeners();
  }

  /// 保存插件设置（plugin.json 的 settings）。插件马上能读到新值；缓存的内容
  /// 和账号按新设置重新取。
  Future<void> setPluginSettings(
    PluginSource s,
    Map<String, String> values,
  ) async {
    var changed = false;
    for (final e in values.entries) {
      if (s.setting(e.key) != e.value) {
        await s.setSetting(e.key, e.value);
        changed = true;
      }
    }
    if (!changed) return;
    _dropCache(s.id);
    _libraries.remove(s.id);
    if (s.can(Op.account)) {
      await _refreshAccount(s);
    } else {
      notifyListeners();
    }
  }

  /// 插件登录时要显示的东西（host.signInPrompt）：二维码和说明。
  SignInPrompt? signInPrompt;

  // 每次登录一个编号；取消后，插件晚到的结果不再算数。
  final Map<String, int> _signInGen = {};

  Future<Object?> _signInPrompted(
    PluginSource plugin,
    Map<String, Object?> args,
  ) async {
    if (!signingIn.contains(plugin.id)) return null;
    signInPrompt = SignInPrompt(
      source: plugin.id,
      name: plugin.info.name,
      qr: '${args['qr'] ?? ''}',
      text: '${args['text'] ?? ''}',
    );
    notifyListeners();
    return null;
  }

  Future<void> signIn(Source s) async {
    if (!signingIn.add(s.id)) return;
    final gen = _signInGen[s.id] = (_signInGen[s.id] ?? 0) + 1;
    bool current() => _signInGen[s.id] == gen;
    notifyListeners();
    try {
      final a = await s.signIn();
      if (!current()) return;
      if (a != null) accounts[s.id] = a;
      // 换成这个账号的缓存；插件没给账号时去问一次
      if (a != null) {
        _rememberAccount(s.id, a);
      } else if (s.can(Op.account)) {
        await _refreshAccount(s);
      }
      _scheduleRefresh(Duration.zero);
      showToast(a == null ? L.stateSignedIn : L.toastSignedInAs(a.name));
    } on SourceError catch (e) {
      if (current()) {
        showToast(e.reason.isEmpty ? L.toastNotSignedIn : e.reason);
      }
    } finally {
      if (current()) {
        signingIn.remove(s.id);
        if (signInPrompt?.source == s.id) signInPrompt = null;
        notifyListeners();
      }
    }
  }

  /// 关掉登录窗口：不再等这次登录。
  void cancelSignIn() {
    final id = signInPrompt?.source;
    signInPrompt = null;
    if (id != null) {
      _signInGen[id] = (_signInGen[id] ?? 0) + 1;
      signingIn.remove(id);
    }
    notifyListeners();
  }

  Future<void> signOut(Source s) async {
    try {
      await s.signOut();
    } on SourceError catch (e) {
      showToast(e.reason.isEmpty ? L.toastSignOutFailed : e.reason);
      return;
    }
    accounts.remove(s.id);
    // 回到未登录的那套缓存；这个账号的留着，再登录时马上能用
    _rememberAccount(s.id, null);
    _scheduleRefresh(Duration.zero);
    notifyListeners();
  }

  // ───── 当前音乐源 ─────
  // 在设置里选：本地音乐，或某个插件。选了插件后，音乐库、搜索、专辑、歌手、
  // 歌单页显示这个插件的内容。换源时清空播放队列，关掉正在播放。

  String _sourceId = _prefs()['source'] as String? ?? 'local';

  /// 当前源的 id。选中的插件没加载时退回本地。
  String get sourceId => sources[_sourceId] != null ? _sourceId : 'local';

  /// 当前源是插件。
  bool get remote => sourceId != 'local';

  void setSource(String id) {
    if (id == sourceId && id == _sourceId) return;
    _sourceId = id;
    _remoteAlbums.clear();
    _likeKnown.clear();
    _savePrefs({'source': id});
    Analytics.instance.event('source_change', {'music_source': id});
    // 上一个源的歌不留在队列里
    npOpen = false;
    clearQueue();
    _scheduleRefresh();
    _resetToStart();
    if (id == 'local' && _localDeferred && !_localSynced && !scanning) {
      _localDeferred = false;
      unawaited(loadLibrary());
    }
    notifyListeners();
  }

  static String _prefsPath() => p.join(supportDir(), 'prefs.json');

  static Map<String, Object?> _prefs() {
    try {
      final v = jsonDecode(File(_prefsPath()).readAsStringSync());
      return v is Map<String, Object?> ? v : const {};
    } catch (_) {
      return const {};
    }
  }

  static void _savePrefs(Map<String, Object?> change) {
    try {
      atomicWriteStringSync(_prefsPath(), jsonEncode({..._prefs(), ...change}));
    } on FileSystemException catch (e) {
      debugPrint('prefs: $e');
    }
  }

  /// 插件页面的路由：`/album/@源/id`，id 编码后不含 /。
  static String remoteRoute(String kind, String source, String id) =>
      '/$kind/@$source/${Uri.encodeComponent(id)}';

  // ───── 插件数据缓存（SWR） ─────
  // 有缓存就先给（旧的也给），旧了就在后台重取，取到后通知界面换上。插件源的
  // 原始 JSON 存盘，重启后马上有内容。key 是「源@账号/路径」：换账号就是换一套
  // 缓存，旧账号的留着，切回来不用重新加载。

  /// Default total disk cache limit: 5 GB.
  static const int defaultCacheLimitBytes = 5 << 30;

  /// Preset total cache limit options (0 = unlimited).
  static const List<int> cacheLimitPresets = [
    1 << 30,
    2 << 30,
    5 << 30,
    10 << 30,
    20 << 30,
    0,
  ];

  /// Default root directory for managed caches (`api`, `images`, `audio`, `cover_colors.json`).
  static String defaultCacheRoot() => p.join(supportDir(), 'cache');

  static String _normalizeCachePath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return p.normalize(trimmed);
  }

  /// Compares two directory paths after normalization (and case-insensitively on Windows).
  static bool sameCacheDirPath(String a, String b, {bool? caseInsensitive}) {
    final ci = caseInsensitive ?? Platform.isWindows;
    String norm(String s) {
      var v = s.trim();
      if (ci) v = v.replaceAll('/', '\\');
      v = p.normalize(v);
      while (v.length > 1 &&
          (v.endsWith('/') || v.endsWith('\\')) &&
          !(ci && v.length == 3 && v[1] == ':')) {
        v = v.substring(0, v.length - 1);
      }
      return ci ? v.toLowerCase() : v;
    }

    return norm(a) == norm(b);
  }

  /// Active cache root directory (reads persisted custom path if configured).
  static String resolvedCacheRoot() {
    final raw = (_prefs()['cacheDir'] as String?)?.trim() ?? '';
    return raw.isEmpty ? defaultCacheRoot() : _normalizeCachePath(raw);
  }

  static int _parseCacheLimit(Object? raw) {
    if (raw is int && raw >= 0) return raw;
    if (raw is num && raw >= 0) return raw.toInt();
    return defaultCacheLimitBytes;
  }

  String _cacheRoot = resolvedCacheRoot();

  /// Current root directory where managed caches are stored.
  String get cacheRoot => _cacheRoot;

  /// Whether a custom cache folder different from [defaultCacheRoot] is configured.
  bool get hasCustomCacheDir =>
      !sameCacheDirPath(_cacheRoot, defaultCacheRoot());

  int _cacheLimitBytes = _parseCacheLimit(_prefs()['cacheLimitBytes']);

  /// Total disk cache cap in bytes; `0` means unlimited.
  int get cacheLimitBytes => _cacheLimitBytes;

  late final SwrStore cache = SwrStore(
    dir: p.join(_cacheRoot, 'api'),
    maxBytes: _cacheLimitBytes,
  );
  late final AudioDiskCache audioCache = AudioDiskCache(
    dir: p.join(_cacheRoot, 'audio'),
    maxBytes: _cacheLimitBytes,
  );
  StreamSubscription<String>? _cacheSub;

  /// 本地音乐这类不进缓存的源：取到的放在内存里，这次运行有效。
  final Map<String, Object?> _direct = {};
  final Map<String, Future<Object?>> _directInflight = {};

  /// 每个源上次确认的账号 id（存在 prefs）：启动时账号还没取到，先按它找缓存。
  final Map<String, String> _accountIds = {
    for (final e in ((_prefs()['accountIds'] as Map?) ?? const {}).entries)
      '${e.key}': '${e.value}',
  };

  void _rememberAccount(String source, m.Account? a) {
    final id = a?.id ?? '';
    if ((_accountIds[source] ?? '') == id) return;
    id.isEmpty ? _accountIds.remove(source) : _accountIds[source] = id;
    _savePrefs({'accountIds': _accountIds});
  }

  /// 「源@账号」：缓存的命名空间。
  String cacheSpace(String source) {
    final a = _accountIds[source] ?? '';
    return '$source@${a.isEmpty ? 'guest' : a}';
  }

  String _cacheKey(DataReq<Object?> r) =>
      '${cacheSpace(r.source)}/${PluginSource.language}/${r.path}';

  void _watchCache() {
    _cacheSub ??= cache.changes.listen((_) => _notifySoon());
  }

  /// 好几条缓存一起更新时只通知一次。
  bool _notifyQueued = false;
  void _notifySoon() {
    if (_notifyQueued) return;
    _notifyQueued = true;
    scheduleMicrotask(() {
      _notifyQueued = false;
      notifyListeners();
    });
  }

  /// The data in memory now (even stale); disk entries hydrate in the background and stale data refetches in the background. Returns null if none is in memory.
  T? peekData<T>(DataReq<T> r) {
    final s = sources[r.source];
    if (s == null) return null;
    if (s is! PluginSource) {
      final k = '${r.source}/${r.path}';
      return _direct.containsKey(k) ? _direct[k] as T : null;
    }
    _watchCache();
    final key = _cacheKey(r);
    final e = cache.peek(key, r.policy, decode: r.decode);
    cache.revalidate(
      key,
      r.policy,
      () => s.raw(r.op, r.params, r.trackList),
      decode: r.decode,
    );
    return e?.value(r.decode);
  }

  /// 取新的（同一份正在取就等它）。
  Future<T> loadData<T>(DataReq<T> r) async {
    final s = sources[r.source];
    if (s == null) {
      throw SourceError(SourceErrorKind.failed, L.sourceNotFound);
    }
    if (s is! PluginSource) {
      final k = '${r.source}/${r.path}';
      final pending = _directInflight[k];
      if (pending != null) return (await pending) as T;
      late final Future<T> request;
      request = r
          .direct(s)
          .then((value) {
            if (identical(_directInflight[k], request)) _direct[k] = value;
            return value;
          })
          .whenComplete(() {
            if (identical(_directInflight[k], request)) {
              _directInflight.remove(k);
            }
          });
      _directInflight[k] = request;
      return request;
    }
    _watchCache();
    final key = _cacheKey(r);
    final raw = await cache.fetch(
      key,
      r.policy,
      () => s.raw(r.op, r.params, r.trackList),
    );
    final entry = cache.peek(key, r.policy, decode: r.decode);
    if (entry != null && identical(entry.data, raw)) {
      return entry.valueAsync(r.decode);
    }
    return r.decode(raw);
  }

  /// Returns cached data when available (memory right away, disk after hydration; stale data refetches in the background), otherwise waits for new data.
  Future<T> getData<T>(DataReq<T> r) async {
    final cached = peekData(r);
    if (cached != null) return cached;
    final s = sources[r.source];
    if (s is PluginSource) {
      final entry = await cache.read(_cacheKey(r), r.policy, decode: r.decode);
      if (entry != null) return entry.valueAsync(r.decode);
    }
    return loadData(r);
  }

  late final PluginCacheInvalidationQueue _cacheInvalidationQueue =
      PluginCacheInvalidationQueue(_applyPluginCacheInvalidation);

  Future<Object?> _pluginCacheInvalidate(
    PluginSource plugin,
    Map<String, Object?> args,
  ) async {
    final paths = normalizePluginCachePaths(args['paths']);
    _cacheInvalidationQueue.request(plugin.id, paths?.toSet());
    return null;
  }

  final _streamInvalidationGen = <String, int>{};

  int _streamGen(String source) => _streamInvalidationGen[source] ?? 0;

  void _applyPluginCacheInvalidation(String source, Set<String>? paths) {
    final all = paths == null;
    final apiPaths = all
        ? const <String>{}
        : paths.where((x) => x != 'stream' && !x.startsWith('stream/')).toSet();
    final streamPaths = all
        ? const <String>{}
        : paths.where((x) => x == 'stream' || x.startsWith('stream/')).toSet();

    if (all || apiPaths.isNotEmpty) {
      cache.invalidateWhere(
        (key) => all
            ? pluginCacheApiMatches(source, null, key)
            : apiPaths.any((x) => pluginCacheApiMatches(source, x, key)),
      );
    }
    if (all || streamPaths.isNotEmpty) {
      bool audioHit(String key) => all
          ? pluginCacheAudioMatches(source, null, key)
          : streamPaths.any((x) => pluginCacheAudioMatches(source, x, key));
      audioCache.invalidateWhere(audioHit);
      _streamInvalidationGen[source] = _streamGen(source) + 1;

      bool streamHit(String key) {
        final allStreams = all || streamPaths.contains('stream');
        if (allStreams) return true;
        final targets = {
          for (final x in streamPaths)
            if (x.startsWith('stream/')) x.substring('stream/'.length),
        };
        final prefix = '$source:';
        final id = key.startsWith(prefix) ? key.substring(prefix.length) : '';
        return targets.contains(id);
      }

      _preloadedStreams.removeWhere(
        (key, s) => s.source == source && streamHit(key),
      );
      final preloading = _preloadingAudioKey;
      if (preloading != null && audioHit(preloading)) {
        _preloadingAudioKey = null;
      }
      final caching = _cachingAudioKey;
      if (caching != null && audioHit(caching)) _cachingAudioKey = null;
    }

    final library =
        all || apiPaths.any((x) => x == 'library' || x.startsWith('library/'));
    if (library && _libraries.remove(source) != null) {
      notifyListeners();
    }
    final playlist =
        all ||
        apiPaths.any((x) => x == 'playlist' || x.startsWith('playlist/'));
    if (playlist) {
      _editable.remove(source);
      if (!library) _refreshLibraryPlaylists(source).ignore();
    }
  }

  /// 缓存里的这份数据作废（比如改了歌单）：下次用到时重取。
  void dropData(DataReq<Object?> r) {
    cache.invalidate(_cacheKey(r));
    _direct.remove('${r.source}/${r.path}');
  }

  /// 清掉一个源所有账号的缓存（插件设置改了，比如换了服务器地址或音质）。
  void _dropCache(String id) {
    cache.invalidate('$id@');
    audioCache.invalidate('$id@');
    _preloadedStreams.removeWhere((_, s) => s.source == id);
    final preloading = _preloadingAudioKey;
    if (preloading != null && preloading.startsWith('$id@')) {
      if (preloading != _cachingAudioKey) audioCache.cancel(preloading);
      _preloadingAudioKey = null;
    }
    _direct.removeWhere((k, _) => k.startsWith('$id/'));
    _scheduleRefresh();
  }

  // ── 空闲时预取 ──
  // 插件加载完、切换源、登录退出后，在后台把当前源的首页和发现默认页取好；
  // 之后每 5 分钟看一眼，旧了就重取。页面打开时已经有内容。

  Timer? _refreshTimer;

  void _scheduleRefresh([Duration delay = const Duration(seconds: 2)]) {
    _refreshTimer?.cancel();
    _refreshTimer = Timer(delay, _refreshIdle);
  }

  void _refreshIdle() {
    final s = remote ? sources[sourceId] : null;
    if (s is PluginSource) {
      _watchCache();
      for (final r in [
        if (s.can(Op.home)) DataReq.home(s.id),
        if (s.can(Op.browse)) DataReq.browse(s.id, ''),
      ]) {
        cache.revalidate(
          _cacheKey(r),
          r.policy,
          () => s.raw(r.op, r.params, r.trackList),
          decode: r.decode,
        );
      }
    }
    _scheduleRefresh(const Duration(minutes: 5));
  }

  // 插件专辑：转成界面的 Album，和本地专辑一样由 AlbumPage 显示。
  final Map<String, Album> _remoteAlbums = {};
  static const _maxRemoteAlbums = 500;

  void _rememberRemoteAlbum(String id, Album album) {
    _remoteAlbums.remove(id);
    _remoteAlbums[id] = album;
    while (_remoteAlbums.length > _maxRemoteAlbums) {
      _remoteAlbums.remove(_remoteAlbums.keys.first);
    }
  }

  /// 记下插件专辑，返回 AlbumPage 用的 id。
  String putAlbum(String source, m.AlbumPage page) {
    final a = page.album;
    final id = '@$source/${a.id}';
    final first = a.artists.firstOrNull;
    final album = _withCachedRelease(
      Album(
        id: id,
        title: a.name,
        artist: a.artists.map((x) => x.name).join(', '),
        artistImage: first?.imageUrl ?? '',
        cover: a.imageUrl,
        year: a.year ?? 0,
        released: DateTime.tryParse(a.released),
        copyright: a.copyright,
        contentRating: a.contentRating,
        spine: 42,
        artistRoute: first == null || first.id.isEmpty
            ? ''
            : remoteRoute('artist', source, first.id),
      ),
    );
    _rememberRemoteAlbum(id, album);
    _albumTracks[id] = [
      for (final t in page.tracks)
        if (!t.unavailable)
          Track.of(t.source.isEmpty ? t.withSource(source) : t),
    ];
    a.saved ? savedAlbums.add(id) : savedAlbums.remove(id);
    checkLiked(_albumTracks[id]!);
    return id;
  }

  // ───── 音乐库 ─────
  // 音乐库四个标签（歌曲、专辑、歌单、艺人）的数据，按源分开，第一次打开时
  // 从源加载并缓存。有 library 的源（本地、Subsonic 这类自建服务器）是整个
  // 曲库；流媒体源用喜欢的歌、收藏的专辑。艺人没有单独的数据时，从歌曲和
  // 专辑里统计。

  final Map<String, SourceLibrary> _libraries = {};

  /// 当前源的音乐库。等选中的插件加载时、或本地没扫到音乐时为 null，界面显示空状态。
  SourceLibrary? get library {
    if (pendingPluginSource) return null;
    final id = sourceId;
    if (id == 'local' && !hasLibrary) return null;
    final s = sources[id];
    if (s == null) return null;
    return _libraries.putIfAbsent(id, () {
      final lib = SourceLibrary();
      scheduleMicrotask(() => _loadLibrary(s, lib));
      return lib;
    });
  }

  /// 在后台重取当前插件源的音乐库（在音乐平台的官方客户端里喜欢、收藏的歌要
  /// 这样才看得到）。界面上的列表不清空，取到后整体换上。30 秒内取过就不取。
  void refreshLibrary() {
    final s = sources[sourceId];
    final lib = _libraries[sourceId];
    if (s is! PluginSource || lib == null) return;
    if (lib.refreshing || lib.loading.isNotEmpty) return;
    final now = DateTime.now();
    if (now.difference(lib.loadedAt) < const Duration(seconds: 30)) return;
    lib.loadedAt = now;
    lib.refreshing = true;
    _loadPluginLibrary(
      s,
      lib,
      s.can(Op.library),
      () => _libraries[s.id] != lib,
    ).whenComplete(() => lib.refreshing = false);
  }

  /// 在音乐库或 Coverflow 页时重取音乐库：进入这些页面、窗口回到前台时调用。
  void _refreshLibraryIfShown() {
    if (path.startsWith('/library') || path.startsWith('/coverflow')) {
      refreshLibrary();
    }
  }

  /// 窗口回到前台。
  void onAppResume() => _refreshLibraryIfShown();

  /// 重新加载当前源的音乐库。
  void reloadLibrary() {
    _libraries.remove(sourceId);
    notifyListeners();
  }

  /// 关注/取关成功后让音乐库艺人页跟上：失效目录与关注两份缓存，
  /// 当前源正是被改的源时整库重载。
  Future<void> artistFollowChanged(String source) async {
    cache.invalidate('${cacheSpace(source)}/library/artists');
    cache.invalidate('${cacheSpace(source)}/library/followedArtists');
    if (source == sourceId && _libraries[source] != null) reloadLibrary();
  }

  Future<void> _loadLibrary(Source s, SourceLibrary lib) async {
    bool stale() => _libraries[s.id] != lib;
    Future<void> part(String name, Future<void> Function() load) async {
      lib.loading.add(name);
      lib.errors.remove(name);
      notifyListeners();
      try {
        await load();
      } catch (e) {
        lib.errors[name] = e;
      } finally {
        lib.loading.remove(name);
        if (!stale()) notifyListeners();
      }
    }

    // Fetch page by page, showing the first page right away and later pages in 150ms batches.
    Future<List<T>> pages<T>(
      Future<(List<T>, bool)> Function(int offset) load,
      void Function(List<T>) show,
    ) async {
      final publisher = LibraryPagePublisher<T>(
        publish: show,
        notify: notifyListeners,
      );
      try {
        for (var i = 0; i < 400; i++) {
          final (got, more) = await load(publisher.items.length);
          if (stale()) break;
          publisher.addAll(got);
          if (!more || got.isEmpty) break;
        }
        return publisher.items;
      } finally {
        publisher.finish(publish: !stale());
      }
    }

    final whole = s.can(Op.library);
    if (s is PluginSource) return _loadPluginLibrary(s, lib, whole, stale);
    List<m.Artist> artists = const [];
    await Future.wait([
      part('tracks', () async {
        if (!whole && !s.can(Op.liked)) return;
        await pages<Track>((offset) async {
          if (whole) {
            final r = await s.library(m.SearchKind.tracks, offset: offset);
            return (
              r.tracks.map((t) => Track.of(t.withSource(s.id))).toList(),
              r.more,
            );
          }
          final r = await s.liked(offset: offset);
          return (
            r.tracks.map((t) => Track.of(t.withSource(s.id))).toList(),
            r.more,
          );
        }, (v) => lib.tracks = v);
      }),
      part('albums', () async {
        if (s.id == 'local') {
          lib.albums = libraryAlbums;
          return;
        }
        if (!whole && !s.can(Op.savedAlbums)) return;
        await pages<Album>((offset) async {
          if (whole) {
            final r = await s.library(m.SearchKind.albums, offset: offset);
            return (r.albums.map((a) => _shelfAlbum(s.id, a)).toList(), r.more);
          }
          final r = await s.savedAlbums(offset: offset);
          return (r.map((a) => _shelfAlbum(s.id, a)).toList(), r.isNotEmpty);
        }, (v) => lib.albums = v);
        if (!stale()) await _fillReleased(s, lib, stale);
      }),
      part('playlists', () async {
        if (s.can(Op.playlists)) {
          lib.playlists = await s.playlists();
          _syncLibraryPlaylists(s.id, lib.playlists);
        }
      }),
      if (s.can(Op.followedArtists))
        part('artists', () async {
          artists = await pages<m.Artist>((offset) async {
            return s.followedArtists(offset: offset);
          }, (_) {});
        })
      else if (whole)
        part('artists', () async {
          artists = await pages<m.Artist>((offset) async {
            final r = await s.library(m.SearchKind.artists, offset: offset);
            return (r.artists, r.more);
          }, (_) {});
        }),
    ]);
    if (stale()) return;
    // followedArtists 时只列关注的艺人：空名单就空（不回落派生），老插件不变。
    lib.artists = s.can(Op.followedArtists) && artists.isEmpty
        ? const []
        : _libraryArtists(s.id, lib, artists);
    // 曲库来自「我喜欢的歌」端点的源：整库都是已喜欢，直接记为本地喜欢并落盘。
    if (!whole && s.can(Op.liked)) _seedLikedCatalog(lib.tracks);
    notifyListeners();
    await checkLiked(lib.tracks);
  }

  /// 插件源的音乐库：每部分取完整份存进缓存（原始 JSON）。下次打开先显示
  /// 存的那份，后台全部重取完再整份换上；没存过的才一页一页显示、显示骨架。
  Future<void> _loadPluginLibrary(
    PluginSource s,
    SourceLibrary lib,
    bool whole,
    bool Function() stale,
  ) async {
    List<m.Artist> artists = const [];
    // 源支持 followedArtists 时艺人页只列关注的艺人（空就空，不从歌曲/专辑派生）；
    // 老插件继续走后面的 Op.library 目录派生，艺人页和关注按钮都不丢。
    final useFollowed = s.can(Op.followedArtists);
    void artistsChanged() {
      lib.artists = useFollowed && artists.isEmpty
          ? const []
          : _libraryArtists(s.id, lib, artists);
    }

    m.Artist followed(m.Artist a) => a.following
        ? a
        : m.Artist(
            id: a.id,
            name: a.name,
            imageUrl: a.imageUrl,
            images: a.images,
            following: true,
          );

    List<T> each<T>(List<Object?> raw, T Function(m.Json j) f) =>
        List.unmodifiable([
          for (final x in raw)
            if (x is Map) f(x.cast<String, Object?>()),
        ]);
    Track track(m.Json j) => Track.of(m.Track.fromJson(j).withSource(s.id));
    Album album(m.Json j) => _shelfAlbum(s.id, m.Album.fromJson(j));

    Future<void> snap<T>(
      String name,
      String op, {
      Map<String, Object?> params = const {},
      String? field,
      String? cacheName,
      bool paged = true,
      required T Function(m.Json j) parse,
      required void Function(List<T> items) show,
    }) async {
      final key = '${cacheSpace(s.id)}/library/${cacheName ?? name}';
      final had = (await cache.read(key, Policies.mine))?.data;
      if (stale()) return;
      lib.errors.remove(name);
      if (had is List) {
        try {
          show(each(had, parse));
          artistsChanged();
        } catch (_) {
          // 存的格式不对就当没有
        }
      } else {
        lib.loading.add(name);
      }
      notifyListeners();
      final all = <Object?>[];
      final publisher = LibraryPagePublisher<T>(
        publish: show,
        notify: notifyListeners,
        progressive: had is! List,
      );
      var publishAtEnd = false;
      try {
        for (var i = 0; i < 400; i++) {
          final v = await s.raw(op, {
            ...params,
            if (paged) 'offset': all.length,
          });
          if (stale()) return;
          // 返回可以是裸数组，也可以是 {field: [...], more} 的对象（followedArtists 两种都支持）。
          final (List items, bool more) = switch (v) {
            List() => (v, paged && v.isNotEmpty),
            Map() when field != null => (
              (v[field] as List?) ?? const [],
              paged && v['more'] == true,
            ),
            _ => (const <Object?>[], false),
          };
          all.addAll(items);
          publisher.addAll([
            for (final x in items)
              if (x is Map) parse(x.cast<String, Object?>()),
          ]);
          if (!more || items.isEmpty) break;
        }
        if (!stale()) {
          cache.put(key, Policies.mine, all);
          publisher.finish(publish: true);
          artistsChanged();
        }
      } catch (e) {
        publishAtEnd = had is! List;
        if (had is! List) lib.errors[name] = e;
      } finally {
        publisher.finish(publish: publishAtEnd && !stale());
        lib.loading.remove(name);
        if (!stale()) notifyListeners();
      }
    }

    await Future.wait([
      if (whole)
        snap(
          'tracks',
          Op.library,
          params: const {'kind': 'tracks'},
          field: 'tracks',
          parse: track,
          show: (items) => lib.tracks = items,
        )
      else if (s.can(Op.liked))
        snap(
          'tracks',
          Op.liked,
          field: 'tracks',
          parse: track,
          show: (items) => lib.tracks = items,
        ),
      if (whole || s.can(Op.savedAlbums))
        snap(
          'albums',
          whole ? Op.library : Op.savedAlbums,
          params: whole ? const {'kind': 'albums'} : const {},
          field: whole ? 'albums' : null,
          parse: album,
          show: (items) => lib.albums = items,
        ).then((_) {
          if (!stale()) return _fillReleased(s, lib, stale);
        }),
      if (s.can(Op.playlists))
        snap(
          'playlists',
          Op.playlists,
          paged: false,
          parse: m.Playlist.fromJson,
          show: (items) {
            lib.playlists = items;
            _syncLibraryPlaylists(s.id, items);
          },
        ),
      if (useFollowed)
        snap(
          'artists',
          Op.followedArtists,
          params: const {'limit': 50},
          field: 'artists',
          cacheName: 'followedArtists',
          parse: (j) => followed(m.Artist.fromJson(j)),
          show: (items) => artists = items,
        )
      else if (whole)
        snap(
          'artists',
          Op.library,
          params: const {'kind': 'artists'},
          field: 'artists',
          parse: m.Artist.fromJson,
          show: (items) => artists = items,
        ),
    ]);
    if (stale()) return;
    // 曲库来自「我喜欢的歌」端点的源：整库都是已喜欢，直接记为本地喜欢并落盘。
    if (!whole && s.can(Op.liked)) _seedLikedCatalog(lib.tracks);
    artistsChanged();
    notifyListeners();
    await checkLiked(lib.tracks);
  }

  /// 专辑发行日期的缓存（专辑 id → yyyy-MM-dd，查过但不知道的是空串），
  /// 存在缓存目录里，免得每次启动都去查一遍专辑详情。
  Map<String, String>? _released;
  File get _releasedFile => File(p.join(_cacheDir(), 'released.json'));

  Map<String, String> _releasedCache() {
    if (_released != null) return _released!;
    try {
      final j = jsonDecode(_releasedFile.readAsStringSync()) as Map;
      return _released = j.cast<String, String>();
    } catch (_) {
      return _released = {};
    }
  }

  /// 音乐库列表没带发行日期的专辑，逐个查专辑详情补上，查完一起换上去。
  Future<void> _fillReleased(
    Source s,
    SourceLibrary lib,
    bool Function() stale,
  ) async {
    if (!s.can(Op.album)) return;
    final cache = _releasedCache();
    final todo = [
      for (final a in lib.albums)
        if (a.released == null && !cache.containsKey(a.id)) a.id,
    ];
    if (todo.isEmpty) return;
    final prefix = '@${s.id}/';
    var next = 0;
    Future<void> worker() async {
      while (next < todo.length && !stale()) {
        final id = todo[next++];
        try {
          final page = await s.album(id.substring(prefix.length));
          cache[id] = page.album.released;
        } catch (_) {
          // 查不到就下次再试
        }
      }
    }

    await Future.wait([for (var i = 0; i < 6; i++) worker()]);
    try {
      _releasedFile.parent.createSync(recursive: true);
      _releasedFile.writeAsStringSync(jsonEncode(cache));
    } catch (_) {}
    if (stale()) return;
    lib.albums = List.unmodifiable([
      for (final a in lib.albums) _withCachedRelease(a),
    ]);
    for (final a in lib.albums) {
      if (_remoteAlbums.containsKey(a.id)) _remoteAlbums[a.id] = a;
    }
  }

  Album _withCachedRelease(Album a) {
    if (a.released != null) return a;
    final d = DateTime.tryParse(_releasedCache()[a.id] ?? '');
    return d == null ? a : a.withReleased(d);
  }

  Album _shelfAlbum(String source, m.Album a) {
    final id = '@$source/${a.id}';
    final first = a.artists.firstOrNull;
    final al = _withCachedRelease(
      Album(
        id: id,
        title: a.name,
        artist: a.artists.map((x) => x.name).join(', '),
        artistImage: first?.imageUrl ?? '',
        cover: a.imageUrl,
        year: a.year ?? 0,
        added: DateTime.tryParse(a.added)?.toLocal(),
        released: DateTime.tryParse(a.released),
        copyright: a.copyright,
        contentRating: a.contentRating,
        // 不知道曲目数，书脊宽度按 id 散开在设计稿的 42~64 之间
        spine: 42 + (a.id.hashCode % 23).abs().toDouble(),
        artistRoute: first == null || first.id.isEmpty
            ? ''
            : remoteRoute('artist', source, first.id),
      ),
    );
    if (!_remoteAlbums.containsKey(id)) _rememberRemoteAlbum(id, al);
    return al;
  }

  /// 列表里的艺人：源给的全部艺人，或者从歌曲、专辑里统计出来的；按歌曲数
  /// （没有歌曲时按专辑数）从多到少。
  List<LibraryArtist> _libraryArtists(
    String source,
    SourceLibrary lib,
    List<m.Artist> given,
  ) {
    final count = <String, int>{}, cover = <String, String>{};
    final found = <String, m.Artist>{};
    String k(m.Artist a) => a.id.isNotEmpty ? a.id : a.name.toLowerCase();

    m.Artist preferAvatar(m.Artist previous, m.Artist next) =>
        previous.imageUrl.isEmpty && next.imageUrl.isNotEmpty
        ? m.Artist(
            id: previous.id,
            name: previous.name,
            imageUrl: next.imageUrl,
            images: next.images,
            following: previous.following || next.following,
          )
        : previous;

    for (final t in lib.tracks) {
      for (final a in t.ref?.artists ?? const <m.Artist>[]) {
        count[k(a)] = (count[k(a)] ?? 0) + 1;
        final key = k(a);
        found[key] = preferAvatar(found[key] ?? a, a);
        if (t.cover.isNotEmpty) cover.putIfAbsent(key, () => t.cover);
      }
    }
    final byName = <String, String>{};
    for (final al in lib.albums) {
      for (final n in al.artist.split(', ')) {
        byName.putIfAbsent(n.toLowerCase(), () => al.cover);
        if (lib.tracks.isEmpty) {
          count[n.toLowerCase()] = (count[n.toLowerCase()] ?? 0) + 1;
          found.putIfAbsent(n.toLowerCase(), () => m.Artist(id: '', name: n));
        }
      }
    }
    final list = given.isNotEmpty ? given : found.values.toList();
    // Rows are keyed by id or name in the UI. Merge duplicate entries from paged
    // sources so keys stay unique without losing a later avatar.
    final unique = <String, m.Artist>{};
    for (final a in list) {
      if (a.name.isEmpty) continue;
      final key = k(a);
      final previous = unique[key];
      unique[key] = previous == null ? a : preferAvatar(previous, a);
    }
    final out = [
      for (final a in unique.values)
        LibraryArtist(
          id: a.id,
          name: a.name,
          cover: a.imageUrl.isNotEmpty
              ? a.imageUrl
              : cover[k(a)] ?? byName[a.name.toLowerCase()] ?? '',
          hasAvatar: a.imageUrl.isNotEmpty,
          route: a.id.isEmpty ? '' : remoteRoute('artist', source, a.id),
          weight: count[k(a)] ?? count[a.name.toLowerCase()] ?? 0,
        ),
    ]..sort((a, b) => b.weight.compareTo(a.weight));
    return out;
  }

  /// 播放一张专辑；插件的专辑还没取过曲目时先取。
  Future<void> playAlbumById(String id, {bool? shuffled}) async {
    if (albumTracks(id)?.isNotEmpty ?? false) {
      return playAlbum(id, shuffled: shuffled);
    }
    final i = id.indexOf('/');
    if (!id.startsWith('@') || i < 2) return;
    final s = sources[id.substring(1, i)];
    if (s == null) return;
    try {
      putAlbum(s.id, await s.album(id.substring(i + 1)));
      playAlbum(id, shuffled: shuffled);
    } on SourceError catch (e) {
      showToast(e.reason.isEmpty ? L.toastPlayAlbumFailed : e.reason);
    }
  }

  /// 播放一个歌单。
  Future<void> playPlaylist(String source, String id, {bool? shuffled}) async {
    if (source == 'local' && hasLocalPlaylist(id)) {
      final pl = localPlaylist(id)!;
      final tracks = localPlaylistTracks(pl);
      if (tracks.isEmpty) return;
      playList(
        tracks,
        from: 'playlist:local/$id',
        name: pl.title,
        shuffled: shuffled,
      );
      return;
    }
    final s = sources[source];
    if (s == null) return;
    try {
      final p = await s.playlist(id);
      playList(
        [
          for (final t in p.tracks)
            if (!t.unavailable) Track.of(t.withSource(source)),
        ],
        from: 'playlist:$source/$id',
        name: p.name,
        shuffled: shuffled,
      );
    } on SourceError catch (e) {
      showToast(e.reason.isEmpty ? L.toastPlayPlaylistFailed : e.reason);
    }
  }

  /// 播放一位艺人的所有歌曲。
  Future<void> playArtist(
    String source, {
    required String id,
    required String name,
    bool? shuffled,
    bool shuffleOrder = false,
  }) async {
    final s = sources[source];
    List<Track> tracks = const [];
    if (s != null && id.isNotEmpty && s.can(Op.artist)) {
      try {
        final page = await getData(DataReq.artist(source, id));
        tracks = [
          for (final t in page.tracks)
            if (!t.unavailable) Track.of(t.withSource(source)),
        ];
      } on SourceError catch (e) {
        tracks = _libraryTracksForArtist(source, id: id, name: name);
        if (tracks.isEmpty) {
          showToast(e.reason.isEmpty ? L.stateLoadFailed : e.reason);
          return;
        }
      }
    }
    if (tracks.isEmpty) {
      tracks = _libraryTracksForArtist(source, id: id, name: name);
    }
    if (tracks.isEmpty) return;
    final list = shuffleOrder ? (List.of(tracks)..shuffle()) : tracks;
    final key = id.isNotEmpty ? id : name.toLowerCase();
    playList(list, from: 'artist:$source/$key', name: name, shuffled: shuffled);
  }

  /// 随机播放一位艺人的所有歌曲。
  Future<void> playArtistShuffle(
    String source, {
    required String id,
    required String name,
  }) => playArtist(source, id: id, name: name, shuffleOrder: true);

  List<Track> _libraryTracksForArtist(
    String source, {
    required String id,
    required String name,
  }) {
    final lib = _libraries[source];
    if (lib == null) return const [];
    final lower = name.toLowerCase();
    return [
      for (final t in lib.tracks)
        if (_trackHasArtist(t, id: id, lowerName: lower)) t,
    ];
  }

  bool _trackHasArtist(
    Track t, {
    required String id,
    required String lowerName,
  }) {
    final artists = t.ref?.artists;
    if (artists != null && artists.isNotEmpty) {
      return artists.any(
        (a) =>
            (id.isNotEmpty && a.id == id) || a.name.toLowerCase() == lowerName,
      );
    }
    return t.artist.split(', ').any((n) => n.trim().toLowerCase() == lowerName);
  }

  // ───── 搜索记录 ─────
  // 最近搜索的词、从搜索结果里点开过的东西，存在 search_history.json。

  static String _historyPath() => p.join(supportDir(), 'search_history.json');

  late List<String> searchQueries;
  late List<SearchHit> searchHits;

  void _loadSearchHistory() {
    searchQueries = [];
    searchHits = [];
    try {
      final f = File(_historyPath());
      if (!f.existsSync()) return;
      final j = (jsonDecode(f.readAsStringSync()) as Map)
          .cast<String, Object?>();
      searchQueries = [
        for (final x in j['queries'] as List? ?? const [])
          if (x is String && x.isNotEmpty) x,
      ];
      searchHits = [
        for (final x in j['hits'] as List? ?? const [])
          if (x is Map) SearchHit.fromJson(x.cast()),
      ];
    } catch (e) {
      debugPrint('search history: $e');
    }
  }

  void _saveSearchHistory() {
    try {
      final f = File(_historyPath());
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(
        jsonEncode({
          'queries': searchQueries,
          'hits': [for (final h in searchHits) h.toJson()],
        }),
      );
    } catch (e) {
      debugPrint('search history: $e');
    }
  }

  /// 记下一个搜过的词，放到最前面。
  void rememberQuery(String q) {
    q = q.trim();
    if (q.isEmpty) return;
    searchQueries = [
      q,
      ...searchQueries.where((x) => x != q),
    ].take(12).toList();
    _saveSearchHistory();
    notifyListeners();
  }

  /// 记下从搜索结果里点开的东西，放到最前面。
  void rememberHit(SearchHit h) {
    searchHits = [
      h,
      ...searchHits.where((x) => x.key != h.key),
    ].take(8).toList();
    _saveSearchHistory();
    notifyListeners();
  }

  void forgetHit(SearchHit h) {
    searchHits = searchHits.where((x) => x.key != h.key).toList();
    _saveSearchHistory();
    notifyListeners();
  }

  void clearSearchQueries() {
    searchQueries = [];
    _saveSearchHistory();
    notifyListeners();
  }

  /// 某个源的热门搜索（缓存一小时）。源不支持或取不到就是空的。
  Future<List<m.HotSearch>> hotSearches(String source) {
    final s = sources[source];
    if (s == null || !s.can(Op.hotSearches)) return Future.value(const []);
    return getData(DataReq.hotSearches(source))
        .catchError((Object e) => <m.HotSearch>[]);
  }

  // ───── 播放器 ─────
  // 队列里的歌交给 AudioEngine 播放。
  List<Track> queue = [];

  /// 队列里有能播的歌。
  bool get hasQueue => queue.any((t) => t.ref != null);
  int index = const int.fromEnvironment('TRACK');

  /// 当前这首；队列为空时是一首空白的歌（界面不显示播放器）。
  Track get track => queue.isEmpty ? Track.none : queue[index];
  @visibleForTesting
  Track? get nextTrack {
    if (index + 1 < queue.length) return queue[index + 1];
    if (queue.isEmpty) return null;
    if (repeatMode == RepeatMode.one) return queue[index];
    if (repeatMode == RepeatMode.all) return queue.first;
    return null;
  }

  /// 接下来要放的歌。
  List<Track> get upNext => hasQueue ? queue.sublist(index + 1) : const [];

  bool playing = false;

  // ───── 记住播放状态 ─────
  // 队列、第几首、进度、来源存在 player.json；下次启动恢复成暂停状态。
  // 只存真实歌曲，没放过真实歌曲就什么都不存，悬浮播放器也不显示。

  static String _playerPath() => p.join(supportDir(), 'player.json');
  late final _playerStore = AsyncAtomicStateStore<PlayerStateSnapshot>(
    path: _playerPath(),
    encode: encodePlayerStateSnapshot,
    onError: (e) => debugPrint('player: $e'),
  );
  Timer? _playerSave;
  bool _playerStateDirty = false;
  bool _playerStructureDirty = false;
  bool _disposed = false;

  void _restorePlayer() {
    try {
      final f = File(_playerPath());
      if (!f.existsSync()) return;
      final j = (jsonDecode(f.readAsStringSync()) as Map)
          .cast<String, Object?>();
      final ts = [
        for (final x in j['tracks'] as List? ?? const [])
          if (x is Map) Track.of(m.Track.fromJson(x.cast())),
      ];
      if (ts.isEmpty) return;
      queue = ts;
      index = ((j['index'] as num?)?.toInt() ?? 0).clamp(0, ts.length - 1);
      position = ((j['position'] as num?)?.toDouble() ?? 0).clamp(
        0,
        track.seconds.toDouble(),
      );
      queueFrom = j['from'] as String? ?? '';
      _queueName = j['name'] as String? ?? '';
      shuffle = j['shuffle'] == true;
      if (shuffle) _unshuffled = _restoreUnshuffled(j['unshuffled'], ts);
      repeatMode = _parseRepeatMode(j['repeat']);
      playing = false;
    } catch (e) {
      debugPrint('player: $e');
    }
  }

  static RepeatMode _parseRepeatMode(Object? raw) => switch (raw) {
    false || 'off' => RepeatMode.off,
    'one' => RepeatMode.one,
    true || 'all' || null => RepeatMode.all,
    _ => RepeatMode.all,
  };

  List<Track>? _restoreUnshuffled(Object? raw, List<Track> tracks) {
    if (raw is! List) return null;
    final seen = <int>{};
    final original = <Track>[];
    for (final i in raw) {
      if (i is! int || i < 0 || i >= tracks.length || !seen.add(i)) {
        return null;
      }
      original.add(tracks[i]);
    }
    return original;
  }

  /// 播放进度变了：最多每 2 秒写一次。
  void _savePlayerSoon() {
    if (_disposed || !hasQueue) return;
    _playerStateDirty = true;
    if (_playerSave?.isActive ?? false) return;
    _playerSave = Timer(const Duration(seconds: 2), _savePlayer);
  }

  PlayerStateSnapshot _playerSnapshot() {
    final real = [
      for (final t in queue)
        if (t.ref != null) t,
    ];
    final original = _unshuffled;
    return PlayerStateSnapshot(
      tracks: [for (final t in real) t.ref!],
      unshuffled: shuffle && original != null
          ? _unshuffledIndices(real, original)
          : null,
      index: math.max(0, real.indexOf(track)),
      position: position.floorToDouble(),
      from: queueFrom,
      name: _queueName,
      shuffle: shuffle,
      repeat: repeatMode.name,
    );
  }

  void _playerStructureChanged() {
    if (_disposed || !hasQueue) return;
    _playerStructureDirty = true;
  }

  void _savePlayer() {
    if (!hasQueue) return;
    _playerSave?.cancel();
    _playerStateDirty = false;
    _playerStore.schedule(_playerSnapshot());
  }

  Future<void> flushPlayerState() {
    _playerSave?.cancel();
    if (_playerStateDirty) {
      _playerStateDirty = false;
      if (hasQueue) return _playerStore.flush(_playerSnapshot());
    }
    return _playerStore.waitForIdle();
  }

  List<int> _unshuffledIndices(List<Track> tracks, List<Track> original) {
    final indices = <Track, List<int>>{};
    for (var i = tracks.length - 1; i >= 0; i--) {
      (indices[tracks[i]] ??= []).add(i);
    }
    return [
      for (final t in original)
        if (indices[t] case final positions? when positions.isNotEmpty)
          positions.removeLast(),
    ];
  }

  /// 当前队列是从哪里放的：`album:<专辑 id>`、`playlist:<源>/<歌单 id>`、
  /// `library`（音乐库的歌曲）；其他（一组歌、示例队列）为空。
  /// Session-only queue lock: freezes queue contents and order.
  bool queueLocked = false;

  void toggleQueueLock() {
    queueLocked = !queueLocked;
    notifyListeners();
  }

  bool _blockedByQueueLock() {
    if (!queueLocked) return false;
    showToast(L.queueLocked);
    return true;
  }

  String queueFrom = '';

  /// 「正在播放 · 来自 …」里的名字：专辑名、歌单名、「音乐库」等；空的不显示。
  /// 音乐库的名字显示时才翻译：存下来的是放歌时的语言，换语言后会对不上。
  String get queueName => switch (queueFrom) {
    'library' => L.navLibrary,
    'liked' => L.tabLiked,
    _ => _queueName,
  };
  String _queueName = '';

  /// 「来自 …」能点进去的页面：来源是专辑或歌单时有，电台、搜索结果、音乐库这类没有。
  String? get queueFromRoute {
    final f = queueFrom;
    if (f.startsWith('album:') && f.length > 6) {
      return albumRoute(f.substring(6));
    }
    if (f.startsWith('playlist:')) {
      final v = f.substring(9);
      final i = v.indexOf('/');
      if (i > 0) {
        return remoteRoute('playlist', v.substring(0, i), v.substring(i + 1));
      }
    }
    return null;
  }

  /// 一首歌的专辑页；源不支持或不知道是哪张专辑时为 null。
  String? albumRouteOf(Track t) {
    final r = t.ref;
    if (r == null || r.album.id.isEmpty) return null;
    final s = sources[r.source];
    if (s == null || !s.can(Op.album)) return null;
    return remoteRoute('album', r.source, r.album.id);
  }

  /// 某个源里一位艺人的页面；源不支持或没有 id 时为 null。
  String? artistRouteFor(String source, String id) {
    final s = sources[source];
    if (id.isEmpty || s == null || !s.can(Op.artist)) return null;
    return remoteRoute('artist', source, id);
  }

  /// 去某个页面；正在播放开着就先收起。
  void open(String route) {
    npOpen = false;
    go(route);
    notifyListeners();
  }

  /// 随机播放前的队列顺序，关掉随机时恢复。
  List<Track>? _unshuffled;

  /// 播放进度（秒）。单独做成 ValueNotifier，只让进度相关的组件每帧重建。
  final ValueNotifier<double> pos = ValueNotifier(0);

  /// 每次跳转、切歌、播放/暂停都加一；歌词平滑时钟用它判断是否要硬重锚。
  int seekRevision = 0;
  double get position => pos.value;
  set position(double v) => pos.value = v;

  /// Current track's duration in seconds, if known.
  double get playbackDuration => track.seconds > 0
      ? track.seconds.toDouble()
      : (_engineOnTrack ? _engineSeconds : 0);
  double get progress {
    final total = playbackDuration;
    return total == 0 ? 0 : (position / total).clamp(0.0, 1.0);
  }

  /// 滑块位置；实际响度按 AudioEngine.mpvVolume 的指数曲线换算。
  /// 0.72 约 −11 dB，和改曲线前默认的 0.65 一样响。
  // 音量和静音记在 prefs 里，重启后还是上次的
  double volume = ((_prefs()['volume'] as num?) ?? 0.72).toDouble().clamp(
    0.0,
    1.0,
  );
  bool muted = _prefs()['muted'] == true;
  Timer? _volumeSave;

  // ───── Output device / speed / system volume (S8) ─────
  static const playbackRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

  static double _playbackRateOf(Object? raw) {
    final v = raw is num ? raw.toDouble() : 1.0;
    return v.isFinite ? v.clamp(0.5, 2.0).toDouble() : 1.0;
  }

  double playbackRate = _playbackRateOf(_prefs()['playbackRate']);
  String audioDevice = _prefs()['audioDevice'] is String
      ? _prefs()['audioDevice'] as String
      : '';
  bool systemVolume = _prefs()['systemVolume'] == true;
  bool systemVolumeAvailable = false;
  @visibleForTesting
  SystemVolume systemVolumeController = SystemVolume();
  List<({String id, String name})> audioDevices = const [];

  void setPlaybackRate(double rate) {
    final next = _playbackRateOf(rate);
    if (next == playbackRate) return;
    playbackRate = next;
    _savePrefs({'playbackRate': next});
    _engine?.setRate(next);
    notifyListeners();
  }

  void setAudioDevice(String id) {
    final next = audioDevices.any((d) => d.id == id) ? id : '';
    if (audioDevice == next) return;
    audioDevice = next;
    _savePrefs({'audioDevice': next});
    _engine?.setAudioDevice(next);
    notifyListeners();
  }

  Future<void> refreshAudioDevices() async {
    if (_engine == null && !AudioEngine.initialized) {
      audioDevices = const [];
      notifyListeners();
      return;
    }
    final engine = _eng;
    List<({String id, String name})> list;
    try {
      list = await engine.audioDevices();
    } catch (_) {
      list = const [];
    }
    audioDevices = list;
    if (audioDevice.isNotEmpty &&
        list.isNotEmpty &&
        !list.any((d) => d.id == audioDevice)) {
      // Saved device disappeared: fall back to auto, clear pref, no error.
      audioDevice = '';
      _savePrefs({'audioDevice': ''});
      await engine.setAudioDevice('');
      if (playing) pause();
    } else if (audioDevice.isNotEmpty && list.any((d) => d.id == audioDevice)) {
      await engine.setAudioDevice(audioDevice);
    }
    notifyListeners();
  }

  Future<void> _onAudioDevicesChanged() => refreshAudioDevices();

  Future<void> _applyAudioDeviceAfterRestore() async {
    if (audioDevice.isNotEmpty) {
      final engine = _engine;
      if (engine != null) await engine.setAudioDevice(audioDevice);
    }
    await refreshAudioDevices();
  }

  Future<void> probeSystemVolume() async {
    final ok = await systemVolumeController.probe();
    systemVolumeAvailable = ok;
    notifyListeners();
  }

  void setSystemVolume(bool on) {
    if (systemVolume == on) return;
    systemVolume = on;
    _savePrefs({'systemVolume': on});
    notifyListeners();
  }

  void _syncSystemVolumeToSink() {
    if (!systemVolume || !systemVolumeAvailable) return;
    final pct = (volume * 100).round().clamp(0, 100);
    unawaited(systemVolumeController.setVolumePercent(pct));
  }

  void _syncSystemMuteToSink() {
    if (!systemVolume || !systemVolumeAvailable) return;
    unawaited(systemVolumeController.setMute(muted));
  }

  /// 拖音量条时一直在变，停下来半秒后再写盘。
  void _saveVolumeSoon() {
    _volumeSave?.cancel();
    _volumeSave = Timer(
      const Duration(milliseconds: 500),
      () => _savePrefs({'volume': volume, 'muted': muted}),
    );
  }

  bool shuffle = false;
  RepeatMode repeatMode = RepeatMode.all;

  /// Backwards-compatible getter: true when repeat is on (all or one).
  bool get repeat => repeatMode != RepeatMode.off;
  final Set<String> liked = {};

  static String _likedPath() => p.join(supportDir(), 'liked.json');

  Set<String> _loadLiked() {
    try {
      return LikedStore(_likedPath()).load();
    } catch (e) {
      debugPrint('liked: $e');
      return <String>{};
    }
  }

  void _saveLiked() {
    try {
      LikedStore(_likedPath()).save(liked);
    } catch (e) {
      debugPrint('liked: $e');
    }
  }

  /// 修改本地喜欢集合并立即落盘（MCP 等直接改 liked 的调用方用）。
  void setLiked(String key, bool on) {
    on ? liked.add(key) : liked.remove(key);
    _saveLiked();
  }

  // ───── Backup / restore ─────

  /// S8 hooks the audio-device applier here; guarded no-op until then.
  @visibleForTesting
  Future<void> Function()? audioDeviceApplier;

  Uint8List exportBackupBytes() => buildBackupZip(supportDir());

  String _pluginDiagnosticsSnapshotText() {
    final out = StringBuffer();
    final seen = <String>{};
    void add(String label, String dir, [PluginDiagnostics? direct]) {
      if (!seen.add(dir)) return;
      final d = direct ?? existingPluginDiagnostics(dir);
      if (d == null || d.entries.isEmpty) return;
      out.writeln('# $label');
      out.write(d.asText((at) => at.toUtc().toIso8601String()));
      out.writeln();
    }

    for (final s in plugins) {
      add(s.info.id, s.dir);
    }
    for (final e in disabledPlugins.entries) {
      add(e.key, p.join(pluginsDir(), e.key));
    }
    for (final e in _pluginDiagnostics.all.entries) {
      add(p.basename(e.key), e.key, e.value);
    }
    return out.toString().trim();
  }

  /// Diagnostics bundle: logs.txt + prefs-scrubbed.json + system.txt (+ plugins.txt).
  Uint8List exportDiagnosticsBytes() {
    final system = [
      'appVersion: $appVersion',
      'os: ${Platform.operatingSystem}',
      'osVersion: ${Platform.operatingSystemVersion}',
      'dart/flutter: ${Platform.version}',
      'locale: ${Platform.localeName}',
      'processors: ${Platform.numberOfProcessors}',
    ].join('\n');
    return buildDiagnosticsZip(
      logs: AppLog.readTail(),
      prefs: _prefs(),
      system: system,
      plugins: _pluginDiagnosticsSnapshotText(),
    );
  }

  /// Validates the whole bundle before writing anything, snapshots the current
  /// data into backup/pre-restore-*.zip, writes the restored stores + prefs
  /// overlay atomically, then reloads everything in-place.
  Future<void> restoreBackupBytes(List<int> bytes, {DateTime? now}) async {
    final parsed = parseBackupBytes(bytes);
    final support = supportDir();
    writePreRestoreZip(support, now: now);
    final likedPath = p.join(support, 'liked.json');
    final playlogPath = p.join(support, 'playlog.json');
    final playlistsPath = p.join(support, 'playlists.json');
    final rawPaths = [_prefsPath(), likedPath, playlogPath, playlistsPath];
    final before = <String, List<int>?>{
      for (final path in rawPaths)
        path: File(path).existsSync() ? File(path).readAsBytesSync() : null,
    };
    final currentPrefs = _prefs().cast<String, Object?>();
    final nextPrefs = overlayRestoredPrefs(currentPrefs, parsed.prefs);
    try {
      atomicWriteStringSync(likedPath, parsed.likedJson);
      atomicWriteStringSync(playlogPath, parsed.playlogJson);
      atomicWriteStringSync(playlistsPath, parsed.playlistsJson);
      atomicWriteStringSync(_prefsPath(), jsonEncode(nextPrefs));
    } catch (_) {
      // Roll back any partially written canonical files.
      for (final e in before.entries) {
        try {
          final data = e.value;
          if (data == null) {
            final f = File(e.key);
            if (f.existsSync()) f.deleteSync();
          } else {
            atomicWriteBytesSync(e.key, data);
          }
        } catch (_) {}
      }
      rethrow;
    }

    // Reload stores in-place (live apply, no restart).
    liked
      ..clear()
      ..addAll(_loadLiked());
    playEvents
      ..clear()
      ..addAll(_loadPlaylog());
    localPlaylists
      ..clear()
      ..addAll(_loadLocalPlaylists());
    _syncLocalSavedPlaylists();

    final prefsMap = _prefs();
    _theme = AppTheme.fromKey(prefsMap['theme']);
    _swatch = _swatchIndexOf(prefsMap['swatch']);
    applyTheme();
    lang = AppLanguage.byCode(
      prefsMap['lang'] is String ? prefsMap['lang'] as String : 'system',
    ).code;
    eq = EqSettings.fromJson(prefsMap['eq']);
    autoEqProfile = prefsMap['autoeqProfile'] is String
        ? prefsMap['autoeqProfile'] as String
        : '';
    reduceMotion = prefsMap['reduceMotion'] == true;
    showLibraryFolders = prefsMap['showLibraryFolders'] == true;
    playbackRate = _playbackRateOf(prefsMap['playbackRate']);
    audioDevice = prefsMap['audioDevice'] is String
        ? prefsMap['audioDevice'] as String
        : '';
    systemVolume = prefsMap['systemVolume'] == true;
    final engine = _engine;
    if (engine != null) {
      await engine.setEq(eq);
      await engine.setRate(playbackRate);
    }
    shortcuts = ShortcutConfig.fromJson(prefsMap['shortcuts']);
    mcpConfig = McpConfig.fromJson(prefsMap['mcp']);
    try {
      await mcp.applyConfig(mcpConfig);
    } catch (e) {
      debugPrint('mcp restore: $e');
    }
    final oldFolders = musicFolders;
    final oldExcluded = excludedFolders;
    final oldHidden = hiddenTracks;
    musicFolders = [
      for (final x
          in (prefsMap['musicFolders'] as List?) ?? defaultMusicFolders())
        '$x',
    ];
    excludedFolders = [
      for (final x in (prefsMap['excludedFolders'] as List? ?? const []))
        if (x is String && x.trim().isNotEmpty) p.normalize(x),
    ];
    hiddenTracks = [
      for (final x in (prefsMap['hiddenTracks'] as List? ?? const []))
        if (x is String && x.isNotEmpty) x,
    ];
    _sourceId = prefsMap['source'] is String
        ? prefsMap['source'] as String
        : 'local';
    await loadPlugins();
    final applyAudio = audioDeviceApplier;
    if (applyAudio != null) await applyAudio();
    if (local != null) {
      final filterChanged =
          !listEquals(oldExcluded, excludedFolders) ||
          !listEquals(oldHidden, hiddenTracks);
      if (filterChanged) _refreshLocalFilter();
      if (!listEquals(oldFolders, musicFolders) || filterChanged) {
        unawaited(loadLibrary());
      }
    }
    notifyListeners();
  }

  // ───── Local (offline) playlists ─────
  final List<LocalPlaylist> localPlaylists = [];

  static String _localPlaylistsPath() => p.join(supportDir(), 'playlists.json');

  List<LocalPlaylist> _loadLocalPlaylists() {
    try {
      return LocalPlaylistStore(_localPlaylistsPath()).load();
    } catch (e) {
      debugPrint('playlists: $e');
      return [];
    }
  }

  void _saveLocalPlaylists() {
    try {
      LocalPlaylistStore(_localPlaylistsPath()).save(localPlaylists);
    } catch (e) {
      debugPrint('playlists: $e');
    }
    _syncLocalSavedPlaylists();
    notifyListeners();
  }

  void _syncLocalSavedPlaylists() {
    savedPlaylists.removeWhere((k) => k.startsWith('local/'));
    for (final pl in localPlaylists) {
      savedPlaylists.add('local/${pl.id}');
    }
  }

  bool hasLocalPlaylist(String id) => localPlaylists.any((pl) => pl.id == id);

  LocalPlaylist? localPlaylist(String id) {
    for (final pl in localPlaylists) {
      if (pl.id == id) return pl;
    }
    return null;
  }

  String localPlaylistCover(LocalPlaylist pl) {
    final f = pl.coverFile;
    if (f == null || f.isEmpty) return '';
    return File(f).existsSync() ? f : '';
  }

  m.Playlist localPlaylistModel(LocalPlaylist pl) => m.Playlist(
    id: pl.id,
    name: pl.title,
    imageUrl: localPlaylistCover(pl),
    trackCount: pl.trackKeys.length,
    mine: true,
    owner: '',
  );

  /// Local playlists for the active local source: pinned first, then manual
  /// (store) order. Plugin sources return their library playlists.
  List<m.Playlist> get playlists {
    if (sourceId == 'local') {
      final sorted = [
        ...localPlaylists.where((p) => p.pinned),
        ...localPlaylists.where((p) => !p.pinned),
      ];
      return List.unmodifiable([
        for (final pl in sorted) localPlaylistModel(pl),
      ]);
    }
    return library?.playlists ?? const [];
  }

  Future<({LocalPlaylist? playlist, int added, List<String> skipped})>
  importM3u(String text, {String baseDir = '', String title = ''}) async {
    final localPaths = <String, String>{};
    final l = local;
    if (l != null) {
      for (final e in l.entries) {
        final t = Track.of(l.track(e));
        localPaths[p.normalize(e.path)] = t.key;
      }
    }
    final urls = <String, String>{};
    for (final t in library?.tracks ?? const <Track>[]) {
      final r = t.ref;
      if (r == null) continue;
      if (r.source == 'local' && r.id.isNotEmpty) {
        localPaths.putIfAbsent(p.normalize(r.id), () => t.key);
      }
      if (r.url.isNotEmpty) urls[r.url] = t.key;
    }
    final res = resolveM3u(
      text,
      baseDir: baseDir,
      localPaths: localPaths,
      urls: urls,
    );
    LocalPlaylist? pl;
    if (res.keys.isNotEmpty) {
      final name = title.trim().isEmpty ? 'Imported' : title.trim();
      pl = createLocalPlaylist(name, trackKeys: res.keys);
    }
    return (playlist: pl, added: res.keys.length, skipped: res.skipped);
  }

  /// Resolve stored local track keys against the local library.
  List<Track> localPlaylistTracks(LocalPlaylist pl) {
    final byKey = <String, Track>{};
    final l = local;
    if (l != null) {
      for (final e in l.entries) {
        final t = Track.of(l.track(e));
        byKey[t.key] = t;
      }
    }
    for (final t in library?.tracks ?? const <Track>[]) {
      byKey.putIfAbsent(t.key, () => t);
    }
    return [for (final k in pl.trackKeys) ?byKey[k]];
  }

  String _newLocalPlaylistId() {
    final base = 'lp${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    var id = base;
    var n = 1;
    while (hasLocalPlaylist(id)) {
      id = '$base-${n++}';
    }
    return id;
  }

  LocalPlaylist createLocalPlaylist(
    String title, {
    Iterable<String> trackKeys = const [],
  }) {
    final pl = LocalPlaylist(
      id: _newLocalPlaylistId(),
      title: title.trim(),
      trackKeys: [...trackKeys],
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    localPlaylists.add(pl);
    _saveLocalPlaylists();
    return pl;
  }

  bool renameLocalPlaylist(String id, String title) {
    final pl = localPlaylist(id);
    final clean = title.trim();
    if (pl == null || clean.isEmpty || pl.title == clean) return false;
    pl.title = clean;
    _saveLocalPlaylists();
    return true;
  }

  bool deleteLocalPlaylist(String id) {
    final i = localPlaylists.indexWhere((pl) => pl.id == id);
    if (i < 0) return false;
    final pl = localPlaylists.removeAt(i);
    final cover = pl.coverFile;
    if (cover != null && cover.isNotEmpty) {
      try {
        final f = File(cover);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
    _saveLocalPlaylists();
    return true;
  }

  bool addTrackToLocalPlaylist(String id, String trackKey) {
    final pl = localPlaylist(id);
    if (pl == null || trackKey.isEmpty) return false;
    if (!pl.trackKeys.contains(trackKey)) pl.trackKeys.add(trackKey);
    _saveLocalPlaylists();
    return true;
  }

  bool removeTrackFromLocalPlaylist(String id, String trackKey) {
    final pl = localPlaylist(id);
    if (pl == null) return false;
    final before = pl.trackKeys.length;
    pl.trackKeys.removeWhere((k) => k == trackKey);
    if (pl.trackKeys.length == before) return false;
    _saveLocalPlaylists();
    return true;
  }

  bool moveLocalPlaylistTrack(String id, int from, int to) {
    final pl = localPlaylist(id);
    if (pl == null) return false;
    final n = pl.trackKeys.length;
    if (from < 0 || to < 0 || from >= n || to >= n || from == to) return false;
    final key = pl.trackKeys.removeAt(from);
    pl.trackKeys.insert(to, key);
    _saveLocalPlaylists();
    return true;
  }

  bool setLocalPlaylistPinned(String id, bool pinned) {
    final pl = localPlaylist(id);
    if (pl == null || pl.pinned == pinned) return false;
    pl.pinned = pinned;
    _saveLocalPlaylists();
    return true;
  }

  bool setLocalPlaylistSortOverride(String id, String? sortOverride) {
    final pl = localPlaylist(id);
    if (pl == null || pl.sortOverride == sortOverride) return false;
    pl.sortOverride = sortOverride;
    _saveLocalPlaylists();
    return true;
  }

  /// Copies [sourcePath] into `supportDir/playlist-covers/<id>.<ext>` and updates
  /// the playlist cover. Pass null/empty to clear. Missing source leaves it
  /// unchanged and returns null.
  String? setLocalPlaylistCover(String id, String? sourcePath) {
    final pl = localPlaylist(id);
    if (pl == null) return null;
    final old = pl.coverFile;
    if (sourcePath == null || sourcePath.isEmpty) {
      pl.coverFile = null;
      if (old != null && old.isNotEmpty) {
        try {
          final f = File(old);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
      _saveLocalPlaylists();
      return null;
    }
    final src = File(sourcePath);
    if (!src.existsSync()) return null;
    final safeId = id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final ext = p.extension(sourcePath);
    final dir = Directory(p.join(supportDir(), 'playlist-covers'));
    dir.createSync(recursive: true);
    final target = p.join(dir.path, '$safeId$ext');
    if (p.normalize(sourcePath) != p.normalize(target)) {
      src.copySync(target);
    }
    pl.coverFile = target;
    if (old != null && old != target && old.isNotEmpty) {
      try {
        final f = File(old);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
    _saveLocalPlaylists();
    return target;
  }

  bool get isLiked => liked.contains(track.key);

  // ───── Listening log (on-device only) ─────
  final List<PlayEvent> playEvents = [];

  static String _playlogPath() => p.join(supportDir(), 'playlog.json');

  List<PlayEvent> _loadPlaylog() {
    try {
      return PlayLogStore(_playlogPath()).load();
    } catch (e) {
      debugPrint('playlog: $e');
      return [];
    }
  }

  void _savePlaylog() {
    try {
      PlayLogStore(_playlogPath()).save(playEvents);
    } catch (e) {
      debugPrint('playlog: $e');
    }
  }

  void clearPlaylog() {
    if (playEvents.isEmpty) return;
    playEvents.clear();
    _savePlaylog();
    notifyListeners();
  }

  String _playlogKey = '';
  Track? _playlogTrack;
  double _playlogAccum = 0;
  double _playlogLastPos = 0;
  bool _playlogFired = false;

  /// Start a new play-through for [t] with the position already elapsed
  /// ([pos]) as the baseline; prior partial listening is not credited.
  void _resetPlaylog(Track? t, double pos) {
    _playlogKey = t?.key ?? '';
    _playlogTrack = t;
    _playlogAccum = 0;
    _playlogLastPos = pos;
    _playlogFired = false;
  }

  void _recordPlaySample(Track t, double v, bool isPlaying) {
    if (_playlogKey != t.key || _playlogTrack == null) {
      _resetPlaylog(t, v);
      return;
    }
    if (!isPlaying) {
      _playlogLastPos = v;
      return;
    }
    final delta = v - _playlogLastPos;
    _playlogLastPos = v;
    // Backward jump or >2s forward: treat as a seek, reset baseline, credit 0.
    if (delta <= 0 || delta > 2) return;
    _playlogAccum += delta;
    final duration = playbackDuration;
    if (!_playlogFired && duration > 0 && _playlogAccum >= duration * 0.5) {
      _firePlayEvent(t, duration);
    }
  }

  void _firePlayEvent(Track t, double duration) {
    if (_playlogFired) return;
    _playlogFired = true;
    final ev = PlayEvent(
      ts: DateTime.now().millisecondsSinceEpoch,
      key: t.key,
      title: t.title,
      artist: t.artist,
      album: t.album,
      source: t.ref?.source ?? 'local',
      durationSec: duration,
      listenedSec: _playlogAccum,
    );
    playEvents.add(ev);
    if (playEvents.length > PlayLogStore.maxEvents) {
      playEvents.removeRange(0, playEvents.length - PlayLogStore.maxEvents);
    }
    _savePlaylog();
    notifyListeners();
  }

  PlaybackEngine? _engine;

  /// Creates the playback engine; tests swap in a fake.
  @visibleForTesting
  static PlaybackEngine Function() engineFactory = AudioEngine.new;

  /// 引擎里当前加载的是哪首歌（Track.key）。
  String? _loadedKey;
  bool _skipUnavailableOnLoad = true;
  int _unavailableLoadFailures = 0;

  /// 引擎里真正已经打开的是哪首歌。切歌后、新歌打开前它还是旧歌（或空），
  /// 旧歌的进度和「播完」都不能算到新歌头上。
  String? _engineKey;
  bool get _real => track.ref != null;
  bool get _engineOnTrack => _real && _engineKey == track.key;

  PlaybackEngine get _eng => _engine ??= _makeEngine();

  /// Scrobbling：决定时机，并通知每个导出 nowPlaying / scrobble 的插件。一旦
  /// 算作听够，也告诉歌曲自己的源（played），让它保留播放记录。
  late final _scrobbler = Scrobbler(
    onNowPlaying: (t) => _broadcast(Op.nowPlaying, (s) => s.nowPlaying(t)),
    onScrobble: (t, at, ms) {
      sources[t.source]
          ?.played(t)
          .catchError((Object e) => debugPrint('played ${t.source}: $e'));
      _broadcast(
        Op.scrobble,
        (s) => s.scrobble(t, startedAt: at, playedMs: ms),
      );
    },
    onEnded: (t, at, ms) => _broadcast(
      Op.playEnded,
      (s) => s.playEnded(t, startedAt: at, playedMs: ms),
    ),
  );

  // ── 播放状态（playback） ──
  Timer? _playbackTimer;
  String _playbackSent = '';

  /// 播放状态可能变了：稍等片刻（连续切歌或连点播放只发最后一条），若歌曲与
  /// 播放/暂停和上次发的相同就跳过；[force]（打开新歌、拖动）则一定发。
  void _playbackSoon({bool force = false}) {
    if (!sources.all.any((s) => s.can(Op.playback))) return;
    if (force) _playbackSent = '';
    _playbackTimer?.cancel();
    _playbackTimer = Timer(const Duration(milliseconds: 300), () {
      final r = track.ref;
      final on = r != null && playing;
      final sig = '${r?.key}|$on';
      if (sig == _playbackSent) return;
      _playbackSent = sig;
      final ms = (position * 1000).round();
      _broadcast(
        Op.playback,
        (s) => s.playback(r, playing: on, positionMs: ms),
      );
    });
  }

  void _broadcast(
    String op,
    Future<void> Function(Source s) call, {
    bool Function(Source s)? allowed,
  }) {
    for (final s in sources.all.toList()) {
      if (!s.can(op) || (allowed != null && !allowed(s))) continue;
      // 上报失败不用打扰用户；插件自己会重试和离线补发
      call(s).catchError((Object e) => debugPrint('$op ${s.id}: $e'));
    }
  }

  /// 只读播放状态（供 `host.player.current()` 使用），时间单位为毫秒；
  /// 接收方可在 `playing` 为 true 时用 `updatedAt` 推算当前位置。
  Map<String, Object?> playerStateSnapshot() {
    final ref = track.ref;
    final durationMs = ref == null
        ? 0
        : ref.duration > 0
        ? ref.duration
        : _msFromSeconds(playbackDuration);
    return {
      'track': ref?.toJson(),
      'playing': ref != null && playing,
      'position': ref == null ? 0 : _msFromSeconds(position),
      if (durationMs > 0) 'duration': durationMs,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    };
  }

  static int _msFromSeconds(double seconds) =>
      seconds.isFinite && seconds > 0 ? (seconds * 1000).round() : 0;

  /// 只读当前歌词快照（供 `host.player.lyrics()` 和 `lyricsChanged` 使用）。
  Map<String, Object?> playerLyricsSnapshot() {
    final ref = track.ref;
    final key = track.key;
    final active = ref != null && _lyricsKey == key;
    final raw = active ? _lyricsRaw : null;
    final Map<String, Object?>? lyrics = !active
        ? null
        : raw != null
        ? _lyricsSnapshot(raw)
        : lyricLines.isNotEmpty
        ? _synthesizedLyricsSnapshot(lyricLines)
        : null;
    return {
      'track': ref?.toJson(),
      'loading': ref != null && lyricsLoading,
      'lyrics': lyrics,
    };
  }

  static Map<String, Object?>? _lyricsSnapshot(m.Lyrics lyrics) {
    final lines = lrc.lyricLines(lyrics);
    final out = <String, Object?>{
      if (lyrics.untimed) 'untimed': true,
      if (lyrics.lrc.isNotEmpty) 'lrc': lyrics.lrc,
      if (lyrics.translation.isNotEmpty) 'translation': lyrics.translation,
      if (lines.isNotEmpty)
        'lines': [for (final line in lines) _lyricLineSnapshot(line)],
    };
    return out.isEmpty ? null : out;
  }

  static Map<String, Object?> _synthesizedLyricsSnapshot(
    List<LyricLine> lines,
  ) => {
    'lines': [
      for (final line in lines)
        {
          'start': line.start,
          if (line.clearAt != null && line.clearAt! > 0) 'end': line.clearAt,
          if (line.text.isNotEmpty) 'text': line.text,
          if (line.trans.isNotEmpty) 'translation': line.trans,
        },
    ],
  };

  static Map<String, Object?> _lyricLineSnapshot(m.LyricLine line) => {
    'start': line.start,
    if (line.end > 0) 'end': line.end,
    if (line.text.isNotEmpty) 'text': line.text,
    if (line.translation.isNotEmpty) 'translation': line.translation,
    if (line.words.isNotEmpty)
      'words': [
        for (final word in line.words)
          {
            'start': word.start,
            if (word.end > 0) 'end': word.end,
            'text': word.text,
          },
      ],
  };

  Future<Object?> _playerAsk(PluginSource plugin, String permission) async {
    if (!plugin.manifest.player.contains(permission)) {
      throw StateError('missing player permission "$permission"');
    }
    return permission == 'state'
        ? playerStateSnapshot()
        : playerLyricsSnapshot();
  }

  /// host.player.play/pause：只控制当前歌曲，不切换。已在目标状态、队列为空
  /// 或插件已停止/被替换/未授权时抛错，队列为空时是无动作。代数在检查时
  /// 取下，动作前（同一同步段内）再核对一次。
  Future<Object?> _playerControl(PluginSource plugin, bool on) async {
    final id = plugin.id;
    final gen = _playbackGen[id] ?? 0;
    bool denied() =>
        plugin.stopped != null ||
        !identical(sources[id], plugin) ||
        !plugin.manifest.player.contains('control') ||
        !isPlaybackAllowed(id) ||
        _playbackGen[id] != gen;
    if (denied()) {
      throw StateError(
        'player control: permission not granted for this plugin',
      );
    }
    if (!hasQueue) return null;
    if (on && !playing) {
      play();
    } else if (!on && playing) {
      pause();
    }
    return null;
  }

  Object? _pluginToast(PluginSource plugin, Map<String, Object?> args) {
    showToast('${plugin.tr(plugin.info.name)} · ${args['text']}');
    return null;
  }

  Future<Object?> _pluginDialog(
    PluginSource plugin,
    Map<String, Object?> args,
  ) {
    final name = plugin.tr(plugin.info.name);
    return pluginUi.dialog(
      owner: plugin,
      pluginId: plugin.id,
      pluginName: name,
      title: '${args['title']}',
      message: '${args['message']}'.isEmpty ? null : '${args['message']}',
      confirmText: '${args['confirmText']}',
      cancelText: '${args['cancelText']}',
      danger: args['danger'] == true,
    );
  }

  void _broadcastLyricsChanged() {
    final snapshot = playerLyricsSnapshot();
    _broadcast(
      Op.lyricsChanged,
      (s) => s.lyricsChanged(snapshot),
      allowed: (s) => s is PluginSource && s.manifest.player.contains('lyrics'),
    );
  }

  PlaybackEngine _makeEngine() {
    final e = engineFactory();
    e.onPosition = (d) {
      if (!_engineOnTrack || _scrubbing || _seeking > 0) return;
      // mpv 每秒上报很多次位置；界面 10 次/秒足够，往回跳（seek）时立即更新。
      final v = d.inMilliseconds / 1000;
      if (v < position || v - position >= 0.1) position = v;
      if (_gaplessDurationPending && d > Duration.zero) {
        _gaplessDurationPending = false;
        if (_engineSeconds <= 0) unawaited(_readGaplessDuration(e, track.key));
      }
      _scrobbler.position(track.ref!, v, playing: playing);
      _recordPlaySample(track, v, playing);
      _reconcileNext();
    };
    e.onDuration = (d) {
      if (_engineOnTrack) _setEngineDuration(d);
    };
    e.onCompleted = () {
      if (!_engineOnTrack) return;
      _handleCompleted();
    };
    e.onInterrupted = _reopenInterruptedStream;
    e.onAdvanced = _onAdvanced;
    e.onError = (msg) {
      // Stream error before the threshold/end ends the play-through silently.
      _resetPlaylog(track, position);
      showToast(L.toastPlaybackError(msg));
    };
    e.setVolume(effectiveVolume);
    e.setEq(eq);
    e.setRate(playbackRate);
    if (audioDevice.isNotEmpty) e.setAudioDevice(audioDevice);
    e.onAudioDevicesChanged = () {
      unawaited(_onAudioDevicesChanged());
    };
    return e;
  }

  /// 一首歌真正放完（或中断恢复失败后按放完处理）：结束这一遍听歌记录，
  /// 再按循环模式前进。HTTP 中断恢复走 [_reopenInterruptedStream]，不走这里。
  void _handleCompleted({bool natural = true}) {
    final e = _engine;
    final ended = track;
    // Natural track end fires once even below the 50% threshold; an
    // interruption failure (natural=false) never counts as a play.
    if (natural && !_playlogFired) _firePlayEvent(ended, playbackDuration);
    _resetPlaylog(ended, 0);
    _scrobbler.reset();
    // 睡眠定时「放完这首」：在下一首开头停下
    if (sleepAfterTrack) {
      _clearSleep();
      _next(play: false, completed: true);
      return;
    }
    if (repeatMode == RepeatMode.one) {
      // 单曲循环自然重播算新的一遍，归还一次中断恢复预算；恢复失败或耗尽
      // 后退回这里时不归还，避免坏链接在单曲循环里无限重试。
      if (natural) _interruptRetriedForKey = null;
      e?.seek(Duration.zero);
      e?.play();
    } else {
      _next(play: true, completed: true);
    }
  }

  /// 已花掉中断恢复预算的那首歌（key）；成功开播后清空，失败后保留防循环。
  String? _interruptRetriedForKey;

  /// HTTP 流短读中断后只自动恢复一次：按已确认位置重新要地址打开新流，
  /// 不重置听歌会话、不动队列。预算用完或恢复失败就按正常播完处理。
  Future<void> _reopenInterruptedStream(int interruptedAtMs) async {
    final t = track;
    bool current() => !_disposed && _engineOnTrack && track.key == t.key;
    if (!current()) return;
    if (_interruptRetriedForKey == t.key) {
      _handleCompleted(natural: false);
      return;
    }
    final ref = t.ref;
    if (ref == null) return;
    _interruptRetriedForKey = t.key;
    final at = Duration(milliseconds: interruptedAtMs);
    try {
      final fresh = await sources.stream(ref);
      if (!current()) return;
      if (fresh.isExpired()) {
        _handleCompleted(natural: false);
        return;
      }
      _engineStream = fresh;
      await _eng.open(
        fresh,
        key: t.key,
        play: playing,
        start: at,
        rg: _rg,
        gainDb: streamGainDb(fresh, _rg),
      );
      if (!current()) return;
      _engineKey = t.key;
      _gaplessDurationPending = true;
      _setEngineDuration(_eng.duration);
    } catch (e) {
      debugPrint('stream recovery: $e');
      if (current()) _handleCompleted(natural: false);
    }
  }

  void _stopEngine() {
    _cancelPrefetch();
    _armedSig = null;
    _gaplessDurationPending = false;
    _resetPlaylog(null, 0);
    if (_loadedKey == null && _engineKey == null) return;
    _loadedKey = null;
    _engineKey = null;
    _engine?.stop();
  }

  String? _cachingAudioKey;

  // ───── Prefetch lookahead ─────
  // Once playback settles, warm the upcoming queue entries in the background:
  // full audio downloads for the next 3 remote tracks (serially, one at a
  // time), lyrics and cover colors for the next 5. Only the immediate next
  // track is ever armed in mpv for gapless playback; the lookahead beyond it
  // is disk/metadata readiness for fast skipping. Targets are recomputed from
  // the live queue after every await, so queue mutations never leave stale
  // work running.

  /// How far ahead full audio is downloaded (remote cacheable entries only).
  static const _prefetchAudioCount = 3;

  /// How far ahead lyrics and cover colors are warmed.
  static const _prefetchMetaCount = 5;

  /// Settle time before prefetching starts; queue changes re-debounce, so
  /// rapid skipping or editing doesn't fire plugin stream requests for songs
  /// that are skipped again right away.
  @visibleForTesting
  static Duration prefetchDelay = const Duration(milliseconds: 1200);

  Timer? _prefetchTimer;

  /// The audio cache key whose speculative download is in progress, if any.
  String? _preloadingAudioKey;
  bool _prefetchPumping = false;

  /// Playback URLs fetched ahead of time, by track key. Non-cacheable streams
  /// (HLS/DASH) only ever exist here; cacheable ones matter until their disk
  /// download completes.
  final _preloadedStreams =
      <String, ({String source, m.AudioStream stream, DateTime at})>{};
  static const _preloadStreamTtl = Duration(minutes: 10);

  /// Queue entries after the current one in play order; wraps with repeat-all,
  /// empty with repeat-one. The same song can appear more than once.
  List<Track> _upcoming() {
    final out = <Track>[];
    if (queue.isEmpty || repeatMode == RepeatMode.one) return out;
    for (var step = 1; step < queue.length; step++) {
      var i = index + step;
      if (i >= queue.length) {
        if (repeatMode != RepeatMode.all) break;
        i -= queue.length;
      }
      out.add(queue[i]);
    }
    return out;
  }

  Track? get _nextTrack => _upcoming().firstOrNull;

  /// The lookahead targets right now: queue entries needing remote audio
  /// caching (up to 3, by audio cache key), lyrics-capable entries (up to 5)
  /// and covers (up to 5). Entries are deduplicated so repeated occurrences of
  /// the same song in the queue don't multiply the work.
  ({
    List<(Track track, String key)> audio,
    List<DataReq<m.Lyrics>> lyrics,
    List<String> covers,
  })
  _prefetchTargets() {
    final audio = <(Track, String)>[];
    final lyrics = <DataReq<m.Lyrics>>[];
    final covers = <String>[];
    final seenAudio = <String>{};
    final seenLyrics = <String>{};
    final seenCovers = <String>{};
    final current = track.key;
    for (final t in _upcoming()) {
      if (audio.length >= _prefetchAudioCount &&
          lyrics.length >= _prefetchMetaCount &&
          covers.length >= _prefetchMetaCount) {
        break;
      }
      final ref = t.ref;
      if (ref == null) continue;
      if (ref.source != 'local' &&
          t.key != current &&
          audio.length < _prefetchAudioCount) {
        final key = '${cacheSpace(ref.source)}/${ref.id}';
        if (seenAudio.add(key)) audio.add((t, key));
      }
      final src = sources[ref.source];
      if (lyrics.length < _prefetchMetaCount &&
          src != null &&
          src.can(Op.lyrics) &&
          seenLyrics.add(t.key)) {
        lyrics.add(DataReq.lyrics(ref.source, ref.id));
      }
      if (covers.length < _prefetchMetaCount &&
          t.cover.isNotEmpty &&
          seenCovers.add(t.cover)) {
        covers.add(t.cover);
      }
    }
    return (audio: audio, lyrics: lyrics, covers: covers);
  }

  /// Reconciles speculative work with the live queue, then re-debounces the
  /// next prefetch pass. Cancellation is immediate (a removed track's download
  /// stops right away); starting new work waits out the debounce so rapid
  /// skipping costs no plugin requests.
  void _schedulePrefetch() {
    _reconcilePrefetch();
    _prefetchTimer?.cancel();
    _prefetchTimer = null;
    if (!playing || queue.isEmpty) return;
    final targets = _prefetchTargets();
    final hasWork =
        targets.audio.isNotEmpty ||
        targets.lyrics.isNotEmpty ||
        targets.covers.isNotEmpty;
    if (!hasWork) return;
    _prefetchTimer = Timer(prefetchDelay, _prefetchPass);
  }

  /// Cancels speculative work that no longer matches the live queue. Runs
  /// immediately on every queue mutation (a removed track's download stops
  /// right away, never waiting out the debounce).
  void _reconcilePrefetch() {
    final wantedAudio = {for (final (_, key) in _prefetchTargets().audio) key};
    final preloading = _preloadingAudioKey;
    if (preloading != null &&
        !wantedAudio.contains(preloading) &&
        preloading != _cachingAudioKey) {
      audioCache.cancel(preloading);
      _preloadingAudioKey = null;
    }
    // Drop stream URLs for songs that fell out of the lookahead or expired.
    final upcomingKeys = {track.key, for (final t in _upcoming()) t.key};
    _preloadedStreams.removeWhere(
      (key, s) =>
          !upcomingKeys.contains(key) ||
          DateTime.now().difference(s.at) >= _preloadStreamTtl ||
          s.stream.isExpired(),
    );
  }

  /// Stops all speculative prefetching (engine stopped or cache cleared).
  void _cancelPrefetch() {
    _prefetchTimer?.cancel();
    _prefetchTimer = null;
    final preloading = _preloadingAudioKey;
    if (preloading != null && preloading != _cachingAudioKey) {
      audioCache.cancel(preloading);
    }
    _preloadingAudioKey = null;
  }

  m.AudioStream? _takePreloadedStream(String key) {
    final p = _preloadedStreams.remove(key);
    if (p == null) return null;
    if (DateTime.now().difference(p.at) >= _preloadStreamTtl) return null;
    if (p.stream.isExpired()) return null;
    return p.stream;
  }

  /// 已花掉续签预算的那首歌（key）；成功开播后清空，失败后保留防循环。
  String? _renewedForKey;

  static bool _isHttpUrl(String url) =>
      url.startsWith('http://') || url.startsWith('https://');

  /// 过期链接只向源重新要一次地址；续签结果仍过期或已用过预算时返回 null。
  /// 不动 Scrobbler 也不动播放状态，位置由调用方按原目标打开。
  Future<m.AudioStream?> _renewExpiredStream(
    Track t,
    bool Function() stillCurrent,
  ) async {
    final ref = t.ref;
    if (ref == null || _renewedForKey == t.key) return null;
    _renewedForKey = t.key;
    final fresh = await sources.stream(ref);
    if (!stillCurrent() || fresh.isExpired()) return null;
    return fresh;
  }

  // ───── 无缝播放（gapless） ─────
  // 当前这首快放完时，把下一首（本地文件或已缓存的音频）排进 mpv，由它自己接着放；
  // [_onAdvanced] 再把界面上的当前曲目挪过去。下一首变了（插队、删除、随机、循环、
  // 音量均衡设置…）就撤掉重排，队列操作不用同步 mpv：位置回调会来对账。

  /// 结束前多少秒把下一首排进去。
  static const _gaplessLead = 30.0;

  /// mpv 里排好的那首：`key|replaygain`。
  String? _armedSig;
  bool _arming = false;

  /// 上次没能排进去的（还没缓存）是哪首、什么时候；过一秒再试。
  String? _armMissSig;
  DateTime _armMissAt = DateTime(0);

  /// mpv 报来的当前曲目时长（秒），比元数据准；还不知道时是 0。
  double _engineSeconds = 0;
  bool _gaplessDurationPending = false;

  Future<void> _readGaplessDuration(PlaybackEngine engine, String key) async {
    final duration = await engine.readDuration();
    if (_engineOnTrack && track.key == key && _engineSeconds <= 0) {
      _setEngineDuration(duration);
    }
  }

  void _setEngineDuration(Duration duration) {
    final previous = playbackDuration;
    _engineSeconds = duration.isNegative ? 0 : duration.inMilliseconds / 1000;
    if (playbackDuration != previous) notifyListeners();
  }

  /// 引擎里正在放的音源，改 ReplayGain 设置时用。
  m.AudioStream? _engineStream;

  /// 现在该排进 mpv 的那首；不该排时为 null。
  Track? get _gaplessNext {
    if (sleepAfterTrack) return null;
    if (repeatMode == RepeatMode.one) return null; // 单曲循环，永远不排下一首
    final n = _nextTrack;
    if (n == null || n.ref == null || n.key == track.key) return null;
    return n;
  }

  void _reconcileNext() {
    final e = _engine;
    if (e == null || !_engineOnTrack) return;
    final n = _gaplessNext;
    final sig = n == null ? null : '${n.key}|$_rg';
    if (e.queuedKey != null && sig != _armedSig) {
      _armedSig = null;
      e.dropQueued().ignore();
    }
    if (n == null || sig == _armedSig || _arming || !playing) return;
    final total = _engineSeconds > 0
        ? _engineSeconds
        : track.seconds.toDouble();
    if (total <= 0 || total - position > _gaplessLead) return;
    // 还没缓存：每秒再试一次（预载可能还在下载）
    if (sig == _armMissSig &&
        DateTime.now().difference(_armMissAt) < const Duration(seconds: 1)) {
      return;
    }
    _arming = true;
    _armNext(n, sig!).whenComplete(() => _arming = false);
  }

  Future<void> _armNext(Track t, String sig) async {
    final ref = t.ref!;
    try {
      // 只排本地文件：没有请求头、地址不会过期，mpv 预取也快
      final m.AudioStream? s = ref.source == 'local'
          ? await sources.stream(ref)
          : await audioCache.get('${cacheSpace(ref.source)}/${ref.id}');
      if (s == null || !s.url.startsWith('file:')) {
        _armMissSig = sig;
        _armMissAt = DateTime.now();
        return;
      }
      final n = _gaplessNext;
      if (!_engineOnTrack || n == null || '${n.key}|$_rg' != sig) return;
      final rg = _rg;
      await _eng.queueNext(s, key: t.key, rg: rg, gainDb: streamGainDb(s, rg));
      _armedSig = sig;
      _engineStream = s;
    } catch (e) {
      debugPrint('gapless: $e');
    }
  }

  /// mpv 自己切到了排好的那首。
  void _onAdvanced(String key) {
    _armedSig = null;
    final previous = track;
    // Gapless advance means the previous track played to its natural end.
    if (!_playlogFired) _firePlayEvent(previous, playbackDuration);
    final n = _nextTrack;
    if (n != null && n.key == key) {
      index = index + 1 < queue.length ? index + 1 : 0;
    } else {
      // 最后一刻队列变了：mpv 放的那首还在队列里就跟过去，否则按队列重新打开
      final i = queue.indexWhere((t) => t.key == key);
      if (i < 0) {
        _loadedKey = key;
        _engineKey = key;
        _sync();
        return;
      }
      index = i;
    }
    final t = track;
    position = 0;
    _resetPlaylog(t, 0);
    _scrubbing = false;
    _engineSeconds = 0;
    _loadedKey = key;
    _engineKey = key;
    // The duration stream drops equal values, and its state can still be stale
    // until the next file starts producing positions.
    _gaplessDurationPending = true;
    _topUpStation();
    _resetPerTrackLyricsState();
    if (!_applyCachedLyrics(t)) _loadLyrics(t);
    _playerStructureChanged();
    notifyListeners();
    _schedulePrefetch();
  }

  // ───── 音量均衡（ReplayGain） ─────
  GainMode gainMode = GainMode.values.firstWhere(
    (x) => x.name == _prefs()['gainMode'],
    orElse: () => GainMode.smart,
  );

  /// mpv 的 replaygain 值：smart 模式下，按顺序放专辑时用专辑增益。
  String get _rg => mpvReplayGain(
    gainMode,
    albumOrder: queueFrom.startsWith('album:') && !shuffle,
  );

  void setGainMode(GainMode mode) {
    gainMode = mode;
    _savePrefs({'gainMode': mode.name});
    final rg = _rg;
    final s = _engineStream;
    if (_engineKey != null) {
      _engine?.setReplayGain(rg, s == null ? 0 : streamGainDb(s, rg));
    }
    notifyListeners();
  }

  // ───── 均衡器 ─────
  String autoEqProfile = _prefs()['autoeqProfile'] as String? ?? '';

  Future<bool> applyAutoEqProfile(
    AutoEqProfile profile, {
    AutoEqHttpGet? httpGet,
  }) async {
    final raw = await fetchAutoEqParametricText(profile.url, httpGet: httpGet);
    if (raw == null || raw.trim().isEmpty) {
      showToast(L.autoEqFetchFailed);
      return false;
    }
    final filters = parseAutoEqParametric(raw);
    if (filters.isEmpty) {
      showToast(L.autoEqInvalid);
      return false;
    }
    final gains = mapAutoEqToBands(filters);
    autoEqProfile = profile.name;
    _savePrefs({'autoeqProfile': profile.name});
    setEq(EqSettings(enabled: true, preset: EqPreset.custom, custom: gains));
    showToast(L.autoEqApplied(profile.name));
    return true;
  }

  void clearAutoEq() {
    autoEqProfile = '';
    _savePrefs({'autoeqProfile': ''});
    setEq(
      eq.copyWith(preset: EqPreset.flat, custom: eqPresetGains[EqPreset.flat]),
    );
    notifyListeners();
  }

  EqSettings eq = EqSettings.fromJson(_prefs()['eq']);
  Timer? _eqSave;

  /// 拖动时一直在变：引擎立刻跟上，停手半秒后再写 prefs。
  void setEq(EqSettings s) {
    eq = s;
    _engine?.setEq(s);
    _eqSave?.cancel();
    _eqSave = Timer(
      const Duration(milliseconds: 500),
      () => _savePrefs({'eq': eq.toJson()}),
    );
    notifyListeners();
  }

  // ───── Shortcuts ─────
  ShortcutConfig shortcuts = ShortcutConfig.fromJson(_prefs()['shortcuts']);

  /// True while the shortcut editor popover is open so in-app and global
  /// shortcut handlers do not fire during editing.
  bool editingShortcut = false;

  void setGlobalShortcutsEnabled(bool enabled) {
    if (shortcuts.globalEnabled == enabled) return;
    shortcuts = shortcuts.withGlobalEnabled(enabled);
    _savePrefs({'shortcuts': shortcuts.toJson()});
    notifyListeners();
  }

  void setShortcutBinding(
    ShortcutScope scope,
    ShortcutAction action,
    KeyBinding? binding, {
    bool replaceConflict = false,
  }) {
    final next = shortcuts.withBinding(
      scope,
      action,
      binding,
      replaceConflict: replaceConflict,
    );
    if (next == shortcuts) return;
    shortcuts = next;
    _savePrefs({'shortcuts': shortcuts.toJson()});
    notifyListeners();
  }

  void resetShortcuts() {
    final def = ShortcutConfig.defaults();
    if (def == shortcuts) return;
    shortcuts = def;
    _savePrefs({'shortcuts': shortcuts.toJson()});
    notifyListeners();
  }

  void runShortcutAction(ShortcutAction action) {
    switch (action) {
      case ShortcutAction.playPause:
        togglePlay();
      case ShortcutAction.next:
        next();
      case ShortcutAction.prev:
        prev();
      case ShortcutAction.volumeUp:
        volumeBy(0.1);
      case ShortcutAction.volumeDown:
        volumeBy(-0.1);
      case ShortcutAction.mute:
        toggleMute();
      case ShortcutAction.likeCurrent:
        toggleLike();
      case ShortcutAction.search:
        closeNowPlaying();
        focusSearch();
      case ShortcutAction.showMainWindow:
        unawaited(
          const MethodChannel('yesplaymusic/window')
              .invokeMethod('show')
              .catchError((_) => null),
        );
    }
  }

  // ───── 睡眠定时 ─────
  // 最后 [sleepFade] 秒渐弱、到点暂停；也可以「放完这首」。渐弱只缩放引擎音量，
  // 不动保存的音量。

  /// 截止时间；关着或「放完这首」时为 null。
  DateTime? sleepAt;

  /// 当前这首放完就停。
  bool sleepAfterTrack = false;

  static const sleepFade = Duration(seconds: 20);
  Timer? _sleepTick;

  bool get sleepOn => sleepAt != null || sleepAfterTrack;

  /// 还剩多久；只有设了时间才有（「放完这首」没有倒计时，返回 null）。
  Duration? get sleepLeft {
    final at = sleepAt;
    if (at == null) return null;
    final d = at.difference(DateTime.now());
    return d.isNegative ? Duration.zero : d;
  }

  /// [d] 之后停；null 关掉。
  void setSleepTimer(Duration? d) {
    _clearSleep();
    if (d != null) {
      sleepAt = DateTime.now().add(d);
      _sleepTick = Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _onSleepTick(),
      );
    }
    notifyListeners();
  }

  /// 当前这首放完就停。
  void setSleepAfterTrack() {
    _clearSleep();
    sleepAfterTrack = true;
    // 撤掉 mpv 里排好的，才能真的停在这首末尾
    _reconcileNext();
    notifyListeners();
  }

  void _clearSleep() {
    _sleepTick?.cancel();
    _sleepTick = null;
    sleepAt = null;
    sleepAfterTrack = false;
    _engine?.setFade(1);
  }

  void _onSleepTick() {
    final left = sleepLeft;
    if (left == null) return;
    if (left == Duration.zero) {
      // 先暂停再还原音量，免得突然来一声
      final e = _engine;
      _sleepTick?.cancel();
      _sleepTick = null;
      sleepAt = null;
      pause();
      e?.setFade(1);
      notifyListeners();
      return;
    }
    _engine?.setFade(sleepFadeAt(left));
  }

  /// 还剩 [left] 时的音量系数（幅度）：最后 [sleepFade] 秒按平方曲线降到 0，
  /// 比线性听着更均匀。
  static double sleepFadeAt(Duration left) {
    if (left >= sleepFade) return 1;
    final x = left.inMilliseconds / sleepFade.inMilliseconds;
    return (x * x).clamp(0.0, 1.0);
  }

  /// One prefetch pass: lyrics and covers are fire-and-forget, audio downloads
  /// run through the serial pump.
  void _prefetchPass() {
    final targets = _prefetchTargets();
    for (final req in targets.lyrics) {
      if (peekData(req) == null) {
        getData(req).then((_) {}, onError: (_) {});
      }
    }
    // Warms the image disk cache and extracts colors, so the Now Playing
    // background can start its transition the moment the song changes instead
    // of waiting on the network.
    CoverColors.instance.preload(targets.covers).ignore();
    unawaited(_prefetchAudio());
  }

  /// Downloads full audio for the lookahead, one file at a time. A download
  /// started for the playing track takes priority: the pump waits for it
  /// instead of competing for bandwidth. Every step re-reads the queue, so a
  /// mutated queue never completes stale work; failures are skipped for this
  /// pass and retried when the user reaches the song or a later pass runs.
  Future<void> _prefetchAudio() async {
    if (_prefetchPumping) return;
    _prefetchPumping = true;
    final skip = <String>{};
    try {
      while (playing && !_disposed) {
        // Don't speculate while the track being switched to is still opening:
        // its own download hasn't even started, so a prefetch here would
        // compete with it. The pass after the engine opens restarts the pump.
        if (_engineKey != track.key) return;
        // Never compete with the download of the track being played.
        final userKey = _cachingAudioKey;
        if (userKey != null) {
          final inflight = audioCache.inflight(userKey);
          if (inflight != null) {
            await inflight;
            continue;
          }
        }
        final targets = _prefetchTargets().audio;
        bool wanted(String key) => targets.any((t) => t.$2 == key);
        (Track, String)? next;
        for (final target in targets) {
          final key = target.$2;
          if (skip.contains(key)) continue;
          if (audioCache.inflight(key) != null) continue;
          if (await audioCache.get(key) != null) continue;
          next = target;
          break;
        }
        if (next == null) return;
        final t = next.$1;
        final key = next.$2;
        final ref = t.ref!;
        final preloaded = _preloadedStreams[t.key];
        m.AudioStream? s;
        if (preloaded != null &&
            DateTime.now().difference(preloaded.at) < _preloadStreamTtl &&
            !preloaded.stream.isExpired()) {
          s = preloaded.stream;
        } else {
          final streamGen = _streamGen(ref.source);
          try {
            s = await sources.stream(ref);
          } catch (_) {
            // A prefetch failure doesn't affect current playback; it retries
            // normally when switching to that song.
            skip.add(key);
            continue;
          }
          if (!wanted(key) || !playing) continue;
          if (streamGen != _streamGen(ref.source)) continue;
          _preloadedStreams[t.key] = (
            source: ref.source,
            stream: s,
            at: DateTime.now(),
          );
        }
        if (!AudioDiskCache.isCacheable(s)) {
          // HLS/DASH can't be cached as a file; the URL prefetch above is all
          // the readiness this track gets.
          skip.add(key);
          continue;
        }
        if (!wanted(key)) continue;
        if (audioCache.inflight(key) != null) continue;
        if (await audioCache.get(key) != null) continue;
        if (!wanted(key)) continue;
        _preloadingAudioKey = key;
        try {
          await audioCache.cache(key, s);
        } finally {
          if (_preloadingAudioKey == key) _preloadingAudioKey = null;
        }
        if (wanted(key) && await audioCache.get(key) == null) {
          // Download failed or was cancelled: leave it for the normal path.
          skip.add(key);
        }
      }
    } finally {
      _prefetchPumping = false;
    }
  }

  /// 让引擎跟上当前状态：换歌就重新打开，否则只切换播放/暂停。
  Future<void> _sync() async {
    _playbackSoon();
    _topUpStation();
    final t = track;
    final ref = t.ref;
    if (ref == null) {
      _stopEngine();
      return;
    }
    if (_loadedKey == t.key) {
      playing ? await _eng.play() : await _eng.pause();
      if (playing) _schedulePrefetch();
      return;
    }
    _loadedKey = t.key;
    _resetPlaylog(t, position);
    seekRevision++;
    _scrubbing = false;
    _armedSig = null;
    // 切歌时清掉上一首的歌词状态，避免手动标题/艺人、排除来源、来源标签、
    // 逐字标记和纯文本歌词泄漏到新歌（新歌随后会重新填充）。
    _resetPerTrackLyricsState();
    // 歌词已在缓存里（比如预载好了）就同步填上，切歌首帧不闪无歌词界面
    if (_applyCachedLyrics(t)) notifyListeners();
    // 先停掉旧歌：取新歌地址期间旧歌不再出声，也不再上报进度
    if (_engineKey != null) {
      _engineKey = null;
      _engine?.stop();
    }
    final audioKey = ref.source == 'local'
        ? null
        : '${cacheSpace(ref.source)}/${ref.id}';
    if (_cachingAudioKey != null && _cachingAudioKey != audioKey) {
      audioCache.cancel(_cachingAudioKey!);
      _cachingAudioKey = null;
    }
    if (audioKey != null && _preloadingAudioKey == audioKey) {
      // 正在预载的刚好就是切过来的这首，转成当前下载任务，不要取消
      _cachingAudioKey = audioKey;
      _preloadingAudioKey = null;
    }
    // Cancels prefetch downloads that fell out of the lookahead right away;
    // the next pass is only re-debounced once this track actually opens.
    _reconcilePrefetch();
    // 命中磁盘音频缓存（一个月内有效）：直接播放本地文件，不走网络也不做 SWR
    m.AudioStream? cached;
    if (audioKey != null) {
      cached = await audioCache.get(audioKey);
      if (_disposed || _loadedKey != t.key) return;
    }
    final preloaded = cached == null ? _takePreloadedStream(t.key) : null;
    // 连续切歌时，只给停下来的那首向插件要地址和歌词；已预载的直接开播。
    if (ref.source != 'local' && cached == null && preloaded == null) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (_disposed || _loadedKey != t.key) return;
    }
    _loadLyrics(t);
    final streamGen = _streamGen(ref.source);
    try {
      var s = cached ?? preloaded ?? await sources.stream(ref);
      if (_disposed || _loadedKey != t.key) return; // 取地址期间已经切到别的歌
      // 源给的地址过期了就重新要一次（本地缓存文件没有期限，不走这里）；
      // 再要仍过期不循环，按加载失败处理。
      if (cached == null && s.isExpired()) {
        final fresh = await _renewExpiredStream(
          t,
          () => !_disposed && _loadedKey == t.key,
        );
        if (_disposed || _loadedKey != t.key) return;
        if (fresh == null) {
          throw SourceError(SourceErrorKind.unavailable, '');
        }
        s = fresh;
      }
      final at = position;
      final rg = _rg;
      _engineSeconds = 0;
      await _eng.open(
        s,
        key: t.key,
        play: playing,
        start: at > 0.5 ? Duration(milliseconds: (at * 1000).round()) : null,
        rg: rg,
        gainDb: streamGainDb(s, rg),
      );
      if (_loadedKey == t.key) {
        _renewedForKey = null;
        _interruptRetriedForKey = null;
        // The load settled: the direct-selection suppression was for this one
        // load, so skipping is armed again for whatever plays next.
        _skipUnavailableOnLoad = true;
        _unavailableLoadFailures = 0;
        _engineKey = t.key;
        _engineStream = s;
        // The duration event can arrive before open finishes.
        _setEngineDuration(_eng.duration);
        _playbackSoon(force: true);
        // 只记哪个源，不记哪首歌；启动时恢复队列（不自动播放）不算
        if (playing) {
          Analytics.instance.event('play', {
            'music_source': ref.source,
            'from_cache': '${cached != null}',
          });
        }
        if (cached == null &&
            audioKey != null &&
            streamGen == _streamGen(ref.source) &&
            AudioDiskCache.isCacheable(s)) {
          _cachingAudioKey = audioKey;
          audioCache.cache(audioKey, s).ignore();
        }
        if (playing) _schedulePrefetch();
      }
    } on SourceError catch (e) {
      if (_disposed || _loadedKey != t.key) return;
      _loadedKey = null;
      // The direct-selection suppression covers one load only: it is consumed
      // when that load settles, so natural playback after it skips again.
      final skipLoad = _skipUnavailableOnLoad;
      _skipUnavailableOnLoad = true;
      final reason = e.reason.isEmpty
          ? L.toastCannotPlayTrack(t.title)
          : e.reason;
      if (e.kind == SourceErrorKind.unavailable && skipLoad && playing) {
        _skipUnavailable(reason);
        return;
      }
      playing = false;
      showToast(reason);
      notifyListeners();
    } catch (e) {
      // 引擎打开失败等意外错误：同样放下这首。否则 _loadedKey 停在这首上，
      // 之后点播放只会对空引擎 play，这首再也放不出来；错误还会变成未捕获异常。
      debugPrint('play: $e');
      if (_disposed || _loadedKey != t.key) return;
      _loadedKey = null;
      playing = false;
      showToast(L.toastCannotPlayTrack(t.title));
      notifyListeners();
    }
  }

  void togglePlay() {
    playing = !playing;
    seekRevision++;
    notifyListeners();
    _sync();
  }

  void play() {
    playing = true;
    seekRevision++;
    notifyListeners();
    _sync();
  }

  void pause() {
    if (!playing) return;
    playing = false;
    seekRevision++;
    notifyListeners();
    _sync();
  }

  // 拖进度条时只移动显示的位置，松手才真正跳转；跳转完成前忽略 mpv 报来的旧位置。
  bool _scrubbing = false;
  int _seeking = 0;

  /// 拖动中：只更新显示的位置。
  void scrub(double frac) {
    final total = playbackDuration;
    if (total <= 0) return;
    _scrubbing = true;
    position = frac.clamp(0.0, 1.0) * total;
  }

  /// 跳到 [frac]（0~1）。拖进度条时在松手时调用。
  void seek(double frac) => seekTo(frac.clamp(0.0, 1.0) * playbackDuration);

  void _seekEngine(Duration to) {
    _seeking++;
    _eng.seek(to).whenComplete(() => _seeking--);
  }

  void seekTo(double seconds) {
    _scrubbing = false;
    final total = playbackDuration;
    if (total <= 0) return;
    seekRevision++;
    position = seconds.clamp(0.0, total);
    _playbackSoon(force: true);
    if (_engineOnTrack) {
      final s = _engineStream;
      if (s != null && s.isExpired() && _isHttpUrl(s.url)) {
        unawaited(_renewBeforeSeek());
        return;
      }
      _seekEngine(Duration(milliseconds: (position * 1000).round()));
    }
  }

  /// 跳转目标的地址已过期：向源重新要一次并按目标位置打开新地址；
  /// 续签不可用（预算用完或仍过期）就按原样 seek，让既有失败处理接管。
  /// 不结束这一遍（不碰 Scrobbler），位置跳变也不会被算成收听时长。
  Future<void> _renewBeforeSeek() async {
    final t = track;
    final at = Duration(milliseconds: (position * 1000).round());
    final fresh = await _renewExpiredStream(
      t,
      () => !_disposed && _engineOnTrack && track.key == t.key,
    );
    if (fresh == null) {
      if (!_disposed && _engineOnTrack && track.key == t.key) {
        _seekEngine(at);
      }
      return;
    }
    _engineStream = fresh;
    await _eng.open(
      fresh,
      key: t.key,
      play: playing,
      start: at,
      rg: _rg,
      gainDb: streamGainDb(fresh, _rg),
    );
    _renewedForKey = null;
    _engineKey = t.key;
  }

  /// 快进 / 快退 [s] 秒。
  void seekBy(double s) => seekTo(position + s);

  /// 下一首。[play] 为 false 时只切过去、不开始播放（睡眠定时用）。
  void next({bool play = true}) {
    // User-initiated navigation re-arms skipping and forgives the failure chain;
    // [_next] itself must not reset these or a skip chain would never terminate.
    _skipUnavailableOnLoad = true;
    _unavailableLoadFailures = 0;
    _next(play: play);
  }

  /// The current song's stream failed with `unavailable` while the user meant
  /// to listen: notify, then move on as "next" does. The skip goes through
  /// [_next] so shuffle order, repeat and the station stall/top-up flow behave
  /// exactly as if the user pressed next. Stops instead when the failure count
  /// covers the whole queue: with repeat-all that's a full pass where nothing
  /// played, and a single-track queue (or repeat-one on one song) would only
  /// fail the same song again.
  void _skipUnavailable(String reason) {
    showToast(reason);
    _unavailableLoadFailures++;
    // At the end with repeat off a plain queue is done, but a station asks
    // its source for the next batch instead, so that case goes through _next.
    final atEnd =
        index + 1 >= queue.length &&
        repeatMode == RepeatMode.off &&
        station == null;
    if (atEnd || _unavailableLoadFailures >= queue.length) {
      playing = false;
      notifyListeners();
      return;
    }
    _next(play: true);
  }

  void _next({required bool play, bool completed = false}) {
    if (queue.isEmpty) return;
    // 电台放到最后一首：等下一批到了再接着放
    if (index + 1 >= queue.length &&
        station != null &&
        repeatMode == RepeatMode.off) {
      _stationStalled = true;
      _topUpStation();
      return;
    }
    // 暂停时点下一首也直接开始播放
    _cameBackTo = null;
    final previous = index;
    if (index + 1 < queue.length) {
      index++;
      playing = play;
    } else if (repeatMode == RepeatMode.all) {
      index = 0;
      playing = play;
    } else {
      playing = false;
      // 自然放完后引擎会在 play 时从零开始；手动「下一首」停在末尾时倒回开头，
      // 这一遍到此结束。
      if (!completed && _engineOnTrack) {
        _scrobbler.finish();
        _scrubbing = false;
        _seekEngine(Duration.zero);
        _playbackSoon(force: true);
      }
    }
    position = 0;
    _resetPlaylog(track, 0);
    if (!completed && index != previous) _restartLoadedTrack();
    _playerStructureChanged();
    notifyListeners();
    _sync();
  }

  void prev({bool play = true}) {
    if (queue.isEmpty) return;
    _skipUnavailableOnLoad = true;
    _unavailableLoadFailures = 0;
    // 应用内暂停时按上一首也立刻开始播放；
    // MPRIS 的 Previous 会保留暂停状态，所以传 play=false。
    if (position > 3 || index == 0) {
      seek(0);
    } else {
      index--;
      position = 0;
      _cameBackTo = track.key;
      _resetPlaylog(track, 0);
    }
    playing = play;
    _playerStructureChanged();
    notifyListeners();
    _sync();
  }

  /// The song [prev] last stepped back to; anything else that lands on a
  /// different song makes [skippedBack] false without needing a reset.
  String? _cameBackTo;

  /// Whether the current song was reached by going back ([prev]), so song
  /// change animations can run in reverse.
  bool get skippedBack => _cameBackTo == track.key;

  /// 播放某首歌：队列里有就跳过去，没有就插到当前之后。
  void playTrack(Track t) {
    if (_blockedByQueueLock()) return;
    checkLiked([t]);
    _skipUnavailableOnLoad = false;
    _unavailableLoadFailures = 0;
    final i = queue.indexWhere((q) => q.key == t.key);
    if (i >= 0) {
      index = i;
    } else if (queue.isEmpty) {
      queue = [t];
      index = 0;
    } else {
      queue.insert(index + 1, t);
      index++;
    }
    position = 0;
    _resetPlaylog(track, 0);
    playing = true;
    _playerStructureChanged();
    notifyListeners();
    _sync();
  }

  /// 用一张真实专辑替换队列，从第 [start] 首开始播放。
  /// [shuffled] 见 [playList]。
  void playAlbum(String id, {int start = 0, bool? shuffled}) {
    final ts = _albumTracks[id];
    if (ts != null) {
      playList(
        ts,
        start: start,
        from: 'album:$id',
        name: albumOf(id)?.title ?? '',
        shuffled: shuffled,
      );
    }
  }

  /// 用一组歌替换队列，从第 [start] 首开始播放。
  /// [from] 见 [queueFrom]，[name] 见 [queueName]。
  /// [shuffled]：true 是随机播放（打开随机模式，从随机一首开始，[start] 不用）；
  /// false 是按顺序播放（关掉随机模式）；null 跟着当前的随机模式。
  void playList(
    List<Track> ts, {
    int start = 0,
    String from = '',
    String name = '',
    bool? shuffled,
  }) {
    if (ts.isEmpty) return;
    if (_blockedByQueueLock()) return;
    _skipUnavailableOnLoad = true;
    _unavailableLoadFailures = 0;
    queueFrom = from;
    _queueName = name;
    queue = List.of(ts);
    checkLiked(queue);
    index = start.clamp(0, ts.length - 1);
    _unshuffled = null;
    if (shuffled != null) shuffle = shuffled;
    if (shuffled == true) {
      // 整张随机：随机挑一首先放，其余打乱接在后面；关掉随机时回到原顺序
      _unshuffled = List.of(queue);
      final first = queue.removeAt(math.Random().nextInt(queue.length));
      queue = [first, ...queue..shuffle()];
      index = 0;
    } else if (shuffle) {
      _shuffleRest();
    }
    position = 0;
    _resetPlaylog(track, 0);
    playing = true;
    _restartLoadedTrack();
    _playerStructureChanged();
    notifyListeners();
    _sync();
  }

  void playQueueAt(int i) {
    if (queue.isEmpty) return;
    _skipUnavailableOnLoad = false;
    _unavailableLoadFailures = 0;
    final previous = index;
    index = i.clamp(0, queue.length - 1);
    position = 0;
    _resetPlaylog(track, 0);
    playing = true;
    if (index != previous) _restartLoadedTrack();
    _playerStructureChanged();
    notifyListeners();
    _sync();
  }

  void _restartLoadedTrack() {
    if (!_engineOnTrack) return;
    _resetPlaylog(track, 0);
    _scrubbing = false;
    _scrobbler.reset();
    _seekEngine(Duration.zero);
    _playbackSoon(force: true);
  }

  void addNext(Track t) {
    if (_blockedByQueueLock()) return;
    final entry = _newQueueEntry(t);
    queue.isEmpty ? queue.add(entry) : queue.insert(index + 1, entry);
    _playerStructureChanged();
    notifyListeners();
    if (playing) _schedulePrefetch();
  }

  void addToQueue(Track t) {
    if (_blockedByQueueLock()) return;
    queue.add(_newQueueEntry(t));
    _playerStructureChanged();
    notifyListeners();
    if (playing) _schedulePrefetch();
  }

  /// Appends every playable track to the queue with one notification and one toast.
  void addAllToQueue(Iterable<Track> tracks) {
    if (_blockedByQueueLock()) return;
    final entries = <Track>[];
    for (final t in tracks) {
      if (t.ref?.unavailable ?? false) continue;
      entries.add(_newQueueEntry(t));
    }
    if (entries.isEmpty) return;
    queue.addAll(entries);
    _playerStructureChanged();
    notifyListeners();
    if (playing) _schedulePrefetch();
    showToast(L.menuAddedToQueue);
  }

  Track _newQueueEntry(Track t) {
    if (!queue.contains(t)) return t;
    return t.copy();
  }

  void _removeQueueEntryAt(int i) {
    final removed = queue.removeAt(i);
    // Songs removed while shuffled must also be removed from the original order, or they'd come back when shuffle is turned off
    _unshuffled?.remove(removed);
  }

  void removeQueueAt(int i) {
    if (i < 0 || i >= queue.length) return;
    if (_blockedByQueueLock()) return;
    if (queue.length == 1) {
      clearQueue();
      return;
    }
    final removingCurrent = i == index;
    _removeQueueEntryAt(i);
    if (i < index) {
      index--;
    } else if (index >= queue.length) {
      index = queue.length - 1;
    }
    if (removingCurrent) {
      position = 0;
      _restartLoadedTrack();
      _skipUnavailableOnLoad = true;
      _unavailableLoadFailures = 0;
    }
    _playerStructureChanged();
    notifyListeners();
    if (removingCurrent) {
      _sync();
    } else if (playing) {
      _schedulePrefetch();
    }
  }

  void clearQueue() {
    if (_blockedByQueueLock()) return;
    _scrobbler.finish();
    _resetPlaylog(null, 0);
    queue = [];
    index = 0;
    position = 0;
    playing = false;
    queueFrom = '';
    _queueName = '';
    _unshuffled = null;
    _lyrics = const [];
    _lyricsRaw = null;
    _lyricsKey = null;
    _lyricsRequests.clear();
    _stopEngine();
    _playbackSoon();
    _broadcastLyricsChanged();
    // 不然下次启动又恢复成清空前的队列
    _playerSave?.cancel();
    _playerStateDirty = false;
    _playerStructureDirty = false;
    _playerStore.clear();
    notifyListeners();
  }

  /// 随机播放：打乱当前这首之后的歌；关掉时恢复原来的顺序，当前这首不变。
  void toggleShuffle() {
    if (_blockedByQueueLock()) return;
    shuffle = !shuffle;
    if (shuffle) {
      _unshuffled = List.of(queue);
      _shuffleRest();
    } else if (_unshuffled != null) {
      final cur = track;
      // 随机期间加进队列的歌接在原顺序后面
      final extra = queue.where((t) => !_unshuffled!.contains(t));
      queue = [..._unshuffled!, ...extra];
      index = math.max(0, queue.indexOf(cur));
      _unshuffled = null;
    }
    _playerStructureChanged();
    notifyListeners();
    if (playing) _schedulePrefetch();
  }

  void _shuffleRest() {
    if (queue.isEmpty) return;
    _unshuffled ??= List.of(queue);
    final rest = queue.sublist(index + 1)..shuffle();
    queue = [...queue.sublist(0, index + 1), ...rest];
  }

  /// Moves a queue entry to a new position (drag reorder in the queue panel).
  void moveQueueTrack(int from, int to) {
    if (_blockedByQueueLock()) return;
    if (from == to || from < 0 || to < 0) return;
    if (from >= queue.length || to >= queue.length) return;
    final current = queue[index];
    final moved = queue.removeAt(from);
    queue.insert(to, moved);
    final ni = queue.indexOf(current);
    if (ni >= 0) index = ni;
    final orig = _unshuffled;
    if (orig != null) {
      orig.remove(moved);
      var at = orig.length;
      if (to + 1 < queue.length) {
        final nextIdx = orig.indexOf(queue[to + 1]);
        if (nextIdx >= 0) at = nextIdx;
      } else if (to > 0) {
        final prevIdx = orig.indexOf(queue[to - 1]);
        if (prevIdx >= 0) at = prevIdx + 1;
      }
      orig.insert(at.clamp(0, orig.length), moved);
    }
    _playerStructureChanged();
    notifyListeners();
    if (playing) _schedulePrefetch();
  }

  /// Save the current queue as a new playlist (local store or active plugin ops).
  Future<bool> saveQueueAsPlaylist(String name) async {
    final clean = name.trim();
    if (clean.isEmpty || queue.isEmpty) return false;
    final localKeys = [
      for (final t in queue)
        if (t.ref?.source == 'local') t.key,
    ];
    final srcId = sourceId;
    if (srcId == 'local' ||
        (localKeys.isNotEmpty &&
            queue.every((t) => (t.ref?.source ?? 'local') == 'local'))) {
      if (localKeys.isEmpty) return false;
      createLocalPlaylist(clean, trackKeys: localKeys);
      showToast(L.toastPlaylistCreated(clean));
      return true;
    }
    final s = sources[srcId];
    if (s == null || !s.can(Op.createPlaylist)) {
      showToast(L.toastCreatePlaylistFailed);
      return false;
    }
    try {
      final p = await s.createPlaylist(clean);
      final ids = [
        for (final t in queue)
          if (t.ref?.source == srcId) t.ref!.id,
      ];
      if (s.can(Op.addToPlaylist) && ids.isNotEmpty) {
        await s.addToPlaylist(p.id, ids);
      }
      _editable.remove(srcId);
      _libraries.remove(srcId);
      showToast(L.toastPlaylistCreated(clean));
      notifyListeners();
      return true;
    } catch (e) {
      showToast(_why(e, L.toastCreatePlaylistFailed));
      return false;
    }
  }

  // ───── 电台 ─────
  // 电台的队列从 [queueFrom] = `station:<源>/<电台 id>` 认出来；快放完时向源要下一批。

  /// 正在放的电台 (源, 电台 id)；不是电台时为 null。
  (String, String)? get station {
    if (!queueFrom.startsWith('station:')) return null;
    final v = queueFrom.substring(8);
    final i = v.indexOf('/');
    return i > 0 ? (v.substring(0, i), v.substring(i + 1)) : null;
  }

  bool _stationBusy = false;

  /// 放到了最后一首，在等下一批。
  bool _stationStalled = false;

  /// 电台的一批歌，放不了的去掉。
  Future<List<Track>> stationBatch(
    String source,
    String id, {
    String seed = '',
  }) async {
    final s = sources[source];
    if (s == null || !s.can(Op.station)) return const [];
    final p = await s.station(id, seed: seed);
    final out = [
      for (final t in p.tracks)
        if (!t.unavailable) Track.of(t.withSource(source)),
    ];
    // 卡片上的红心要对：取到就查一下喜欢没有
    checkLiked(out);
    return out;
  }

  /// 放一个电台，[name] 显示在「正在播放 · 来自 …」。[first] 是已经取到的
  /// 第一批（首页上预览的那些），没有就现取，接着当前这首歌放。
  Future<void> playStation(
    String source,
    String id,
    String name, {
    List<Track>? first,
    String? seed,
  }) async {
    try {
      final cur = track.ref;
      final ts =
          first ??
          await stationBatch(
            source,
            id,
            seed: seed ?? (cur != null && cur.source == source ? cur.id : ''),
          );
      if (ts.isEmpty) return showToast(L.toastStationEmpty(name));
      _stationStalled = false;
      playList(ts, from: 'station:$source/$id', name: name);
    } on SourceError catch (e) {
      showToast(e.reason.isEmpty ? L.toastStationOpenFailed(name) : e.reason);
    }
  }

  // ───── 歌曲右键菜单要用的 ─────

  final Map<String, Future<List<m.Playlist>>> _editable = {};

  /// 这个源里自己建的、能往里加歌的歌单（「我喜欢的音乐」这类固定歌单除外）。
  Future<List<m.Playlist>> editablePlaylists(String source) {
    if (source == 'local') {
      return Future.value([
        for (final pl in localPlaylists) localPlaylistModel(pl),
      ]);
    }
    final s = sources[source];
    if (s == null || !s.can(Op.playlists)) return Future.value(const []);
    return _editable[source] ??= s
        .playlists()
        .then((ps) => ps.where((p) => p.mine && !p.fixed).toList())
        .catchError((Object e) {
          _editable.remove(source);
          throw e;
        });
  }

  /// 歌单内容变了：下次进歌单页重新取，音乐库里这个源的歌单也重新取，
  /// 让卡片显示新的曲目数和封面；曲目、专辑、艺人仍用缓存。
  void _playlistChanged(String source, String id) {
    dropData(DataReq.playlist(source, id));
    _editable.remove(source);
    _refreshLibraryPlaylists(source);
  }

  /// 重新取 [source] 已加载音乐库里的歌单并换上去。还没加载的音乐库会在打开时再取。
  /// 失败时保持已经显示的卡片不变。
  Future<void> _refreshLibraryPlaylists(String source) async {
    final s = sources[source];
    final lib = _libraries[source];
    if (s == null || lib == null || !s.can(Op.playlists)) return;
    try {
      final List<m.Playlist> list;
      if (s is PluginSource) {
        // 和 [_loadPluginLibrary] 用同一个 op 和缓存副本，下次启动也能看到新卡片。
        final raw = await s.raw(Op.playlists);
        final items = raw is List ? raw : const <Object?>[];
        list = List.unmodifiable([
          for (final x in items)
            if (x is Map) m.Playlist.fromJson(x.cast<String, Object?>()),
        ]);
        if (_libraries[source] != lib) return;
        cache.put(
          '${cacheSpace(s.id)}/library/playlists',
          Policies.mine,
          items,
        );
      } else {
        list = await s.playlists();
      }
      if (_libraries[source] != lib) return;
      lib.playlists = list;
      lib.errors.remove('playlists');
      notifyListeners();
    } catch (_) {
      // 保持已经显示的卡片。
    }
  }

  String _why(Object e, String fallback) =>
      e is SourceError && e.reason.isNotEmpty ? e.reason : fallback;

  Future<void> addToPlaylist(Track t, m.Playlist p) async {
    final r = t.ref;
    if (r?.source == 'local' && hasLocalPlaylist(p.id)) {
      addTrackToLocalPlaylist(p.id, r!.key);
      showToast(L.toastAddedToPlaylist(p.name));
      return;
    }
    final s = r == null ? null : sources[r.source];
    if (r == null || s == null) return;
    try {
      await s.addToPlaylist(p.id, [r.id]);
      _playlistChanged(r.source, p.id);
      showToast(L.toastAddedToPlaylist(p.name));
    } catch (e) {
      showToast(_why(e, L.toastAddToPlaylistFailed(p.name)));
    }
  }

  Future<void> createPlaylistWith(Track t, String name) async {
    final r = t.ref;
    if (r?.source == 'local') {
      createLocalPlaylist(name, trackKeys: [r!.key]);
      showToast(L.toastPlaylistCreated(name));
      return;
    }
    final s = r == null ? null : sources[r.source];
    if (r == null || s == null) return;
    try {
      final p = await s.createPlaylist(name);
      _editable.remove(r.source);
      _libraries.remove(r.source);
      if (s.can(Op.addToPlaylist)) await s.addToPlaylist(p.id, [r.id]);
      showToast(L.toastPlaylistCreated(name));
      notifyListeners();
    } catch (e) {
      showToast(_why(e, L.toastCreatePlaylistFailed));
    }
  }

  void _renameCachedPlaylist(String source, String id, String name) {
    final s = sources[source];
    if (s is PluginSource) {
      final req = DataReq.playlist(source, id);
      final key = _cacheKey(req);
      cache.mutate(key, req.policy, (raw) => rawPlaylistRenamed(raw, name));
      final listKey = '${cacheSpace(source)}/library/playlists';
      cache.mutate(
        listKey,
        Policies.mine,
        (raw) => rawPlaylistInListRenamed(raw, id, name),
      );
      return;
    }
    final k = '$source/playlist/$id';
    final cached = _direct[k];
    if (cached is m.Playlist) {
      _direct[k] = cached.copyWith(name: name);
    }
  }

  /// Renames one of the user's playlists. Returns true when the source accepts it.
  Future<bool> renamePlaylist(String source, String id, String name) async {
    if (source == 'local' && hasLocalPlaylist(id)) {
      final clean = name.trim();
      if (clean.isEmpty) return false;
      if (!renameLocalPlaylist(id, clean)) return false;
      showToast(L.toastPlaylistRenamed(clean));
      return true;
    }
    final s = sources[source];
    final clean = name.trim();
    if (s == null || !s.can(Op.renamePlaylist) || clean.isEmpty) return false;
    try {
      await s.renamePlaylist(id, clean);
      _renameCachedPlaylist(source, id, clean);
      final lib = _libraries[source];
      if (lib != null) {
        lib.playlists = List.unmodifiable([
          for (final p in lib.playlists)
            p.id == id ? p.copyWith(name: clean) : p,
        ]);
      }
      _editable.remove(source);
      showToast(L.toastPlaylistRenamed(clean));
      notifyListeners();
      return true;
    } catch (e) {
      showToast(_why(e, L.toastRenamePlaylistFailed));
      return false;
    }
  }

  /// Deletes one of the user's playlists, updates the visible library and
  /// leaves its detail page when that page is open. Returns true on success.
  Future<bool> deletePlaylist(String source, String id, String name) async {
    if (source == 'local' && hasLocalPlaylist(id)) {
      if (!deleteLocalPlaylist(id)) return false;
      showToast(L.toastPlaylistDeleted(name));
      final route = remoteRoute('playlist', source, id);
      if (path == route) {
        canBack ? back() : replace(defaultLibraryPath);
      }
      return true;
    }
    final s = sources[source];
    if (s == null || !s.can(Op.deletePlaylist)) return false;
    try {
      await s.deletePlaylist(id);
      dropData(DataReq.playlist(source, id));
      if (s is PluginSource) {
        final listKey = '${cacheSpace(source)}/library/playlists';
        cache.mutate(
          listKey,
          Policies.mine,
          (raw) => rawPlaylistInListRemoved(raw, id),
        );
      }
      final lib = _libraries[source];
      if (lib != null) {
        lib.playlists = List.unmodifiable([
          for (final p in lib.playlists)
            if (p.id != id) p,
        ]);
      }
      _editable.remove(source);
      showToast(L.toastPlaylistDeleted(name));
      notifyListeners();
      final route = remoteRoute('playlist', source, id);
      if (path == route) {
        canBack ? back() : replace(defaultLibraryPath);
      }
      return true;
    } catch (e) {
      showToast(_why(e, L.toastDeletePlaylistFailed));
      return false;
    }
  }

  /// Applies the move to cached detail unless the expected track already sits
  /// at [to], which makes a post-success reapplication safe and idempotent.
  void _moveCachedPlaylistTrack(
    String source,
    String id,
    int from,
    int to, {
    String? expectedTrack,
  }) {
    final s = sources[source];
    if (s is PluginSource) {
      final req = DataReq.playlist(source, id);
      final key = _cacheKey(req);
      mutateCachedPlaylistTrack(
        cache,
        key,
        req.policy,
        from,
        to,
        decode: req.decode,
        expectedTrack: expectedTrack,
      );
      return;
    }
    final k = '$source/playlist/$id';
    final cached = _direct[k];
    if (cached is! m.Playlist ||
        from < 0 ||
        to < 0 ||
        from >= cached.tracks.length ||
        to >= cached.tracks.length) {
      return;
    }
    if (expectedTrack != null && cached.tracks[to].key == expectedTrack) {
      return;
    }
    final tracks = List<m.Track>.of(cached.tracks);
    final track = tracks.removeAt(from);
    tracks.insert(to, track);
    _direct[k] = cached.copyWith(tracks: tracks);
  }

  /// Playlists with a move request in flight; concurrent moves against the
  /// same source ordering would otherwise be index conflicts.
  final _movingPlaylistTracks = <String>{};

  /// Moves a track in a playlist to its final zero-based position. Cached
  /// playlist detail is updated optimistically and restored if the source fails.
  Future<bool> movePlaylistTrack(
    String source,
    String id,
    int from,
    int to,
  ) async {
    if (source == 'local' && hasLocalPlaylist(id)) {
      return moveLocalPlaylistTrack(id, from, to);
    }
    final s = sources[source];
    if (s == null ||
        !s.can(Op.movePlaylistTrack) ||
        from == to ||
        from < 0 ||
        to < 0) {
      return false;
    }
    final movingKey = '$source/$id';
    if (!_movingPlaylistTracks.add(movingKey)) return false;

    final req = DataReq.playlist(source, id);
    final plugin = s is PluginSource;
    final cacheKey = plugin ? _cacheKey(req) : '';
    final cachedEntry = plugin
        ? cache.peek(cacheKey, req.policy, decode: req.decode)
        : null;
    final rawBefore = cachedEntry?.data;
    final directKey = '$source/playlist/$id';
    final directBefore = plugin ? null : _direct[directKey];

    String? movedToken;
    if (plugin) {
      movedToken = rawPlaylistTrackToken(rawBefore, from);
    } else if (directBefore is m.Playlist &&
        from >= 0 &&
        from < directBefore.tracks.length) {
      movedToken = directBefore.tracks[from].key;
    }
    // Even without a cache entry yet, the source mutation starts here: a
    // pre-mutation detail fetch must not be allowed to commit over later state.
    // When an entry exists, cache.mutate provides the same protection.
    if (plugin) cache.discardInflight(cacheKey);
    _moveCachedPlaylistTrack(source, id, from, to, expectedTrack: movedToken);
    try {
      await s.movePlaylistTrack(id, from, to);
      // A background refresh may have completed while the mutation was in
      // flight; make sure its older ordering does not remain cached. This is
      // skipped when the optimistic move is already present.
      _moveCachedPlaylistTrack(source, id, from, to, expectedTrack: movedToken);
      return true;
    } catch (e) {
      if (plugin && cachedEntry != null) {
        cache.restore(cacheKey, req.policy, rawBefore);
      } else if (!plugin && directBefore != null) {
        _direct[directKey] = directBefore;
      }
      showToast(_why(e, L.toastMovePlaylistTrackFailed));
      return false;
    } finally {
      _movingPlaylistTracks.remove(movingKey);
    }
  }

  /// 从歌单 [playlist] 里删掉这首。成功返回 true。
  Future<bool> removeFromPlaylist(Track t, String playlist) async {
    final r = t.ref;
    if (r?.source == 'local' && hasLocalPlaylist(playlist)) {
      final ok = removeTrackFromLocalPlaylist(playlist, r!.key);
      if (ok) showToast(L.toastRemovedFromPlaylist);
      return ok;
    }
    final s = r == null ? null : sources[r.source];
    if (r == null || s == null) return false;
    try {
      await s.removeFromPlaylist(playlist, [r.id]);
      _playlistChanged(r.source, playlist);
      showToast(L.toastRemovedFromPlaylist);
      return true;
    } catch (e) {
      showToast(_why(e, L.toastRemoveFromPlaylistFailed));
      return false;
    }
  }

  /// 放这首歌的相似歌曲。
  Future<void> playSimilar(Track t) async {
    final r = t.ref;
    final s = r == null ? null : sources[r.source];
    if (r == null || s == null) return;
    try {
      final ts = [
        for (final x in await getData(DataReq.similar(r.source, r.id)))
          if (!x.unavailable) Track.of(x.withSource(r.source)),
      ];
      if (ts.isEmpty) return showToast(L.toastNoSimilarFound);
      playList([t, ...ts], name: L.toastSimilarQueueName(t.title));
    } catch (e) {
      showToast(_why(e, L.toastFindSimilarFailed));
    }
  }

  /// 执行插件加的菜单项，再按插件的结果提示、复制、打开页面或放歌。
  Future<void> runMenuAction(
    m.MenuEntry e,
    Track t, {
    String playlist = '',
  }) async {
    final r = t.ref;
    final s = r == null ? null : sources[r.source];
    if (r == null || s == null) return;
    try {
      final res = await s.menuAction(e.id, r, playlist: playlist);
      if (res.copy.isNotEmpty) {
        await Clipboard.setData(ClipboardData(text: res.copy));
      }
      if (res.toast.isNotEmpty) {
        showToast(res.toast);
      } else if (res.copy.isNotEmpty) {
        showToast(L.stateCopied);
      }
      if (res.openKind.isNotEmpty && res.openId.isNotEmpty) {
        open(remoteRoute(res.openKind, r.source, res.openId));
      }
      if (res.tracks.isNotEmpty) {
        playList([
          for (final x in res.tracks)
            if (!x.unavailable) Track.of(x.withSource(r.source)),
        ], name: res.name.isEmpty ? e.title : res.name);
      }
      if (res.station.isNotEmpty) {
        playStation(
          r.source,
          res.station,
          res.name.isEmpty ? e.title : res.name,
          seed: res.seed,
        );
      }
    } catch (err) {
      showToast(_why(err, L.toastActionFailed(e.title)));
    }
  }

  void _topUpStation() {
    final st = station;
    if (st == null || _stationBusy || index < queue.length - 2) return;
    _stationBusy = true;
    final from = queueFrom;
    stationBatch(st.$1, st.$2, seed: queue.last.ref?.id ?? '')
        .then(
          (ts) {
            if (queueFrom != from) return;
            final have = {for (final t in queue) t.key};
            final add = [
              for (final t in ts)
                if (have.add(t.key)) t,
            ];
            queue.addAll(add);
            if (add.isNotEmpty) _playerStructureChanged();
            checkLiked(add);
            if (_stationStalled) {
              _stationStalled = false;
              if (add.isEmpty) {
                playing = false;
              } else {
                index++;
                position = 0;
                playing = true;
              }
              _sync();
            }
            notifyListeners();
          },
          onError: (Object _) {
            if (!_stationStalled) return;
            _stationStalled = false;
            playing = false;
            notifyListeners();
          },
        )
        .whenComplete(() => _stationBusy = false);
  }

  /// 源能不能对这首歌说「不喜欢」。
  bool canDislike(Track t) {
    final r = t.ref;
    return r != null && (sources[r.source]?.can(Op.dislike) ?? false);
  }

  /// 不喜欢：告诉源，并从队列里拿掉；正在放的就跳到下一首。
  Future<void> dislike(Track t) async {
    final ref = t.ref;
    final s = ref == null ? null : sources[ref.source];
    if (ref == null || s == null || !s.can(Op.dislike)) return;
    if (queueLocked && queue.any((q) => q.key == t.key)) {
      _blockedByQueueLock();
      return;
    }
    final st = station;
    final i = queue.indexWhere((q) => q.key == t.key);
    if (i >= 0 && i == index) {
      next();
      if (index == i + 1) {
        _removeQueueEntryAt(i);
        index--;
      }
    } else if (i >= 0) {
      _removeQueueEntryAt(i);
      if (i < index) index--;
    }
    _playerStructureChanged();
    notifyListeners();
    try {
      await s.dislike(
        ref.id,
        station: st != null && st.$1 == ref.source ? st.$2 : '',
      );
      showToast(L.toastDisliked);
    } on SourceError catch (e) {
      showToast(
        e.reason.isEmpty ? L.toastDislikeFailed(s.info.name) : e.reason,
      );
    }
  }

  // ───── 评论 ─────
  final Map<String, CommentFeed> _comments = {};

  /// 当前歌曲的源有没有评论。
  bool get canComments {
    final r = track.ref;
    return r != null && (sources[r.source]?.can(Op.comments) ?? false);
  }

  /// [t] 按 [sort] 排的评论；切回来时还是原来那份，翻到哪里接着翻。
  CommentFeed? commentsOf(Track t, CommentSort sort) {
    final r = t.ref;
    final s = r == null ? null : sources[r.source];
    if (r == null || s == null || !s.can(Op.comments)) return null;
    final k = '${t.key}|${sort.id}';
    final hit = _comments.remove(k);
    if (hit != null) return _comments[k] = hit;
    if (_comments.length >= 12) {
      final old = _comments.keys.first;
      _comments.remove(old)!.dispose();
    }
    return _comments[k] = CommentFeed(s, r.id, sort);
  }

  // ───── 相似歌曲 ─────
  // 存在缓存里（一天内不重取）；转成界面的 Track 按源数据的那份列表记一次。
  final _similarTracks = Expando<List<Track>>();
  final Set<String> _similarLoading = {}, _similarFailed = {};

  /// 当前歌曲的源能不能给出相似歌曲（本地音乐不能）。
  bool get canSimilar {
    final r = track.ref;
    return r != null && (sources[r.source]?.can(Op.similar) ?? false);
  }

  /// 和 [t] 相似的歌；还没取过时开始取，取到前返回 null。
  List<Track>? similarTo(Track t) {
    final r = t.ref;
    if (r == null) return const [];
    final s = sources[r.source];
    if (s == null || !s.can(Op.similar)) return const [];
    final req = DataReq.similar(r.source, r.id);
    final got = peekData(req);
    if (got != null) {
      return _similarTracks[got] ??= [
        for (final x in got)
          if (!x.unavailable) Track.of(x.withSource(s.id)),
      ];
    }
    if (_similarFailed.contains(t.key)) return const [];
    if (_similarLoading.add(t.key)) {
      getData(req)
          .then<void>((_) {}, onError: (_) => _similarFailed.add(t.key))
          .whenComplete(() {
            _similarLoading.remove(t.key);
            notifyListeners();
          });
    }
    return null;
  }

  void setRepeatMode(RepeatMode mode) {
    if (repeatMode == mode) return;
    repeatMode = mode;
    _playerStructureChanged();
    notifyListeners();
    if (playing) {
      _schedulePrefetch();
      _reconcileNext();
    }
  }

  void toggleRepeat() {
    repeatMode = switch (repeatMode) {
      RepeatMode.off => RepeatMode.all,
      RepeatMode.all => RepeatMode.one,
      RepeatMode.one => RepeatMode.off,
    };
    _playerStructureChanged();
    notifyListeners();
    if (playing) {
      _schedulePrefetch();
      _reconcileNext();
    }
  }

  /// 喜欢 / 取消喜欢一首歌。来自插件的歌同步到源（比如平台上的「我喜欢的音乐」歌单），
  /// 先改界面，源报错再改回来。
  void toggleLike([Track? t]) {
    final tr = t ?? track;
    final k = tr.key;
    // 上一次还没回来：再点会和失败回滚互相打架，先不理
    if (_liking.contains(k)) return;
    final ref = tr.ref;
    final s = ref == null ? null : sources[ref.source];
    // 本地歌曲（ref 为空，或来自 'local' 源）只改本地喜欢列表；来自其它源的歌，
    // 源不支持 like 时心保持不变，只提示。源没注册时保持原来的本地点亮行为。
    if (ref != null &&
        ref.source.isNotEmpty &&
        ref.source != 'local' &&
        s != null &&
        !s.can(Op.like)) {
      showToast(L.toastLikesReadOnly);
      return;
    }
    final on = !liked.contains(k);
    void set(bool v) => setLiked(k, v);
    set(on);
    notifyListeners();
    if (ref == null || s == null || !s.can(Op.like)) return;
    _liking.add(k);
    s
        .like(ref.id, on)
        .then(
          (_) {
            _rememberLikeKnown(k);
            _libraryTrack(s, tr, on);
          },
          onError: (Object e) {
            set(!on);
            notifyListeners();
            showToast(
              e is SourceError && e.reason.isNotEmpty
                  ? e.reason
                  : (on ? L.toastLikeFailed : L.toastUnlikeFailed),
            );
          },
        )
        .whenComplete(() => _liking.remove(k));
  }

  /// 正在告诉源喜欢 / 取消喜欢的歌（key）。
  final _liking = <String>{};

  /// 流媒体源的音乐库就是喜欢的歌和收藏的专辑：喜欢 / 收藏成功后直接改已加载的
  /// 音乐库，不用整个重新加载。自建服务器这类「整个曲库」的源不受影响。
  SourceLibrary? _streamingLibrary(Source s) =>
      s.can(Op.library) ? null : _libraries[s.id];

  void _libraryTrack(Source s, Track t, bool on) {
    final lib = _streamingLibrary(s);
    if (lib == null) return;
    final rest = lib.tracks.where((x) => x.key != t.key);
    lib.tracks = List.unmodifiable([
      if (on)
        Track(
          title: t.title,
          artist: t.artist,
          album: t.album,
          cover: t.cover,
          seconds: t.seconds,
          mv: t.mv,
          ref: t.ref,
          added: DateTime.now(),
        ),
      ...rest,
    ]);
    lib.artists = _libraryArtists(s.id, lib, const []);
    notifyListeners();
  }

  void _libraryAlbum(Source s, Album al, bool on) {
    final lib = _streamingLibrary(s);
    if (lib == null) return;
    final rest = lib.albums.where((x) => x.id != al.id);
    lib.albums = List.unmodifiable([
      if (on)
        Album(
          id: al.id,
          title: al.title,
          artist: al.artist,
          cover: al.cover,
          year: al.year,
          kind: al.kind,
          artistRoute: al.artistRoute,
          artistImage: al.artistImage,
          contentRating: al.contentRating,
          added: DateTime.now(),
          spine: 42 + (al.id.hashCode % 23).abs().toDouble(),
        ),
      ...rest,
    ]);
    lib.artists = _libraryArtists(s.id, lib, const []);
    notifyListeners();
  }

  /// 已经向源问过是否喜欢的歌（Track.key）。
  final Set<String> _likeKnown = {};
  static const _maxLikeKnown = 8000;

  void _rememberLikeKnown(String key) {
    _likeKnown.remove(key);
    _likeKnown.add(key);
    while (_likeKnown.length > _maxLikeKnown) {
      _likeKnown.remove(_likeKnown.first);
    }
  }

  /// 把「我喜欢的歌」端点加载出来的整个曲库记为已喜欢并落盘。
  void _seedLikedCatalog(Iterable<Track> tracks) {
    var changed = false;
    for (final t in tracks) {
      if (liked.add(t.key)) changed = true;
    }
    if (changed) {
      _saveLiked();
      notifyListeners();
    }
  }

  /// 向源查一批歌是否已喜欢，更新 [liked]。问过的不再问；查不到就算了。
  Future<void> checkLiked(Iterable<Track> ts) async {
    final bySource = <String, Map<String, String>>{}; // 源 → 歌 id → key
    for (final t in ts) {
      final ref = t.ref;
      if (ref == null || ref.id.isEmpty || _likeKnown.contains(t.key)) continue;
      _rememberLikeKnown(t.key);
      (bySource[ref.source] ??= {})[ref.id] = t.key;
    }
    for (final MapEntry(key: src, value: ids) in bySource.entries) {
      final s = sources[src];
      if (s == null || !s.can(Op.isLiked)) continue;
      try {
        final r = await s.isLiked(ids.keys.toList());
        var changed = false;
        for (final MapEntry(key: id, value: on) in r.entries) {
          final k = ids[id];
          if (k == null) continue;
          if (on) {
            if (liked.add(k)) changed = true;
          } else {
            if (liked.remove(k)) changed = true;
          }
        }
        if (changed) _saveLiked();
        notifyListeners();
      } catch (_) {
        _likeKnown.removeAll(ids.values);
      }
    }
  }

  void setVolume(double v) {
    volume = v.clamp(0.0, 1.0);
    muted = volume == 0;
    _engine?.setVolume(effectiveVolume);
    _syncSystemVolumeToSink();
    _saveVolumeSoon();
    notifyListeners();
  }

  /// 音量加减 [d]（0~1）；静音时先取消静音。
  void volumeBy(double d) {
    if (muted) {
      muted = false;
      if (volume == 0) volume = 0.1;
    }
    setVolume(volume + d);
  }

  void toggleMute() {
    muted = !muted;
    _engine?.setVolume(effectiveVolume);
    _syncSystemMuteToSink();
    _saveVolumeSoon();
    notifyListeners();
  }

  // ───── 歌词 ─────
  List<LyricLine> _lyrics = const [];
  List<LyricLine> _lyricsBase = const [];
  int _lyricsTranslationGen = 0;
  final Map<String, List<LyricLine>> _lyricsTranslationCache = {};
  String _lyricsTranslationToastKey = '';
  m.Lyrics? _lyricsRaw;
  String? _lyricsKey;
  final Map<String, int> _lyricsRequests = {};
  int _lyricsRequestSerial = 0;

  /// Creates the multi-source lyrics repository; tests swap in a stub.
  @visibleForTesting
  static lr.LyricsRepository Function() lyricsRepoFactory =
      lr.LyricsRepository.new;

  /// 多来源歌词引擎（Apple Music / Lrc.Red / BetterLyrics / Kugou / LRCLIB / Musixmatch）。
  late final lr.LyricsRepository _lyricsRepo = lyricsRepoFactory();

  /// 当前歌词的来源标签（如「Apple Music」「LRCLIB」「Local (.lrc)」），空表示没有。
  String _lyricsSourceLabel = '';

  /// 当前歌词是否逐字同步。
  bool _lyricsWordSynced = false;

  /// 纯文本（无时间戳）歌词，用于没有逐行歌词时的可读回退。
  String _plainLyrics = '';

  /// 手动搜索用的标题/艺人覆盖（空表示用歌曲本身的信息）。
  String _lyricsManualTitle = '';
  String _lyricsManualArtist = '';

  /// 「换一个来源」时排除的 provider id。
  final Set<String> _lyricsExcludes = {};

  /// 每首歌的歌词时间偏移（毫秒），key 为 track.key。持久化在 prefs.json。
  final Map<String, int> lyricsOffsets = {
    for (final e in ((_prefs()['lyricsOffsets'] as Map?) ?? const {}).entries)
      '${e.key}': (e.value as num).toInt(),
  };

  /// 当前歌曲的歌词来源标签（无歌词时为空）。
  String get lyricsSourceLabel =>
      _lyricsKey == track.key ? _lyricsSourceLabel : '';

  /// 当前歌词是否逐字同步。Translation degrades word-sync to line-sync.
  bool get lyricsWordSynced =>
      _lyricsKey == track.key && _lyricsWordSynced && !lyricsTranslation;

  /// 纯文本歌词（没有逐行时间戳时）。
  String get plainLyrics => _lyricsKey == track.key ? _plainLyrics : '';

  /// 仅测试用：绕过 key 门控，读取原始歌词状态字段。
  @visibleForTesting
  ({
    String sourceLabel,
    bool wordSynced,
    String plain,
    String manualTitle,
    String manualArtist,
    Set<String> excludes,
  })
  get debugLyricsState => (
    sourceLabel: _lyricsSourceLabel,
    wordSynced: _lyricsWordSynced,
    plain: _plainLyrics,
    manualTitle: _lyricsManualTitle,
    manualArtist: _lyricsManualArtist,
    excludes: Set.of(_lyricsExcludes),
  );

  /// 仅测试用：直接运行 [lm.LyricsResult] → [LyricLine] 的转换，验证元数据保留。
  @visibleForTesting
  List<LyricLine> debugConvertLyricsResult(lm.LyricsResult r) =>
      _convertLyricsResult(r);

  /// 仅测试用：在切歌前注入“上一首”的歌词状态，验证会被重置。
  @visibleForTesting
  void debugSeedLyricsState({
    String sourceLabel = '',
    bool wordSynced = false,
    String plain = '',
    String manualTitle = '',
    String manualArtist = '',
    Set<String> excludes = const {},
  }) {
    _lyricsSourceLabel = sourceLabel;
    _lyricsWordSynced = wordSynced;
    _plainLyrics = plain;
    _lyricsManualTitle = manualTitle;
    _lyricsManualArtist = manualArtist;
    _lyricsExcludes
      ..clear()
      ..addAll(excludes);
  }

  /// 当前歌曲的歌词偏移（毫秒）。
  int get currentLyricsOffset => lyricsOffsets[track.key] ?? 0;

  /// 当前歌曲的歌词，从来源加载（异步，加载前为空）。
  List<LyricLine> get lyricLines =>
      _lyricsKey == track.key ? _lyrics : const [];

  bool get hasLyrics => lyricLines.isNotEmpty;

  /// 当前歌曲还在向来源取歌词（源支持歌词且尚未完成）。
  bool get lyricsLoading {
    if (_lyricsKey == track.key) return false;
    final ref = track.ref;
    if (ref == null) return false;
    return sources[ref.source] != null ||
        _lyricsRequests.containsKey(track.key);
  }

  List<LyricLine> _parseLyrics(m.Lyrics l) {
    final lines = lrc.lyricLines(l);
    return [
      for (var i = 0; i < lines.length; i++)
        if (lines[i].text.isNotEmpty)
          LyricLine(
            lines[i].text,
            lines[i].translation,
            lines[i].start,
            i + 1 < lines.length && lines[i + 1].text.isEmpty
                ? lines[i + 1].start
                : null,
            lines[i].end > lines[i].start ? lines[i].end - lines[i].start : 0,
            lines[i].words,
            '',
            null,
          ),
    ];
  }

  void _resetPerTrackLyricsState() {
    _lyricsManualTitle = '';
    _lyricsManualArtist = '';
    _lyricsExcludes.clear();
    _lyricsSourceLabel = '';
    _lyricsWordSynced = false;
    _plainLyrics = '';
    _lyricsBase = const [];
    _lyricsTranslationGen++;
  }

  bool _applyCachedLyrics(Track t) {
    if (_lyricsKey == t.key) return false;
    final ref = t.ref;
    if (ref == null) return false;
    final src = sources[ref.source];
    if (src == null || !src.can(Op.lyrics)) return false;
    final cached = peekData(DataReq.lyrics(ref.source, ref.id));
    if (cached == null) return false;
    final parsed = _parseLyrics(cached);
    // An empty cached source entry (e.g. a prefetched local track without a
    // .lrc sidecar) means the source has no lyrics; leave _lyricsKey unset so
    // _loadLyrics still falls through to the multi-source online engine.
    if (parsed.isEmpty) return false;
    _lyricsRaw = cached;
    _lyricsBase = parsed;
    _lyrics = parsed;
    _lyricsKey = t.key;
    // 缓存命中：按缓存的来源恢复元数据（本地 sidecar 有标签，其余留空），
    // 逐字标记与纯文本歌词缓存里没有就清空，避免沿用上一首的值。
    _lyricsSourceLabel = ref.source == 'local' ? 'Local (.lrc)' : '';
    _lyricsWordSynced = false;
    _plainLyrics = '';
    _broadcastLyricsChanged();
    if (lyricsTranslation) unawaited(_applyLyricsTranslation(t, parsed));
    return true;
  }

  /// The line being sung, or -1 when no line is active.
  /// Reads [position], so use it inside a [pos] listener.
  int get lyricIndex {
    final i = lyricAnchorIndex;
    if (i < 0) return -1;
    final clearAt = lyricLines[i].clearAt;
    return clearAt != null &&
            (position * 1000).round() - currentLyricsOffset >= clearAt
        ? -1
        : i;
  }

  /// The last visible line reached, even during an interlude.
  int get lyricAnchorIndex {
    final ls = lyricLines;
    if (ls.isEmpty) return -1;
    if (_lyricsRaw?.untimed == true) return -1;
    // 完全没有逐行时间（所有 cue 同一毫秒）：没有可定位的行。
    if (ls.length >= 2 && ls.every((l) => l.start == ls.first.start)) return -1;
    final ms = (position * 1000).round() - currentLyricsOffset;
    if (ms < ls.first.start) return -1;
    // 开头重复时间戳（如两行都在 [00:00.00]）：在第一个不同的后续时间戳之前
    // 停在第 0 行，避免二分跳到最后一行重复项。
    if (ls.length > 1 && ls[0].start == ls[1].start) {
      for (var i = 2; i < ls.length; i++) {
        if (ls[i].start > ls[0].start) {
          if (ms < ls[i].start) return 0;
          break;
        }
      }
    }
    var lo = 0, hi = ls.length - 1, ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (ls[mid].start <= ms) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  /// 点歌词跳到那一行。
  void seekLyric(int i) {
    final ls = lyricLines;
    if (i < 0 || i >= ls.length) return;
    if (_lyricsRaw?.untimed == true) return;
    final max = playbackDuration > 0 ? playbackDuration : double.infinity;
    final target = ((ls[i].start + currentLyricsOffset) / 1000).clamp(0.0, max);
    seekTo(target);
  }

  /// 设置某首歌的歌词偏移（毫秒）。
  void setLyricsOffset(String trackKey, int offsetMs) {
    lyricsOffsets[trackKey] = offsetMs;
    _savePrefs({'lyricsOffsets': lyricsOffsets});
    notifyListeners();
  }

  /// 相对调整当前歌曲的歌词偏移。
  void adjustLyricsOffset(int deltaMs) {
    setLyricsOffset(track.key, currentLyricsOffset + deltaMs);
  }

  /// 换一个来源重取歌词（排除当前来源）。
  void retryLyricsNextSource() {
    _lyricsExcludes.addAll(
      lp.retryLyricsExcludingCurrent(
        currentId: _lyricsSourceLabel.isEmpty
            ? null
            : lp.lyricsSourceToProviderId(_lyricsSourceLabel),
        excludes: _lyricsExcludes,
      ),
    );
    _loadLyrics(track, force: true);
  }

  /// 用自定义标题/艺人重新搜索歌词。
  void searchLyricsWithQuery(String title, String artist) {
    _lyricsManualTitle = title;
    _lyricsManualArtist = artist;
    _lyricsExcludes.clear();
    _loadLyrics(track, force: true);
  }

  /// 把当前歌词导出为本地 `.lrc`（仅本地曲目）。
  Future<bool> saveCurrentLyricsAsLrc() async {
    final ref = track.ref;
    if (ref == null || ref.source != 'local' || ref.id.isEmpty) return false;
    final ls = lyricLines;
    if (ls.isEmpty) return false;
    String two(int n) => n.toString().padLeft(2, '0');
    final buf = StringBuffer();
    for (final l in ls) {
      final ms = l.start < 0 ? 0 : l.start;
      final min = ms ~/ 60000;
      final sec = (ms ~/ 1000) % 60;
      final hun = ((ms % 1000) / 10).round() % 100;
      buf.writeln(
        '[${two(min)}:${two(sec)}.${hun.toString().padLeft(2, '0')}] ${l.text}',
      );
    }
    try {
      final sidecar = '${p.withoutExtension(ref.id)}.lrc';
      await File(sidecar).writeAsString(buf.toString().trim());
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 把 [lm.LyricsResult] 转成界面的 [LyricLine] 列表。
  List<LyricLine> _convertLyricsResult(lm.LyricsResult r) {
    _lyricsSourceLabel = r.source;
    _lyricsWordSynced = r.isWordSynced;
    _plainLyrics = r.plainLyrics;
    if (r.lines.isEmpty) return const [];
    return [
      for (var i = 0; i < r.lines.length; i++)
        if (r.lines[i].text.trim().isNotEmpty)
          LyricLine(
            r.lines[i].text.trim(),
            '',
            r.lines[i].timeMs,
            i + 1 < r.lines.length && r.lines[i + 1].text.trim().isEmpty
                ? r.lines[i + 1].timeMs
                : null,
            r.lines[i].durationMs,
            [
              for (final s in r.lines[i].syllables)
                m.LyricWord(
                  start: s.timeMs,
                  end: s.timeMs + s.durationMs,
                  text: s.text,
                ),
            ],
            r.lines[i].transliteration,
            r.lines[i].agent,
          ),
    ];
  }

  Future<void> _loadLyrics(Track t, {bool force = false}) async {
    final ref = t.ref;
    if (ref == null || (!force && _lyricsKey == t.key)) return;
    // 选中了歌词提供者时它优先于源缓存（本地曲目除外：sidecar 先行）。
    if (!force &&
        (ref.source == 'local' || _selectedLyricsProvider() == null) &&
        _applyCachedLyrics(t)) {
      notifyListeners();
      return;
    }
    final src = sources[ref.source];
    bool current() =>
        track.key == t.key &&
        (ref.source != 'local' || identical(sources[ref.source], src));
    final request = ++_lyricsRequestSerial;
    _lyricsRequests[t.key] = request;
    bool currentRequest() =>
        current() && !_disposed && _lyricsRequests[t.key] == request;
    m.Lyrics? sourceLyrics;
    // 独立歌词提供者只在真正装载时问（这里），预取路径绝不调用它；
    // 它只收到标题/歌手/专辑/时长，结果只留在内存里。
    Future<(m.Lyrics, PluginSource)?> tryProvider() async {
      final provider = _selectedLyricsProvider();
      if (provider == null) return null;
      m.Lyrics? found;
      try {
        found = await provider.lookupLyrics(
          title: t.title,
          artists: [
            for (final a in ref.artists)
              if (a.name.isNotEmpty) a.name,
          ],
          album: ref.album.name,
          durationMs: ref.duration,
        );
      } catch (_) {
        return null;
      }
      if (found == null || !currentRequest()) return null;
      return _parseLyrics(found).isEmpty ? null : (found, provider);
    }

    try {
      try {
        if (ref.source != 'local') {
          final provided = await tryProvider();
          if (provided != null) {
            _settleLyrics(
              t,
              provided.$1,
              sourceLabel: provided.$2.tr(provided.$2.info.name),
            );
            return;
          }
        }
        final l = src == null || !src.can(Op.lyrics)
            ? const m.Lyrics()
            : await getData(DataReq.lyrics(ref.source, ref.id));
        if (!currentRequest()) return;
        sourceLyrics = l;
        final parsed = _parseLyrics(l);
        if (parsed.isNotEmpty) {
          _settleLyrics(
            t,
            l,
            parsed: parsed,
            sourceLabel: ref.source == 'local' ? 'Local (.lrc)' : '',
          );
          return;
        }
        if (ref.source == 'local') {
          final provided = await tryProvider();
          if (provided != null) {
            _settleLyrics(
              t,
              provided.$1,
              sourceLabel: provided.$2.tr(provided.$2.info.name),
            );
            return;
          }
        }
      } catch (_) {
        if (!currentRequest()) return;
        sourceLyrics = null;
        // 源取歌词失败：本地曲目先问选中的提供者，再走多来源引擎。
        if (ref.source == 'local') {
          final provided = await tryProvider();
          if (provided != null) {
            _settleLyrics(
              t,
              provided.$1,
              sourceLabel: provided.$2.tr(provided.$2.info.name),
            );
            return;
          }
        }
      }
      // 源没有歌词：走多来源在线引擎（本地曲目也会匹配在线歌词）。
      // 测试环境下跳过真实网络，避免拖慢/卡住测试（注入了桩仓库时除外）。
      if (Platform.environment['FLUTTER_TEST'] == 'true' &&
          identical(lyricsRepoFactory, lr.LyricsRepository.new)) {
        if (currentRequest()) _settleLyrics(t, sourceLyrics);
        return;
      }
      try {
        final title = _lyricsManualTitle.isNotEmpty
            ? _lyricsManualTitle
            : t.title;
        final artist = _lyricsManualArtist.isNotEmpty
            ? _lyricsManualArtist
            : t.artist;
        _lyricsRepo.extraProviderIds = lyricsExtraProviders.toSet();
        final result = await _lyricsRepo
            .getLyrics(
              title: title,
              artist: artist,
              album: t.album,
              durationSeconds: t.seconds,
              filePath: ref.source == 'local' ? ref.id : null,
              videoId: t.ref?.videoId,
              preferredProviderId: 'auto',
              excludeProviderIds: _lyricsExcludes,
              onPartialResult: (partial) {
                if (!currentRequest()) return;
                final converted = _convertLyricsResult(partial);
                if (converted.isNotEmpty) {
                  _lyricsRaw = null;
                  _lyricsBase = converted;
                  _lyrics = converted;
                  _lyricsKey = t.key;
                  notifyListeners();
                }
              },
            )
            .timeout(
              const Duration(seconds: 15),
              onTimeout: () => const lm.LyricsResult.empty(),
            );
        if (!currentRequest()) return;
        final converted = _convertLyricsResult(result);
        _settleLyrics(
          t,
          null,
          parsed: converted,
          sourceLabel: result.source,
          wordSynced: result.isWordSynced,
          plain: result.plainLyrics,
        );
      } catch (_) {
        if (currentRequest()) _settleLyrics(t, sourceLyrics);
      }
    } finally {
      if (_lyricsRequests[t.key] == request) {
        _lyricsRequests.remove(t.key);
      }
    }
  }

  /// 标记当前歌曲歌词请求已完成，并向获准的桥接插件发送一次 `lyricsChanged` 快照。
  void _settleLyrics(
    Track t,
    m.Lyrics? lyrics, {
    List<LyricLine>? parsed,
    String sourceLabel = '',
    bool wordSynced = false,
    String plain = '',
  }) {
    final base = parsed ?? (lyrics == null ? const [] : _parseLyrics(lyrics));
    _lyricsRaw = lyrics;
    _lyricsBase = base;
    _lyrics = base;
    _lyricsKey = t.key;
    _lyricsSourceLabel = sourceLabel;
    _lyricsWordSynced = wordSynced;
    _plainLyrics = plain;
    _broadcastLyricsChanged();
    notifyListeners();
    if (lyricsTranslation && base.isNotEmpty) {
      unawaited(_applyLyricsTranslation(t, base));
    }
  }

  Future<void> _applyLyricsTranslation(Track t, List<LyricLine> base) async {
    if (!lyricsTranslation) return;
    final target = effectiveLyricsTranslationLang;
    final cacheKey = '${t.key}|$target';
    final cached = _lyricsTranslationCache.remove(cacheKey);
    if (cached != null) {
      _lyricsTranslationCache[cacheKey] = cached;
      if (_lyricsKey == t.key && track.key == t.key) {
        _lyrics = cached;
        notifyListeners();
      }
      return;
    }
    final gen = ++_lyricsTranslationGen;
    List<LyricLine>? translated;
    try {
      final override = lyricsTranslatorOverride;
      translated = override != null
          ? await override(base, target)
          : await lt.translateLyricLines(base, targetLang: target);
    } catch (_) {
      translated = null;
    }
    if (_disposed ||
        gen != _lyricsTranslationGen ||
        !lyricsTranslation ||
        _lyricsKey != t.key ||
        track.key != t.key) {
      return;
    }
    if (translated == null) {
      _lyrics = base;
      if (_lyricsTranslationToastKey != t.key) {
        _lyricsTranslationToastKey = t.key;
        showToast(L.lyricsTranslationFailed);
      }
      notifyListeners();
      return;
    }
    _lyricsTranslationCache[cacheKey] = translated;
    while (_lyricsTranslationCache.length > 20) {
      _lyricsTranslationCache.remove(_lyricsTranslationCache.keys.first);
    }
    _lyrics = translated;
    notifyListeners();
  }

  double get effectiveVolume => muted ? 0 : volume;

  // ───── 设置 ─────
  int _swatch = _swatchIndexOf(_prefs()['swatch']);
  String lang = _prefs()['lang'] as String? ?? 'system';
  LibraryDefaultTab _libraryDefaultTab = _libraryDefaultTabOf(
    _prefs()['libraryDefaultTab'],
  );

  LibraryDefaultTab get libraryDefaultTab => _libraryDefaultTab;
  String get defaultLibraryPath => '/library/${_libraryDefaultTab.name}';

  static LibraryDefaultTab _libraryDefaultTabOf(Object? v) => LibraryDefaultTab
      .values
      .firstWhere((t) => t.name == v, orElse: () => LibraryDefaultTab.albums);

  static String _initialStartPath() {
    final prefs = _prefs();
    final saved = prefs['start'] as String?;
    if (saved == null || saved.startsWith('/library')) {
      return '/library/${_libraryDefaultTabOf(prefs['libraryDefaultTab']).name}';
    }
    return saved;
  }

  void setLibraryDefaultTab(LibraryDefaultTab tab) {
    if (_libraryDefaultTab == tab) return;
    _libraryDefaultTab = tab;
    final savedStart = _prefs()['start'] as String?;
    _savePrefs({
      'libraryDefaultTab': tab.name,
      if (savedStart != null && savedStart.startsWith('/library'))
        'start': defaultLibraryPath,
    });
    notifyListeners();
  }

  /// On: the mini player always shows the current lyric. Off: only while hovering its progress bar.
  bool _miniLyric = _prefs()['miniLyric'] as bool? ?? true;
  bool get miniLyric => _miniLyric;
  set miniLyric(bool v) {
    _miniLyric = v;
    _savePrefs({'miniLyric': v});
  }

  bool tray = false;

  /// Closing the window hides/minimizes it and keeps the app (and playback) running.
  /// The native side learns about it through _syncWindowPrefs in shell.dart.
  /// On by default; only an explicitly saved false turns it off.
  bool _keepRunning = _prefs()['keepRunning'] != false;
  bool get keepRunning => _keepRunning;
  set keepRunning(bool v) {
    _keepRunning = v;
    _savePrefs({'keepRunning': v});
  }

  /// Show a system notification when playback switches to another track.
  bool _trackChangeNotification =
      _prefs()['trackChangeNotification'] as bool? ?? true;
  bool get trackChangeNotification => _trackChangeNotification;

  void setTrackChangeNotification(bool v) {
    if (_trackChangeNotification == v) return;
    _trackChangeNotification = v;
    _savePrefs({'trackChangeNotification': v});
    notifyListeners();
  }

  /// 灵动岛（只有 macOS）：屏幕顶部刘海处的迷你播放器，默认开。
  bool island = _prefs()['dynamicIsland'] as bool? ?? true;

  void setIsland(bool v) {
    if (island == v) return;
    island = v;
    _savePrefs({'dynamicIsland': v});
    notifyListeners();
  }

  /// macOS only: whether the Dynamic Island follows the system primary display
  /// instead of preferring the built-in notch. Default off (prefer notch).
  bool islandPrimaryDisplay = _prefs()['islandPrimaryDisplay'] == true;

  void setIslandPrimaryDisplay(bool v) {
    if (islandPrimaryDisplay == v) return;
    islandPrimaryDisplay = v;
    _savePrefs({'islandPrimaryDisplay': v});
    notifyListeners();
  }

  /// macOS only: while playing, the Dock icon shows the current track's album
  /// art; anything else (paused, no art, off) restores the app icon. Default
  /// on; an explicit choice of either value is kept in prefs. The native side
  /// learns about it through MediaSession's update payload.
  bool dockArt = _prefs()['dockArt'] as bool? ?? true;

  void setDockArt(bool v) {
    if (dockArt == v) return;
    dockArt = v;
    _savePrefs({'dockArt': v});
    notifyListeners();
  }

  int get swatch => _swatch;
  Locale? get locale => AppLanguage.byCode(lang).locale;

  static bool _validSwatch(int index) =>
      index >= 0 && index < swatchKeys.length;

  /// Prefs store the swatch by key (e.g. 'mint'); anything unknown falls back to 0.
  static int _swatchIndexOf(Object? key) {
    final i = key is String ? swatchKeys.indexOf(key) : -1;
    return i < 0 ? 0 : i;
  }

  void setSwatch(int index) {
    if (!_validSwatch(index) || _swatch == index) return;
    _swatch = index;
    _savePrefs({'swatch': swatchKeys[index]});
    notifyListeners();
  }

  void setLang(String code) {
    final normalized = AppLanguage.byCode(code).code;
    if (lang == normalized) return;
    lang = normalized;
    _savePrefs({'lang': lang});
    notifyListeners();
  }

  /// Bytes each managed disk cache uses now.
  Future<CacheSizes> cacheSizes() async => CacheSizes(
    api: await cache.size(),
    images: await ImageDiskCache.instance.size(),
    audio: await audioCache.size(),
    coverColors: await CoverColors.instance.size(),
  );

  /// Updates the total cache limit (in bytes, `0` = unlimited), persists it to prefs.json,
  /// and immediately trims disk caches to honor the new limit.
  Future<void> setCacheLimitBytes(int bytes) async {
    if (bytes < 0) return;
    if (_cacheLimitBytes == bytes) return;
    _cacheLimitBytes = bytes;
    _savePrefs({'cacheLimitBytes': bytes});
    cache.maxBytes = bytes;
    ImageDiskCache.instance.maxBytes = bytes;
    audioCache.maxBytes = bytes;
    notifyListeners();
    await trimCaches(force: true);
  }

  /// Trims expired entries and evicts least-recently-used files across disk caches
  /// when combined usage exceeds [cacheLimitBytes].
  Future<void> trimCaches({bool force = false}) async {
    await audioCache.trim(force: force);
    if (_cacheLimitBytes <= 0) return;
    await ImageDiskCache.instance.trim();
    await cache.trim();

    var total =
        await cache.size() +
        await ImageDiskCache.instance.size() +
        await audioCache.size();
    if (total <= _cacheLimitBytes) return;

    final entries = [
      ...await cache.evictableEntries(),
      ...await ImageDiskCache.instance.evictableEntries(),
      ...await audioCache.evictableEntries(force: force),
    ]..sort((a, b) => a.modified.compareTo(b.modified));

    final target = (_cacheLimitBytes * 0.9).floor();
    for (final e in entries) {
      if (total <= target) break;
      await e.delete();
      total -= e.bytes;
    }
  }

  /// Clears selected cache categories (all categories when [categories] is omitted).
  Future<void> clearCache({Set<CacheCategory>? categories}) async {
    final targets = categories ?? CacheCategory.values.toSet();
    if (targets.isEmpty) return;

    if (targets.contains(CacheCategory.audio)) {
      _cancelPrefetch();
      _preloadedStreams.clear();
      await audioCache.clear();
    }
    if (targets.contains(CacheCategory.images)) {
      await ImageDiskCache.instance.clear();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    }
    if (targets.contains(CacheCategory.api)) {
      await cache.clear();
      _direct.clear();
      _scheduleRefresh();
    }
    if (targets.contains(CacheCategory.coverColors)) {
      await CoverColors.instance.clear();
    }
    notifyListeners();
  }

  /// Deletes only YesPlayMusic-managed cache subdirectories/files inside [root],
  /// never touching unrelated user files.
  static Future<void> clearManagedCacheDir(String root) async {
    for (final sub in const ['api', 'images', 'audio']) {
      try {
        final d = Directory(p.join(root, sub));
        if (await d.exists()) await d.delete(recursive: true);
      } on FileSystemException catch (e) {
        debugPrint('cache dir clear ($sub): $e');
      }
    }
    for (final name in const ['cover_colors.json', 'cover_colors.json.tmp']) {
      try {
        final f = File(p.join(root, name));
        if (await f.exists()) await f.delete();
      } on FileSystemException catch (e) {
        debugPrint('cache dir clear ($name): $e');
      }
    }
  }

  /// Switches the cache root directory, clearing only managed cache contents in the previous
  /// directory. Returns `false` if [newDir] is empty or resolves to the same path.
  Future<bool> setCacheDir(String newDir, {bool? caseInsensitive}) async {
    final normalized = _normalizeCachePath(newDir);
    if (normalized.isEmpty) return false;
    final oldRoot = _cacheRoot;
    if (sameCacheDirPath(
      oldRoot,
      normalized,
      caseInsensitive: caseInsensitive,
    )) {
      return false;
    }

    await Directory(normalized).create(recursive: true);

    _cancelPrefetch();
    _preloadedStreams.clear();
    await cache.clear();
    await ImageDiskCache.instance.clear();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await audioCache.clear();
    await CoverColors.instance.clear();
    await clearManagedCacheDir(oldRoot);

    _cacheRoot = normalized;
    cache.setDir(p.join(_cacheRoot, 'api'));
    ImageDiskCache.instance.setDir(p.join(_cacheRoot, 'images'));
    audioCache.setDir(p.join(_cacheRoot, 'audio'));
    CoverColors.instance.initDiskCache(p.join(_cacheRoot, 'cover_colors.json'));

    _savePrefs({'cacheDir': hasCustomCacheDir ? _cacheRoot : null});
    _direct.clear();
    _scheduleRefresh();
    notifyListeners();
    return true;
  }

  /// Restores the cache directory to [defaultCacheRoot], clearing the previous custom cache.
  Future<bool> resetCacheDir({bool? caseInsensitive}) =>
      setCacheDir(defaultCacheRoot(), caseInsensitive: caseInsensitive);

  /// 当前主题是深色（Sage + Cream 为浅色，Wimbledon 为深色）。
  bool get isDark => _theme != AppTheme.sageCream;

  AppTheme _theme = AppTheme.fromKey(_prefs()['theme']);
  AppTheme get theme => _theme;

  void setTheme(AppTheme t) {
    if (_theme == t) return;
    _theme = t;
    _savePrefs({'theme': t.key});
    notifyListeners();
  }

  void applyTheme() {
    if (_theme == AppTheme.sageCream) {
      P = Palette.sageCream;
      accent = sageAccent;
      accentOnDark = sageAccentOnDark;
    } else if (_theme == AppTheme.wimbledon) {
      P = Palette.wimbledon;
      accent = wimbledonAccent;
      accentOnDark = wimbledonAccentOnDark;
    } else {
      P = Palette.darkPalette;
      accent = swatchesDark[swatch];
      accentOnDark = accent;
    }
  }

  void update(void Function() f) {
    f();
    notifyListeners();
  }

  // ───── 页面里需要跨页保留的一点状态 ─────
  /// Session-only scroll positions and small page selections needed to restore them.
  /// Never written to prefs; bounded by the store's LRU.
  final scrollMemory = ScrollRestorationStore();

  String shelfId = '';
  int shelfSort = 1;
  LibrarySongSort songSort = _songSortOf(_prefs()['songSort']);
  bool songSortDescending = _songSortDescendingOf(_prefs()['songSort']);

  static LibrarySongSort _songSortOf(Object? v) => LibrarySongSort.values
      .firstWhere((s) => s.name == v, orElse: () => LibrarySongSort.added);

  static bool _songSortDescendingOf(Object? sortName) =>
      _songSortOf(sortName) != LibrarySongSort.added &&
      _prefs()['songSortDescending'] == true;

  /// Selects the library song sort (or flips direction when the same
  /// alphabetic/duration tab is chosen again; added time is never reversed).
  void selectSongSort(LibrarySongSort next) {
    if (next != LibrarySongSort.added && songSort == next) {
      songSortDescending = !songSortDescending;
    } else {
      songSort = next;
      songSortDescending = false;
    }
    _savePrefs({
      'songSort': songSort.name,
      'songSortDescending': songSortDescending,
    });
    notifyListeners();
  }

  /// 收藏的专辑（[albumOf] 用的 id）。
  final Set<String> savedAlbums = {};

  /// 收藏的歌单（[playlistKey] 生成的键）。
  final Set<String> savedPlaylists = {};
  final Set<String> _savingPlaylists = {};

  static String playlistKey(String source, String id) => '$source/$id';

  void _syncLibraryPlaylists(String source, List<m.Playlist> list) {
    final prefix = '$source/';
    savedPlaylists.removeWhere((k) => k.startsWith(prefix));
    for (final p in list) {
      if (!p.mine && p.saved) savedPlaylists.add(playlistKey(source, p.id));
    }
  }

  /// 从歌单详情响应同步收藏状态（build 期间调用也安全）。
  void syncPlaylistSaved(String source, String id, bool saved) {
    final k = playlistKey(source, id);
    if (_savingPlaylists.contains(k)) return;
    saved ? savedPlaylists.add(k) : savedPlaylists.remove(k);
  }

  void _libraryPlaylist(Source s, m.Playlist pl, bool on) {
    final lib = _libraries[s.id];
    if (lib == null) return;
    final rest = lib.playlists.where((x) => x.id != pl.id);
    lib.playlists = List.unmodifiable([
      if (on)
        m.Playlist(
          id: pl.id,
          name: pl.name,
          imageUrl: pl.imageUrl,
          description: pl.description,
          owner: pl.owner,
          subtitle: pl.subtitle,
          trackCount: pl.trackCount,
          mine: pl.mine,
          saved: true,
          fixed: pl.fixed,
          plays: pl.plays,
        ),
      ...rest,
    ]);
    notifyListeners();
  }

  /// 收藏 / 取消收藏一个歌单；乐观更新，源报错就回滚。
  Future<void> toggleSavePlaylist(String source, m.Playlist pl) async {
    final s = sources[source];
    if (s == null || !s.can(Op.savePlaylist)) return;
    final k = playlistKey(source, pl.id);
    if (!_savingPlaylists.add(k)) return;
    final on = !savedPlaylists.contains(k);
    void set(bool v) => v ? savedPlaylists.add(k) : savedPlaylists.remove(k);
    set(on);
    notifyListeners();
    try {
      await s.savePlaylist(pl.id, on);
      _libraryPlaylist(s, pl, on);
      cache.invalidate('${cacheSpace(source)}/playlist/${pl.id}');
      cache.invalidate('${cacheSpace(source)}/library/playlists');
    } catch (e) {
      set(!on);
      notifyListeners();
      showToast(
        e is SourceError && e.reason.isNotEmpty
            ? e.reason
            : (on ? L.toastSavePlaylistFailed : L.toastUnsavePlaylistFailed),
      );
      return;
    } finally {
      _savingPlaylists.remove(k);
    }
    showToast(on ? L.toastPlaylistSaved(pl.name) : L.toastPlaylistUnsaved);
  }

  /// 收藏 / 取消收藏一张专辑；插件的专辑同步到源，源报错就改回来。
  Future<void> toggleSaveAlbum(Album al) async {
    final on = !savedAlbums.contains(al.id);
    void set(bool v) => v ? savedAlbums.add(al.id) : savedAlbums.remove(al.id);
    set(on);
    notifyListeners();
    final i = al.id.indexOf('/');
    if (al.id.startsWith('@') && i > 1) {
      final s = sources[al.id.substring(1, i)];
      if (s != null && s.can(Op.saveAlbum)) {
        try {
          await s.saveAlbum(al.id.substring(i + 1), on);
          _libraryAlbum(s, al, on);
        } catch (e) {
          set(!on);
          notifyListeners();
          showToast(
            e is SourceError && e.reason.isNotEmpty
                ? e.reason
                : (on ? L.toastSaveAlbumFailed : L.toastUnsaveAlbumFailed),
          );
          return;
        }
      }
    }
    showToast(on ? L.toastAlbumSaved(al.title) : L.toastAlbumUnsaved);
  }

  // ───── MCP Server ─────
  McpConfig mcpConfig = McpConfig.fromJson(_prefs()['mcp']);
  late final McpServer mcp = McpServer(this, onStatusChanged: notifyListeners);

  Future<void> startMcpIfEnabled() async {
    if (mcpConfig.enabled) {
      await mcp.applyConfig(mcpConfig);
    }
  }

  Future<void> updateMcpConfig(McpConfig next) async {
    final normalized = (next.requireAuth && next.token.isEmpty)
        ? next.copyWith(token: McpConfig.generateToken())
        : next;
    mcpConfig = normalized;
    _savePrefs({'mcp': normalized.toJson()});
    await mcp.applyConfig(normalized);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _loadedKey = null;
    _scanGen++;
    _scanSrc?.cancelScan();
    _pluginGen++; // 正在自动重启的插件不再放回来
    mcp.stop(notify: false);
    _trimTimer?.cancel();
    _refreshTimer?.cancel();
    _pluginUpdateTimer?.cancel();
    _prefetchTimer?.cancel();
    _playbackTimer?.cancel();
    _sleepTick?.cancel();
    // 停手半秒内退出：把还没写的均衡器设置写掉
    if (_eqSave?.isActive ?? false) {
      _eqSave!.cancel();
      _savePrefs({'eq': eq.toJson()});
    }
    _cacheSub?.cancel();
    // 拖完音量半秒内退出：把还没写的音量写掉
    if (_volumeSave?.isActive ?? false) {
      _volumeSave!.cancel();
      _savePrefs({'volume': volume, 'muted': muted});
    }
    _playerSave?.cancel();
    _playerStateDirty = false;
    if (hasQueue) _playerStore.writeNow(_playerSnapshot());
    _engineKey = null;
    _engine?.dispose();
    _pluginDiagnostics.dispose();
    if (identical(PluginSource.onAsk, _pluginAsk)) PluginSource.onAsk = null;
    if (identical(PluginSource.onClosing, _pluginClosing)) {
      PluginSource.onClosing = null;
    }
    pluginUi.dispose();
    _cacheInvalidationQueue.dispose();
    audioCache.dispose();
    cache.dispose();
    sources.closeAll();
    pos.dispose();
    _playerSave?.cancel();
    super.dispose();
  }
}

/// 通过 InheritedNotifier 下发，任何改动都会让依赖它的组件重建。
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child})
    : super(notifier: state);

  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;

  /// 只读取，不订阅。
  static AppState read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}

extension AppX on BuildContext {
  AppState get app => AppScope.of(this);
  AppState get appRead => AppScope.read(this);
}

/// 一个源的音乐库，加载中会逐步填上。
class SourceLibrary {
  /// 上次开始从源加载的时间，[AppState.refreshLibrary] 用来限制频率。
  DateTime loadedAt = DateTime.now();
  bool refreshing = false;

  List<Track> tracks = const [];
  List<Album> albums = const [];
  List<m.Playlist> playlists = const [];
  List<LibraryArtist> artists = const [];

  /// 正在加载的部分：tracks、albums、playlists、artists。
  final Set<String> loading = {};
  final Map<String, Object> errors = {};
}

/// 音乐库「艺人」里的一位。
class LibraryArtist {
  const LibraryArtist({
    this.id = '',
    required this.name,
    required this.cover,
    this.hasAvatar = false,
    required this.route,
    required this.weight,
  });
  final String id, name, cover;

  /// cover 本身就是艺人头像（而不是从曲目或专辑封面凑的）。
  final bool hasAvatar;

  /// 点进去的页面；为空就不能点。
  final String route;

  /// 曲库里这位艺人的歌曲数（或专辑数），显示在列表里并决定排序。
  final int weight;
}

/// 插件登录时要应用显示的东西。
class SignInPrompt {
  const SignInPrompt({
    required this.source,
    required this.name,
    required this.qr,
    required this.text,
  });
  final String source, name, qr, text;
}

/// 从搜索结果里点开过的一样东西：歌、专辑、歌手或歌单。
class SearchHit {
  const SearchHit({
    required this.kind,
    required this.source,
    required this.id,
    required this.title,
    this.sub = '',
    this.cover = '',
    this.track,
  });

  /// track / album / artist / playlist。
  final String kind;
  final String source, id, title, sub, cover;

  /// 歌曲本身，点了直接放。
  final m.Track? track;

  String get key => '$source:$kind:$id';

  factory SearchHit.ofTrack(m.Track t) => SearchHit(
    kind: 'track',
    source: t.source,
    id: t.id,
    title: t.name,
    sub: t.artistNames,
    cover: t.album.imageUrl,
    track: t,
  );

  factory SearchHit.fromJson(Map<String, Object?> j) => SearchHit(
    kind: j['kind'] as String? ?? '',
    source: j['source'] as String? ?? '',
    id: j['id'] as String? ?? '',
    title: j['title'] as String? ?? '',
    sub: j['sub'] as String? ?? '',
    cover: j['cover'] as String? ?? '',
    track: j['track'] is Map
        ? m.Track.fromJson((j['track'] as Map).cast())
        : null,
  );

  Map<String, Object?> toJson() => {
    'kind': kind,
    'source': source,
    'id': id,
    'title': title,
    if (sub.isNotEmpty) 'sub': sub,
    if (cover.isNotEmpty) 'cover': cover,
    if (track != null) 'track': track!.toJson(),
  };
}
