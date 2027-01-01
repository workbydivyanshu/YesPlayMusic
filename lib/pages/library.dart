import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../cache/requests.dart';
import '../cover_color.dart';
import '../data.dart';
import '../l10n/l10n.dart';
import '../menus.dart';
import '../music/models.dart' as m;
import '../music/source.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'common.dart';
import 'page_skeletons.dart' show SongsSkeleton;
import 'settings.dart' show openPluginSettings;
import 'playlist_transfer.dart' show importPlaylistM3u;
import 'folders.dart' show localMusicFolders, FoldersBody;
import 'remote.dart' show Notice, errorText;
import 'links.dart';

/// Height of the library header (tab row); page content starts below it.
const _headerH = 122.0;

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, required this.tab});
  final String tab;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final _filter = TextEditingController();
  final _filterFocus = FocusNode();
  final _listFocus = FocusNode();
  late String _sourceId;
  AppState? _app;

  @override
  void initState() {
    super.initState();
    final app = context.appRead;
    _app = app;
    _sourceId = app.effectiveSourceId;
    app.songsFilterFocus.addListener(_focusSongsFilter);
  }

  void _focusSongsFilter() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _filterFocus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(LibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = context.appRead.effectiveSourceId;
    if (next != _sourceId) {
      _sourceId = next;
      _filter.clear();
    }
  }

  @override
  void dispose() {
    _app?.songsFilterFocus.removeListener(_focusSongsFilter);
    _filter.dispose();
    _filterFocus.dispose();
    _listFocus.dispose();
    super.dispose();
  }

  KeyEventResult _onFilterEscape() {
    if (_filter.text.isNotEmpty) {
      _filter.clear();
      setState(() {});
    } else {
      _listFocus.requestFocus();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final activeTab =
        widget.tab == 'folders' &&
            !(app.showLibraryFolders && app.effectiveSourceId == 'local')
        ? 'albums'
        : widget.tab;
    Widget body;
    Widget? right;
    var rightTop = 77.0;
    if (app.pendingPluginSource) {
      body = Notice(context.l10n.stateLoading);
    } else if (app.library == null) {
      // 本地没扫到音乐、也没选插件：整个音乐库为空（定稿 · 空状态 v30）
      body = const _LibraryEmpty();
    } else {
      switch (activeTab) {
        case 'songs' || 'liked':
          body = _SongsBody(
            filter: _filter,
            filterFocus: _filterFocus,
            listFocus: _listFocus,
            likedOnly: activeTab == 'liked',
          );
          right = FilterPill(
            controller: _filter,
            focusNode: _filterFocus,
            placeholder: context.l10n.libraryFilterPlaceholder,
            onChanged: (_) => setState(() {}),
            onEscape: _onFilterEscape,
          );
          rightTop = 66;
        case 'playlists':
          body = const _PlaylistsBody();
          right = _PlaylistTabs();
        case 'artists':
          body = const _ArtistsBody();
        case 'folders'
            when app.showLibraryFolders && app.effectiveSourceId == 'local':
          body = const FoldersBody();
        default:
          body = const _AlbumsBody();
          right = TextTabs(
            labels: [context.l10n.sortTitleAZ, context.l10n.sortReleaseDate],
            selected: app.shelfSort,
            onChanged: (i) => app.update(() => app.shelfSort = i),
          );
      }
    }
    return Stack(
      children: [
        Positioned.fill(
          top: _headerH,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 280),
            switchInCurve: Curves.easeOutCubic,
            transitionBuilder: (c, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0, 0.015),
                  end: Offset.zero,
                ).animate(a),
                child: c,
              ),
            ),
            layoutBuilder: (cur, prev) =>
                Stack(fit: StackFit.expand, children: [...prev, ?cur]),
            child: KeyedSubtree(key: ValueKey(activeTab), child: body),
          ),
        ),
        _LibraryHeader(active: activeTab, right: right, rightTop: rightTop),
      ],
    );
  }
}

class _LibraryHeader extends StatelessWidget {
  const _LibraryHeader({required this.active, this.right, this.rightTop = 77});
  final String active;
  final Widget? right;
  final double rightTop;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final pending = app.pendingPluginSource;
    final lib = app.library;
    final locale = Localizations.localeOf(context);
    // 还在加载、一个都没到的显示省略号
    String n(String part, int count) =>
        pending || (count == 0 && (lib?.loading.contains(part) ?? false))
        ? '…'
        : formatCount(count, locale);
    final l = context.l10n;
    // folders tab count = number of folders, not tracks
    final folderCount =
        app.showLibraryFolders && app.effectiveSourceId == 'local'
        ? localMusicFolders(
            app.musicFolders,
            app.library?.tracks ?? const [],
          ).length
        : 0;
    final likedCount = [
      for (final t in lib?.tracks ?? const <Track>[])
        if (app.liked.contains(t.key)) t,
    ].length;
    final tabs2 = [
      (l.tabSongs, n('tracks', lib?.tracks.length ?? 0), 'songs'),
      (l.tabLiked, n('tracks', likedCount), 'liked'),
      (l.tabAlbums, n('albums', lib?.albums.length ?? 0), 'albums'),
      (l.tabPlaylists, n('playlists', app.playlists.length), 'playlists'),
      (l.tabArtists, n('artists', lib?.artists.length ?? 0), 'artists'),
      if (app.showLibraryFolders && app.effectiveSourceId == 'local')
        (l.tabFolders, formatCount(folderCount, locale), 'folders'),
    ];
    final selected = math.max(0, tabs2.indexWhere((t) => t.$3 == active));
    // 整个音乐库为空（没加音乐来源、本地也没歌）：只留空状态，标签和 Coverflow 都不显示
    if (!pending && lib == null) return const SizedBox(height: _headerH);
    return SizedBox(
      height: _headerH,
      child: Stack(
        children: [
          // 音乐库是侧边栏的一级页面，不放返回按钮。
          // Coverflow 是当前标签的另一个视图，入口放在标签行右端，与标签垂直居中（y = 86）。
          Positioned(
            right: 40,
            top: 66,
            child: active == 'folders'
                ? const SizedBox.shrink()
                : IconBtn(
                    key: const Key('library-coverflow'),
                    'coverflow',
                    size: BtnSize.m,
                    tip: 'Coverflow',
                    onTap: () => app.go('/coverflow/$active'),
                  ),
          ),
          Positioned(
            left: 40,
            // 紧贴 72 高的标题栏拖动区下方
            top: 72,
            child: LineTabs(
              showLine: false,
              items: [for (final t in tabs2) (t.$1, t.$2)],
              selected: selected,
              onChanged: (i) => app.replace('/library/${tabs2[i].$3}'),
            ),
          ),
          // 排序/筛选控件在 Coverflow 按钮左边（按钮 40 宽 + 24 间距）
          if (right != null)
            Positioned(right: 104, top: rightTop, child: right!),
        ],
      ),
    );
  }
}

/// 唱片架上的专辑：当前源的音乐库。
List<Album> _shelf(AppState app) => app.library?.albums ?? const [];

/// 空状态在内容区里的位置：定稿里标题在窗口 y≈360，按内容区从 140 开始排版。
/// 头部后来上移了，多出的顶部内边距让空状态留在原处。
Widget _emptyAt(Widget child) => Padding(
  padding: const EdgeInsets.only(top: 140 - _headerH),
  child: Align(alignment: const Alignment(0, -0.3), child: child),
);

/// 整个音乐库为空：扫描中提示正在扫描，否则引导添加音乐文件夹或装插件。
class _LibraryEmpty extends StatelessWidget {
  const _LibraryEmpty();

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    if (app.scanning) {
      return _emptyAt(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ScanningTitle(l.sourceScanning),
            const SizedBox(height: 12),
            // 第一个文件出现前也占位，标题才不会跳动
            Opacity(
              opacity: app.scanProgress > 0 ? 1 : 0,
              child: tx(
                l.countSongs(app.scanProgress),
                14,
                w: w500,
                c: P.muted,
              ),
            ),
          ],
        ),
      );
    }
    return _emptyAt(
      EmptyMessage(
        title: l.libraryEmptyTitle,
        actions: [
          Btn(
            label: l.sourceAddMusicFolder,
            kind: BtnKind.primary,
            onTap: () async {
              final dir = await getDirectoryPath(
                confirmButtonText: l.actionAdd,
              );
              if (dir != null) await app.addMusicFolder(dir);
            },
          ),
          Btn(label: l.libraryAddSource, onTap: () => openPluginSettings(app)),
        ],
      ),
    );
  }
}

/// 扫描中文案：去掉末尾静态省略号，用三个依次淡入的点表示进行中；
/// 点始终占位，避免主文字左右晃动。
class _ScanningTitle extends StatefulWidget {
  const _ScanningTitle(this.label);
  final String label;

  @override
  State<_ScanningTitle> createState() => _ScanningTitleState();
}

class _ScanningTitleState extends State<_ScanningTitle>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  /// 第 [i] 个点（0..2）在周期 [v]（0..1）里的透明度：依次淡入，末尾一同淡出。
  double _dotOpacity(double v, int i) {
    final start = 0.20 + i * 0.22;
    if (v < start) return 0;
    if (v < start + 0.12) return (v - start) / 0.12;
    if (v < 0.90) return 1;
    return (1 - v) / 0.10;
  }

  @override
  Widget build(BuildContext context) {
    final base = widget.label.replaceFirst(RegExp(r'[…\.]+$'), '');
    final style = ts(30, w: w900, f: F.wide, c: P.ink);
    return Semantics(
      label: widget.label,
      excludeSemantics: true,
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (context, _) {
          final v = _ctrl.value;
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(base, style: style),
              for (var i = 0; i < 3; i++)
                Opacity(
                  opacity: _dotOpacity(v, i).clamp(0.0, 1.0),
                  child: Text('.', style: style),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// 音乐库某个标签还没有内容时：加载中、出错或空。
Widget? _emptyState(
  BuildContext context,
  AppState app,
  String part,
  int count,
  String title,
) {
  final l = context.l10n;
  final lib = app.library;
  if (lib == null || count > 0) return null;
  final err = lib.errors[part];
  if (err != null) {
    return Notice(
      errorText(err),
      action: l.actionRetry,
      onAction: app.reloadLibrary,
    );
  }
  if (lib.loading.contains(part)) return Notice(l.stateLoading);
  return _emptyAt(
    EmptyMessage(
      title: title,
      actions: [Btn(label: l.actionGoSearch, onTap: () => app.go('/search'))],
    ),
  );
}

// ═════════════ 专辑：唱片架 ═════════════

/// 书脊卡片上的发行年份，例如「2022」；不知道时为空。
String _releasedText(Album a) {
  final y = a.released?.year ?? a.year;
  return y > 0 ? '$y' : '';
}

/// 发行时间换成可比较的数：有日期用日期，只有年份按年初算，都没有为 null。
double? _releasedAt(Album a) {
  final d = a.released;
  if (d != null) return d.year + (d.month - 1) / 12 + (d.day - 1) / 365;
  return a.year > 0 ? a.year.toDouble() : null;
}

class _ShelfTimelineData {
  const _ShelfTimelineData({required this.positions, required this.marks});

  final List<double> positions;

  /// Shelf index, label text, and importance level for each first-in-group mark.
  final List<(int, String, int)> marks;
}

class _AlbumsBody extends StatefulWidget {
  const _AlbumsBody();

  @override
  State<_AlbumsBody> createState() => _AlbumsBodyState();
}

class _AlbumsBodyState extends State<_AlbumsBody>
    with SingleTickerProviderStateMixin {
  final _focus = FocusNode();

  // 手感照搬 Coverflow：
  // - 整个唱片架只由一个连续位置 [_anim]（选中下标，可以是小数）决定，
  //   每本的位置和抽出程度都是它的函数，没有各自独立的动画；
  // - 拖动（鼠标、触控板都走 GestureDetector）固定 [_dragPx] 走一本；
  // - 松手按速度多走 0.15 秒，取整，弹簧落位；滚轮一格一本；
  // - 拖动中不改选中，落位时才写回。
  late final AnimationController _anim = AnimationController.unbounded(
    vsync: this,
  )..addStatusListener((_) => mounted ? setState(() {}) : null);
  int _target = -1; // 要停的下标；-1 是还没定位
  double? _drag; // 拖动中的连续位置

  /// 设计稿尺寸：唱片架 + 时间轴在 760 高的区域里（1440×900 窗口）。
  static const _designH = 760.0;

  /// 拖多少（设计稿像素）走一本，和 Coverflow 一样。
  static const _dragPx = 115.0;

  List<Album>? _orderInput;
  int _orderSort = -1;
  List<Album> _ordered = const [];
  List<Album>? _geometryInput;
  ShelfGeometry? _geometry;
  List<Album>? _timelineInput;
  int _timelineSort = -1;
  _ShelfTimelineData? _timelineData;

  List<Album> _order(List<Album> input, int sort) {
    // Library lists are immutable snapshots replaced as a whole, so identity
    // is a complete invalidation key for their contents.
    if (identical(input, _orderInput) && sort == _orderSort) return _ordered;
    final list = List.of(input);
    if (sort == 0) {
      list.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
    } else {
      // 发行时间：最新的在最左，不知道的放最后，保持原来的顺序
      final at = {for (final (i, a) in list.indexed) a: i};
      list.sort((a, b) {
        final x = _releasedAt(a), y = _releasedAt(b);
        if (x != null && y != null && x != y) return y.compareTo(x);
        if (x != null && y == null) return -1;
        if (x == null && y != null) return 1;
        return at[a]!.compareTo(at[b]!);
      });
    }
    _orderInput = input;
    _orderSort = sort;
    return _ordered = List.unmodifiable(list);
  }

  ShelfGeometry _geometryFor(List<Album> list) {
    if (!identical(list, _geometryInput) || _geometry == null) {
      _geometryInput = list;
      _geometry = ShelfGeometry(list);
    }
    return _geometry!;
  }

  static String _titleInitial(Album a) => sortInitial(a.title);

  _ShelfTimelineData _timelineDataFor(List<Album> list, int sort) {
    final cached = _timelineData;
    if (cached != null &&
        identical(list, _timelineInput) &&
        sort == _timelineSort) {
      return cached;
    }
    final positions = List<double>.unmodifiable([
      for (var i = 0; i < list.length; i++) i.toDouble(),
    ]);
    final marks = <(int, String, int)>[];
    if (sort == 0) {
      final seen = <String>{};
      for (final (i, a) in list.indexed) {
        final initial = _titleInitial(a);
        if (seen.add(initial)) marks.add((i, initial, 0));
      }
    } else {
      int yearOf(Album a) => a.released?.year ?? a.year;
      for (final (i, a) in list.indexed) {
        final y = yearOf(a);
        if (y <= 0 || (i > 0 && yearOf(list[i - 1]) == y)) continue;
        marks.add((i, '$y', y % 10 == 0 ? 2 : (y % 5 == 0 ? 1 : 0)));
      }
    }
    _timelineInput = list;
    _timelineSort = sort;
    return _timelineData = _ShelfTimelineData(
      positions: positions,
      marks: List.unmodifiable(marks),
    );
  }

  /// Cache of built shelf-item widget subtrees, keyed by everything they are
  /// built from: the ordered list (immutable, replaced as a whole), the
  /// record's index, the selected index (entrance delay depends on it), the
  /// open fraction, whether the shelf is at rest, and the global palette.
  ///
  /// During the spring animation only the at-most-two opening records change
  /// inputs; every closed spine is rebuilt from identical inputs frame after
  /// frame. Handing the framework the *same* widget instance skips the whole
  /// subtree build — spine text widgets, cover resolution widgets, menus —
  /// while elements still rebuild on inherited changes (locale, text style,
  /// theme) exactly as before. Cover color arrivals are unaffected:
  /// [_ShelfItem] subscribes to [CoverColors] itself. The cache is small and
  /// bounded: fractional open values churn during animation, so entries are
  /// dropped as the map fills.
  final _shelfChildren =
      <(List<Album>, int, int, double, bool, Palette), Widget>{};

  Widget _shelfChild(
    List<Album> list,
    int sel,
    int i,
    double open,
    bool still,
    AppState app,
  ) {
    final key = (list, i, sel, open, still, P);
    final cached = _shelfChildren[key];
    if (cached != null) return cached;
    final child = LayoutId(
      id: i,
      child: FadeIn(
        key: ValueKey(list[i].id),
        delay: math.min((i - sel).abs() * 25, 400),
        dy: 24,
        child: _ShelfItem(
          album: list[i],
          open: open,
          still: still,
          onTap: () => i == _target
              ? app.go(AppState.albumRoute(list[i].id))
              : _goTo(list, i),
        ),
      ),
    );
    // Fractional open values change continuously during animation and can
    // never hit; only fully closed spines (the vast majority) are cached.
    if (open != 0) return child;
    if (_shelfChildren.length > 512) _shelfChildren.clear();
    return _shelfChildren[key] = child;
  }

  /// 选中第 [i] 本并弹簧滑过去。
  void _goTo(List<Album> list, int i) {
    _target = i.clamp(0, list.length - 1);
    _drag = null;
    _anim.animateTo(
      _target.toDouble(),
      duration: const Duration(milliseconds: 520),
      curve: const SpringCurve(bounce: 0.06),
    );
    final app = context.appRead;
    if (list[_target].id != app.shelfId) {
      app.update(() => app.shelfId = list[_target].id);
    }
    setState(() {});
  }

  @override
  void dispose() {
    _anim.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final list = _order(_shelf(app), app.shelfSort);
    final empty = _emptyState(
      context,
      app,
      'albums',
      list.length,
      context.l10n.libraryNoAlbums,
    );
    if (empty != null || list.isEmpty) return empty ?? const SizedBox();
    final n = list.length;
    final shelfGeometry = _geometryFor(list);
    final sel = math.max(0, shelfGeometry.indexById[app.shelfId] ?? -1);
    if (_target < 0) {
      // 第一次显示：直接停在选中的那本
      _target = sel;
      _anim.value = sel.toDouble();
    } else if (sel != _target && _drag == null) {
      // 选中从别处变了（排序、菜单）：滑过去
      _target = sel;
      _anim.animateTo(
        sel.toDouble(),
        duration: const Duration(milliseconds: 520),
        curve: const SpringCurve(bounce: 0.06),
      );
    }
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (_, e) {
        if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
          _goTo(list, _target + 1);
          return KeyEventResult.handled;
        }
        if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _goTo(list, _target - 1);
          return KeyEventResult.handled;
        }
        if (e.logicalKey == LogicalKeyboardKey.enter) {
          app.go(AppState.albumRoute(list[_target].id));
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      // 整块按窗口高度等比缩放，宽度按比例换算，保证不同窗口大小下比例一致
      child: LayoutBuilder(
        builder: (context, box) {
          final s = (box.maxHeight / _designH).clamp(0.55, 2.0);
          return FittedBox(
            fit: BoxFit.contain,
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: box.maxWidth / s,
              height: box.maxHeight / s,
              child: Column(
                children: [
                  const SizedBox(height: 4),
                  SizedBox(
                    height: 548,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: (_) {
                        _anim.stop();
                        _drag = _anim.value;
                      },
                      onHorizontalDragUpdate: (d) {
                        if (_drag == null) return;
                        _drag = (_drag! - d.delta.dx / _dragPx).clamp(
                          -0.4,
                          n - 1 + 0.4,
                        );
                        _anim.value = _drag!;
                      },
                      onHorizontalDragEnd: (d) {
                        if (_drag == null) return;
                        final v =
                            _drag! -
                            d.velocity.pixelsPerSecond.dx / _dragPx * 0.15;
                        _goTo(list, v.round());
                      },
                      onHorizontalDragCancel: () {
                        if (_drag != null) _goTo(list, _drag!.round());
                      },
                      child: Listener(
                        // 鼠标滚轮一格一本
                        onPointerSignal: (e) {
                          if (e is PointerScrollEvent) {
                            final d =
                                e.scrollDelta.dx.abs() > e.scrollDelta.dy.abs()
                                ? e.scrollDelta.dx
                                : e.scrollDelta.dy;
                            if (d.abs() > 4) {
                              _goTo(list, _target + d.sign.toInt());
                            }
                          }
                        },
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: AnimatedBuilder(
                                animation: _anim,
                                builder: (_, _) {
                                  final pos = _anim.value;
                                  final still =
                                      _drag == null && !_anim.isAnimating;
                                  return ClipRect(
                                    child: LayoutBuilder(
                                      builder: (_, shelfBox) {
                                        final frame = shelfGeometry.frame(
                                          pos,
                                          shelfBox.maxWidth,
                                        );
                                        final visible = frame.visibleIndexes();
                                        return CustomMultiChildLayout(
                                          delegate: _CenterShelf(frame: frame),
                                          children: [
                                            for (final i in visible)
                                              _shelfChild(
                                                list,
                                                sel,
                                                i,
                                                _shelfOpen(i, pos),
                                                still,
                                                app,
                                              ),
                                          ],
                                        );
                                      },
                                    ),
                                  );
                                },
                              ),
                            ),
                            // 两侧边缘渐隐
                            for (final left in [true, false])
                              Positioned(
                                left: left ? 0 : null,
                                right: left ? null : 0,
                                top: 0,
                                bottom: 0,
                                width: 120,
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: left
                                            ? Alignment.centerRight
                                            : Alignment.centerLeft,
                                        end: left
                                            ? Alignment.centerLeft
                                            : Alignment.centerRight,
                                        colors: [
                                          P.ground.withValues(alpha: 0),
                                          P.ground,
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // 书架底到时间轴顶 12（定稿 · 音乐库 · 专辑 v16）
                  const SizedBox(height: 12),
                  _timeline(list, _target),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// 时间轴。发行时间排序：专辑加进音乐库的时间，都不知道时按设计稿均匀铺开；
  /// 标题排序：按书架顺序均匀铺开，底下标首字母（定稿 · 书脊时间轴 D′）。
  Widget _timeline(List<Album> list, int sel) {
    void pick(int i) => _goTo(list, i);
    final sort = context.appRead.shelfSort;
    final data = _timelineDataFor(list, sort);
    final positions = data.positions;
    if (sort == 0) {
      final cur = _titleInitial(list[sel]);
      final marks = <TickMark>[
        for (final (i, text, level) in data.marks)
          (pos: i.toDouble(), text: text, strong: text == cur, level: level),
      ];
      return _Timeline(
        from: 0,
        to: math.max(1, list.length - 1).toDouble(),
        positions: positions,
        marks: marks,
        current: sel,
        hoverLabel: (_, i) => list[i].title,
        onPick: pick,
      );
    }
    // 发行时间：和书架一样一本一格、最新的在最左，跨度几十年也不会挤在一头。
    // 底下在每年第一本的位置标年份，放不下时优先留整十年、整五年。
    int yearOf(Album a) => a.released?.year ?? a.year;
    final cur = yearOf(list[sel]);
    final marks = <TickMark>[
      for (final (i, text, level) in data.marks)
        (
          pos: i.toDouble(),
          text: text,
          strong: (int.tryParse(text) ?? 0) == cur,
          level: level,
        ),
    ];
    String when(double _, int i) {
      final a = list[i], d = a.released;
      if (d != null) return '${d.year}.${d.month.toString().padLeft(2, '0')}';
      return a.year > 0 ? '${a.year}' : a.title;
    }

    return _Timeline(
      from: 0,
      to: math.max(1, list.length - 1).toDouble(),
      positions: positions,
      marks: marks,
      current: sel,
      hoverLabel: when,
      onPick: pick,
    );
  }
}

/// 第 [i] 本在连续位置 [pos] 时的抽出程度：正中间是 1，离开一格就收回成书脊。
/// 和 Coverflow 里正面封面转向侧面一样，只取决于和当前位置的距离。
double _shelfOpen(int i, double pos) => (1 - (i - pos).abs()).clamp(0.0, 1.0);

const _shelfSpacing = 4.0;
const _shelfOverscan = 160.0;

double _shelfItemHeight(int i, double pos) => 512 + 36 * _shelfOpen(i, pos);

/// Precomputed shelf geometry inputs for one immutable ordered album list.
///
/// Only records within one index of the continuous shelf position are pulled
/// out; every other record keeps its spine width. That makes exact geometry a
/// small adjustment over these prefix spine positions, rather than two full
/// width/prefix passes over the whole shelf for every animation frame.
class ShelfGeometry {
  ShelfGeometry(List<Album> albums)
    : spines = List.unmodifiable([for (final a in albums) a.spine]),
      indexById = Map.unmodifiable(() {
        final out = <String, int>{};
        for (final (i, a) in albums.indexed) {
          out.putIfAbsent(a.id, () => i);
        }
        return out;
      }()),
      baseLefts = List.unmodifiable(() {
        final out = <double>[];
        var x = 0.0;
        for (final a in albums) {
          out.add(x);
          x += a.spine + _shelfSpacing;
        }
        return out;
      }());

  /// Closed spine widths in shelf order.
  final List<double> spines;

  /// Left edge of every record when all records are closed.
  final List<double> baseLefts;

  /// Album id to sorted shelf index, used to avoid a linear scan on rebuilds.
  final Map<String, int> indexById;

  int get length => spines.length;

  ShelfGeometryFrame frame(double pos, double viewportWidth) =>
      ShelfGeometryFrame(this, pos, viewportWidth);
}

/// Exact shelf geometry at one continuous position and viewport width.
class ShelfGeometryFrame {
  factory ShelfGeometryFrame(
    ShelfGeometry geometry,
    double pos,
    double viewportWidth,
  ) {
    final affected = _affectedFor(geometry, pos);
    return ShelfGeometryFrame._(
      geometry,
      pos,
      viewportWidth,
      affected,
      _computeShift(geometry, pos, viewportWidth, affected),
    );
  }

  ShelfGeometryFrame._(
    this.geometry,
    this.pos,
    this.viewportWidth,
    this.affected,
    this.shift,
  );

  final ShelfGeometry geometry;
  final double pos;
  final double viewportWidth;

  /// Width expansion over the closed spine for the at-most-two open records.
  final List<(int, double)> affected;

  /// Horizontal shift placing the interpolated current record at the center.
  final double shift;

  List<int>? _visible;

  static List<(int, double)> _affectedFor(ShelfGeometry geometry, double pos) =>
      [
        for (var i = pos.floor() - 1; i <= pos.floor() + 2; i++)
          if (i >= 0 && i < geometry.length && _shelfOpen(i, pos) > 0)
            (i, (436 - geometry.spines[i]) * _shelfOpen(i, pos)),
      ];

  static double _expansionBefore(List<(int, double)> affected, int index) {
    var out = 0.0;
    for (final (i, extra) in affected) {
      if (i < index) out += extra;
    }
    return out;
  }

  static double _expansionAt(List<(int, double)> affected, int index) {
    for (final (i, extra) in affected) {
      if (i == index) return extra;
    }
    return 0;
  }

  static double _widthAt(
    ShelfGeometry geometry,
    List<(int, double)> affected,
    int index,
  ) => geometry.spines[index] + _expansionAt(affected, index);

  static double _leftAt(
    ShelfGeometry geometry,
    List<(int, double)> affected,
    int index,
  ) => geometry.baseLefts[index] + _expansionBefore(affected, index);

  static double _centerAt(
    ShelfGeometry geometry,
    List<(int, double)> affected,
    int index,
  ) {
    final width = _widthAt(geometry, affected, index);
    return _leftAt(geometry, affected, index) + width / 2;
  }

  static double _computeShift(
    ShelfGeometry geometry,
    double pos,
    double viewportWidth,
    List<(int, double)> affected,
  ) {
    final n = geometry.length;
    if (n == 0) return 0;
    final double anchor;
    if (n == 1) {
      // Allow dragging a little past both ends (rubber band), extrapolating
      // from the outermost slot.
      anchor = _centerAt(geometry, affected, 0) + pos * 48;
    } else {
      var lo = pos.floor();
      if (lo < 0) {
        lo = 0;
      } else if (lo > n - 2) {
        lo = n - 2;
      }
      final a = _centerAt(geometry, affected, lo);
      final b = _centerAt(geometry, affected, lo + 1);
      anchor = a + (b - a) * (pos - lo);
    }
    return viewportWidth / 2 - anchor;
  }

  double widthAt(int index) => _widthAt(geometry, affected, index);

  double leftAt(int index) => _leftAt(geometry, affected, index);

  double rightAt(int index) => leftAt(index) + widthAt(index);

  double centerAt(int index) => _centerAt(geometry, affected, index);

  /// Indexes intersecting the viewport plus the shelf overscan. Positions are
  /// monotonic in shelf order, so visibility is a pair of binary searches
  /// instead of a scan over every album.
  List<int> visibleIndexes() {
    final cached = _visible;
    if (cached != null) return cached;
    final n = geometry.length;
    if (n == 0 || !viewportWidth.isFinite || viewportWidth <= 0) {
      return _visible = const [];
    }

    var lo = 0, hi = n;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (shift + rightAt(mid) > -_shelfOverscan) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    final first = lo;
    if (first == n) return _visible = const [];

    lo = first;
    hi = n;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (shift + leftAt(mid) < viewportWidth + _shelfOverscan) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final end = lo;
    return _visible = end <= first
        ? const []
        : [for (var i = first; i < end; i++) i];
  }
}

/// 唱片架排版：书脊从左到右依次排开（间距 4），整体平移使「当前位置」落在正中间。
/// [ShelfGeometryFrame.pos] 可以是小数，在相邻两本的中心之间插值；各本宽度也是 pos 的函数，
/// 所以同一个 pos 排出来永远一样，拖动、停住、动画都不会抖。
class _CenterShelf extends MultiChildLayoutDelegate {
  _CenterShelf({required this.frame});
  final ShelfGeometryFrame frame;

  @override
  void performLayout(Size size) {
    for (final i in frame.visibleIndexes()) {
      if (!hasChild(i)) continue;
      final childSize = layoutChild(
        i,
        BoxConstraints.tight(
          Size(frame.widthAt(i), _shelfItemHeight(i, frame.pos)),
        ),
      );
      positionChild(
        i,
        Offset(frame.shift + frame.leftAt(i), size.height - childSize.height),
      );
    }
  }

  @override
  bool shouldRelayout(_CenterShelf old) =>
      old.frame.pos != frame.pos ||
      old.frame.viewportWidth != frame.viewportWidth ||
      !identical(old.frame.geometry, frame.geometry);
}

class _ShelfItem extends StatelessWidget {
  const _ShelfItem({
    required this.album,
    required this.open,
    required this.still,
    required this.onTap,
  });
  final Album album;

  /// 抽出程度 0~1，由唱片架的连续位置直接算出（见 [_shelfOpen]）。
  final double open;

  /// 书架静止；只有静止时悬停才让书脊上浮。
  final bool still;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: CoverColors.instance,
      builder: (context, _) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    final al = album;
    // 书脊和卡片用封面提取色
    final pal = CoverColors.instance.peek(al.cover) ?? CoverPalette.fallback;
    final bg = pal.card;
    final fg = pal.onCard;
    return Tap(
      onTap: onTap,
      onMenu: (p) => showMenu(context, p, albumMenu(context, al)),
      builder: (_, h, _) => Builder(
        builder: (context) {
          final o = open;
          final w = al.spine + (420 - al.spine) * o;
          final hgt = 512 + 36 * o;
          return AnimatedSlide(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            offset: Offset(0, h && still && o == 0 ? -10 / hgt : 0),
            child: Container(
              width: math.max(w, 1),
              height: hgt,
              margin: EdgeInsets.symmetric(horizontal: 8 * o),
              decoration: squircle(
                8 + 10 * o,
                color: bg,
                shadows: o > 0.01
                    ? [
                        BoxShadow(
                          color: ba(0.67 * o),
                          blurRadius: 48,
                          offset: Offset(0, 24 * o),
                          spreadRadius: -8,
                        ),
                      ]
                    : null,
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  // 书脊
                  if (o < 0.6)
                    Positioned.fill(
                      child: Opacity(
                        opacity: (1 - o / 0.6).clamp(0.0, 1.0),
                        child: OverflowBox(
                          alignment: Alignment.topLeft,
                          maxWidth: al.spine,
                          minWidth: al.spine,
                          child: Stack(
                            children: [
                              Positioned(
                                top: 18,
                                left: 0,
                                right: 0,
                                height: hgt - al.spine - 30,
                                child: RotatedBox(
                                  quarterTurns: 1,
                                  // Align 放松交叉轴约束，文字才会在书脊宽度内居中
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.baseline,
                                      textBaseline: TextBaseline.alphabetic,
                                      children: [
                                        Flexible(
                                          flex: 2,
                                          child: RatedTitle(
                                            al.title,
                                            al.contentRating,
                                            style: ts(
                                              15,
                                              w: w800,
                                              f: F.semi,
                                              c: fg,
                                            ),
                                            onCover: !pal.darkText,
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Flexible(
                                          child: tx(
                                            al.artist,
                                            11,
                                            w: w600,
                                            c: fg.withValues(alpha: 0.7),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                left: 6,
                                bottom: 6,
                                child: Cover(
                                  al.cover,
                                  w: al.spine - 12,
                                  h: al.spine - 12,
                                  r: 4,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  // 抽出的卡片
                  if (o > 0.4)
                    Positioned(
                      left: 20,
                      top: 20,
                      child: Opacity(
                        opacity: ((o - 0.4) / 0.6).clamp(0.0, 1.0),
                        // 只限宽度：中文标题的回退字体行高更大，固定高度会溢出
                        child: SizedBox(
                          width: 380,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Cover(al.cover, w: 380, h: 380, r: 10),
                              const SizedBox(height: 10),
                              RatedTitle(
                                al.title,
                                al.contentRating,
                                style: ts(30, w: w900, f: F.wide, c: fg),
                                onCover: !pal.darkText,
                              ),
                              const SizedBox(height: 6),
                              Padding(
                                padding: const EdgeInsets.only(left: 2),
                                // 艺人和发行年份之间留空隙，年份淡一点
                                child: Row(
                                  children: [
                                    Flexible(
                                      child: tx(
                                        al.artist,
                                        13,
                                        w: w600,
                                        c: fg.withValues(alpha: 0.75),
                                      ),
                                    ),
                                    if (_releasedText(al).isNotEmpty) ...[
                                      const SizedBox(width: 12),
                                      tx(
                                        _releasedText(al),
                                        13,
                                        w: w600,
                                        c: fg.withValues(alpha: 0.5),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Tap(
                                    tip: context.l10n.actionPlay,
                                    // 播放整张（插件的先取曲目）
                                    onTap: () =>
                                        context.appRead.playAlbumById(al.id),
                                    builder: (_, h, p) => PressScale(
                                      pressed: p,
                                      hover: h,
                                      up: 1.06,
                                      child: Container(
                                        width: 56,
                                        height: 56,
                                        decoration: const BoxDecoration(
                                          color: white,
                                          shape: BoxShape.circle,
                                        ),
                                        alignment: Alignment.center,
                                        // 图标的三角形本身已按视觉重心摆放，不再额外右移
                                        child: const Ico(
                                          'play',
                                          size: 24,
                                          color: darkInk,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Builder(
                                    builder: (ctx) => IconBtn(
                                      'more',
                                      size: BtnSize.m,
                                      onCover: true,
                                      onLightCover: pal.darkText,
                                      tip: context.l10n.actionMore,
                                      onTap: () {
                                        final box =
                                            ctx.findRenderObject() as RenderBox;
                                        showMenu(
                                          ctx,
                                          box.localToGlobal(
                                            Offset(0, box.size.height + 6),
                                          ),
                                          albumMenu(ctx, al),
                                        );
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 唱片架下面的「水柱」刻度（定稿 · 书脊时间轴，悬停样式 D）：
/// 隆起只跟着当前专辑；光标下那根水柱变成白 60% 的指针，上方写它对应的时间或专辑名。
class _Timeline extends StatefulWidget {
  const _Timeline({
    required this.positions,
    required this.current,
    required this.onPick,
    required this.hoverLabel,
    this.from = 2019,
    this.to = 2026,
    this.marks,
  });
  final List<double> positions;

  /// 刻度的起止（发行时间排序是年份，标题排序是专辑下标）。
  final double from, to;
  final int current;
  final ValueChanged<int> onPick;

  /// 指针上方的文字：参数是光标处的刻度值和离它最近的专辑。
  final String Function(double pos, int nearest) hoverLabel;

  /// 底部刻度文字；为空时按年份标。
  final List<TickMark>? marks;

  @override
  State<_Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<_Timeline> {
  double? _hx;
  double _lastHx = 0; // 离开后保留，指针淡出时还画在原处

  int _nearest(double pos) {
    var best = 0;
    var bd = double.infinity;
    for (var i = 0; i < widget.positions.length; i++) {
      final dd = (widget.positions[i] - pos).abs();
      if (dd < bd) {
        bd = dd;
        best = i;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final from = widget.from, to = widget.to;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40),
      child: LayoutBuilder(
        builder: (context, box) {
          final w = box.maxWidth;
          final span = (w - 3) / (to - from);
          final curX = (widget.positions[widget.current] - from) * span;
          // 指针吸附到最近的刻度
          final n = ((w - 3) / TicksPainter.step).floor();
          final hi = (_lastHx / TicksPainter.step).round().clamp(0, n);
          final hpos = from + hi * TicksPainter.step / span;
          return MouseRegion(
            cursor: SystemMouseCursors.click,
            onHover: (e) => setState(() => _hx = _lastHx = e.localPosition.dx),
            onExit: (_) => setState(() => _hx = null),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) =>
                  widget.onPick(_nearest(from + d.localPosition.dx / span)),
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: curX),
                duration: const Duration(milliseconds: 420),
                curve: Curves.easeOutCubic,
                builder: (_, cx, _) => TweenAnimationBuilder<double>(
                  tween: Tween(end: _hx != null ? 1 : 0),
                  duration: const Duration(milliseconds: 120),
                  curve: Curves.easeOut,
                  builder: (_, t, _) => CustomPaint(
                    size: Size(w, TicksPainter.height),
                    painter: TicksPainter(
                      curX: cx,
                      hover: hi,
                      hoverT: t,
                      hoverLabel: t > 0
                          ? widget.hoverLabel(hpos, _nearest(hpos))
                          : '',
                      from: from,
                      to: to,
                      marks: widget.marks,
                      ink: P.dark ? white : darkInk,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Bounded LRU cache of laid-out [TextPainter]s for the shelf/year tick rails.
///
/// Text layout is the dominant cost of both tick painters (dozens of labels,
/// re-shaped on every animation frame), and their inputs — text, weight and
/// color — repeat almost completely between frames and year picks. Keys carry
/// everything the layout depends on; font family, direction and the CJK weight
/// capping are app-wide constants, and painters here never inherit a text
/// scaler or locale from the tree.
class _TickTextCache {
  _TickTextCache(this.capacity);

  final int capacity;
  final _map =
      <
        (String, FontWeight, Color, double, double?, double?, int?, String?),
        TextPainter
      >{};

  TextPainter layout(
    String text,
    FontWeight weight,
    Color color, {
    double fontSize = 11,
    double? height,
    double? maxWidth,
    int? maxLines,
    String? ellipsis,
  }) {
    // Keyed by every layout input: text, weight, color, font size, line
    // height, width constraint, maxLines and ellipsis.
    final key = (
      text,
      weight,
      color,
      fontSize,
      height,
      maxWidth,
      maxLines,
      ellipsis,
    );
    final cached = _map.remove(key);
    if (cached != null) {
      _map[key] = cached;
      return cached;
    }
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: ts(fontSize, w: weight, h: height, c: color),
      ),
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: ellipsis,
    )..layout(maxWidth: maxWidth ?? double.infinity);
    TicksPainter.debugTextLayouts++;
    _map[key] = tp;
    if (_map.length > capacity) {
      _map.remove(_map.keys.first);
    }
    return tp;
  }
}

/// Content equality over a tick-mark list, for cache keys: the timeline
/// rebuilds its mark list on selection changes, so identity is not enough.
class _TickMarksKey {
  _TickMarksKey(this.marks) : hash = Object.hashAll(marks);

  final List<TickMark> marks;

  /// Precomputed: hashing 50+ mark records on every animation frame was
  /// itself a measurable slice of the frame budget.
  final int hash;

  @override
  bool operator ==(Object other) =>
      other is _TickMarksKey && listEquals(other.marks, marks);

  @override
  int get hashCode => hash;
}

/// Marks lists are built fresh per selection change and never mutated, so
/// one key instance can serve a whole animation run.
final _tickMarksKeys = Expando<_TickMarksKey>();

/// One placed tick label: the shared laid-out painter and its left edge.
typedef _PlacedTickLabel = ({TextPainter tp, double lx});

/// 刻度文字：[pos] 和时间轴的刻度值同一单位。
/// 放不下时先保留 [strong]，再按 [level] 从高到低，同级按先后。
typedef TickMark = ({double pos, String text, bool strong, int level});

/// 横向刻度。
class TicksPainter extends CustomPainter {
  TicksPainter({
    required this.curX,
    required this.from,
    required this.to,
    required this.ink,
    this.hover = -1,
    this.hoverT = 0,
    this.hoverLabel = '',
    this.marks,
  });
  final double curX, from, to, hoverT;
  final int hover;
  final String hoverLabel;
  final List<TickMark>? marks;
  final Color ink;

  static const step = 11.5;

  /// 和定稿 Shelf Timeline 一致（以水柱底边 [base] 为基准）：
  /// 悬停文字 0–12，三角形 12–18，留 6 的空隙，当前水柱 24–44，刻度文字从 54 开始。
  static const label = 12.0, arrow = 6.0, gap = 6.0, column = 20.0;
  static const base = label + arrow + gap + column, height = base + 24;

  /// Shared label cache: years repeat heavily across selection changes (only
  /// the strong year flips), so a small LRU covers a whole library timeline.
  static final _labels = _TickTextCache(192);

  /// Cache of the fully placed (collision-resolved) label row. Hits skip not
  /// only text layout but also the placement pass, which is what every
  /// animation frame used to pay. Keyed by width, range, ink, whether default
  /// marks are in use (they pin the first/last label to the edges) and mark
  /// content — everything placement depends on.
  static final _placedLabels =
      <
        (double, double, double, Color, bool, _TickMarksKey),
        List<_PlacedTickLabel>
      >{};

  /// How many [TextPainter]s the tick label caches have laid out in total;
  /// tests observe cache reuse through it.
  static int debugTextLayouts = 0;

  /// How many times the collision-placement pass has run; tests observe
  /// placement-cache reuse through it.
  static int debugPlacements = 0;

  List<_PlacedTickLabel> _placeLabels(double w) {
    final ms =
        marks ??
        [
          for (var y = from.ceil(); y <= to; y++)
            (pos: y.toDouble(), text: '$y', strong: false, level: 0),
        ];
    final marksKey = _tickMarksKeys[ms] ??= _TickMarksKey(ms);
    final key = (w, from, to, ink, marks != null, marksKey);
    final hit = _placedLabels.remove(key);
    if (hit != null) {
      return _placedLabels[key] = hit;
    }
    debugPlacements++;
    // 先排好每个文字的位置，再按优先级放，和已放的挤在一起就不画
    final laid = <(TickMark, TextPainter, double)>[];
    for (final (i, m) in ms.indexed) {
      final x = (m.pos - from) / (to - from) * (w - 3);
      final tp = _labels.layout(
        m.text,
        m.strong ? w700 : w600,
        ink.withValues(alpha: m.strong ? 1 : 0.4),
        height: 12 / 11,
      );
      var lx = x - tp.width / 2 + 1.5;
      if (marks == null && i == 0) lx = 0;
      if (marks == null && i == ms.length - 1) lx = w - tp.width;
      laid.add((m, tp, lx.clamp(0.0, math.max(0.0, w - tp.width)).toDouble()));
    }
    final order = [for (var i = 0; i < laid.length; i++) i]
      ..sort((a, b) {
        final x = laid[a].$1, y = laid[b].$1;
        if (x.strong != y.strong) return x.strong ? -1 : 1;
        if (x.level != y.level) return y.level - x.level;
        return a - b;
      });
    const minGap = 10.0;
    final placed = <(double, double)>[];
    final out = <_PlacedTickLabel>[];
    for (final k in order) {
      final (_, tp, lx) = laid[k];
      final rx = lx + tp.width;
      if (placed.any((p) => lx < p.$2 + minGap && rx > p.$1 - minGap)) {
        continue;
      }
      placed.add((lx, rx));
      out.add((tp: tp, lx: lx));
    }
    // Selection changes invalidate placement but barely change the labels;
    // a few entries cover rapid year picking and window resizing.
    _placedLabels[key] = out;
    while (_placedLabels.length > 8) {
      _placedLabels.remove(_placedLabels.keys.first);
    }
    return out;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final strong = Paint()..color = ink;
    final faded = Paint();
    // 当前位置吸附到最近的刻度，白色水柱、三角形和隆起都以它为准
    final n = ((w - 3) / step).floor();
    final ci = (curX / step).round().clamp(0, n);
    final cx = ci * step;
    for (var i = 0; i <= n; i++) {
      final x = i * step;
      final d = x - curX;
      var h = 5 + 15 * math.exp(-(d * d) / (2 * 34 * 34));
      var a = 0.28;
      if (i == hover && i != ci) {
        h += (20 - h) * hoverT;
        a += (0.6 - a) * hoverT;
      }
      canvas.drawRSuperellipse(
        RSuperellipse.fromRectAndRadius(
          Rect.fromLTWH(x, base - (i == ci ? 20 : h), 3, i == ci ? 20 : h),
          const Radius.circular(1.5),
        ),
        i == ci ? strong : (faded..color = ink.withValues(alpha: a)),
      );
    }
    // 三角形 10×6，尖端离当前水柱上沿留 [gap]
    const triTip = base - column - gap;
    final tri = Path()
      ..moveTo(cx - 3.5, triTip - arrow)
      ..lineTo(cx + 6.5, triTip - arrow)
      ..lineTo(cx + 1.5, triTip)
      ..close();
    canvas.drawPath(tri, strong);
    // 指针上方的时间 / 专辑名，写在三角形上面那一行
    if (hoverT > 0 && hover != ci && hoverLabel.isNotEmpty) {
      final tp = _labels.layout(
        hoverLabel,
        w600,
        ink.withValues(alpha: 0.9 * hoverT),
        height: 12 / 11,
        maxWidth: 240,
        maxLines: 1,
        ellipsis: '…',
      );
      final hx = hover * step + 1.5;
      final lx = (hx - tp.width / 2)
          .clamp(0.0, math.max(0.0, w - tp.width))
          .toDouble();
      tp.paint(canvas, Offset(lx, label - tp.height));
    }
    for (final p in _placeLabels(w)) {
      p.tp.paint(canvas, Offset(p.lx, base + 10));
    }
  }

  @override
  bool shouldRepaint(TicksPainter old) =>
      old.curX != curX ||
      old.hover != hover ||
      old.hoverT != hoverT ||
      old.hoverLabel != hoverLabel ||
      old.marks != marks ||
      old.ink != ink;
}

// ═════════════ 歌曲 ═════════════

const _songsTopPad = 28.0;
const _songsBottomPad = 200.0;
const _songRowH = 52.0;
const _firstMonthH = 36.0;
const _monthH = 58.0;

/// 歌曲筛选：标题、艺人、专辑里包含 [normalizedQuery]（已小写去空白）。
bool songMatchesQuery(Track t, String normalizedQuery) {
  if (normalizedQuery.isEmpty) return true;
  final haystack = '${t.title} ${t.artist} ${t.album}'.toLowerCase();
  return haystack.contains(normalizedQuery);
}

class _SongsBody extends StatefulWidget {
  const _SongsBody({
    required this.filter,
    required this.filterFocus,
    required this.listFocus,
    this.likedOnly = false,
  });
  final TextEditingController filter;
  final FocusNode filterFocus;
  final FocusNode listFocus;

  /// Liked tab: same list machinery over the library filtered by the liked set.
  final bool likedOnly;

  @override
  State<_SongsBody> createState() => _SongsBodyState();
}

class _SongsBodyState extends State<_SongsBody> {
  late final ScrollController _scroll;
  final _frac = ValueNotifier(0.0);
  double _maxExtent = 0;

  List<Track>? _sortedInput;
  LibrarySongSort? _sortedMode;
  bool? _sortedDescending;
  List<Track> _sorted = const [];
  List<Track>? _likedInput;
  List<Track> _likedFiltered = const [];
  List<Track>? _filteredInput;
  String? _filteredQuery;
  List<Track> _filtered = const [];
  late String _lastQuery;
  final _selection = <int>{};
  int? _cursor;
  int? _anchor;
  int? _lastTapIndex;
  DateTime? _lastTapAt;
  List<Track>? _selectionTracks;
  String? _selectionSource;
  List<Track> _visibleTracks = const [];
  List<Track> _visiblePlayable = const [];
  _SongRowsData? _visibleRowsData;
  bool _scrolling = false;

  void _setScrolling(bool v) {
    if (!mounted || _scrolling == v) return;
    setState(() => _scrolling = v);
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (n.depth != 0) return false;
    if (n is ScrollStartNotification) {
      _setScrolling(true);
    } else if (n is ScrollUpdateNotification) {
      if (!_scrolling) _setScrolling(true);
    } else if (n is ScrollEndNotification) {
      _setScrolling(false);
    }
    return false;
  }

  List<Track>? _rowsInput;
  LibrarySongSort? _rowsSort;
  bool? _rowsDescending;
  String? _rowsLocale;
  String? _rowsDay;
  _SongRowsData? _rowsData;

  String get _normalizedQuery => widget.filter.text.trim().toLowerCase();

  List<Track> _filteredFor(List<Track> sorted, String query) {
    if (query.isEmpty) return sorted;
    if (identical(sorted, _filteredInput) && query == _filteredQuery) {
      return _filtered;
    }
    _filteredInput = sorted;
    _filteredQuery = query;
    _filtered = List.unmodifiable([
      for (final t in sorted)
        if (songMatchesQuery(t, query)) t,
    ]);
    return _filtered;
  }

  String get _fromId => widget.likedOnly ? 'liked' : 'library';

  String _restorationKey(AppState app) => scrollRestoreKey([
    'library',
    app.sourceId,
    widget.likedOnly ? 'liked' : 'songs',
    'sort',
    app.songSort.name,
    app.songSortDescending ? 'desc' : 'asc',
    'vertical',
  ]);

  /// Liked tab filters the library by the persisted liked set. The filtered
  /// list keeps a stable identity while its contents are unchanged so the
  /// sorted/filtered caches above stay valid.
  List<Track> _likedTracksFor(List<Track> all, Set<String> liked) {
    if (!widget.likedOnly) return all;
    final next = <Track>[
      for (final t in all)
        if (liked.contains(t.key)) t,
    ];
    final prev = _likedFiltered;
    if (identical(all, _likedInput) && next.length == prev.length) {
      var same = true;
      for (var i = 0; i < next.length; i++) {
        if (!identical(next[i], prev[i])) {
          same = false;
          break;
        }
      }
      if (same) return prev;
    }
    _likedInput = all;
    return _likedFiltered = List.unmodifiable(next);
  }

  List<Track> _sortedFor(
    List<Track> input,
    LibrarySongSort mode,
    bool descending,
  ) {
    if (!identical(input, _sortedInput) ||
        mode != _sortedMode ||
        descending != _sortedDescending) {
      _sortedInput = input;
      _sortedMode = mode;
      _sortedDescending = descending;
      _sorted = List.unmodifiable(
        sortedLibraryTracks(input, mode, descending: descending),
      );
    }
    return _sorted;
  }

  /// Prepares the row model for the lazy song list. Its invalidation key is
  /// the immutable sorted track list identity, sort mode/direction, display
  /// locale, and local day (the added-date column is day-dependent).
  _SongRowsData _songRowsDataFor(
    List<Track> tracks,
    AppLocalizations l,
    LibrarySongSort sort,
    bool descending,
    Locale locale,
  ) {
    final now = DateTime.now();
    final day = '${now.year}-${now.month}-${now.day}';
    final localeKey = locale.toLanguageTag();
    final cached = _rowsData;
    if (cached != null &&
        identical(tracks, _rowsInput) &&
        sort == _rowsSort &&
        descending == _rowsDescending &&
        localeKey == _rowsLocale &&
        day == _rowsDay) {
      return cached;
    }

    final sections = _songSections(tracks, l, sort);
    // One per row: a section header or a song. There may be thousands of songs, so build on demand.
    final rows = <(_SongSectionEntry, SongRow?, int)>[];
    final sectionRows = <(int, _SongSectionEntry)>[];
    final rowStarts = <double>[];
    final rowEnds = <double>[];
    final rowOfSong = List<int>.filled(tracks.length, -1);
    var y = 0.0;
    for (final s in sections) {
      if (s.section.label.isNotEmpty) {
        final gap = rows.isEmpty ? 0 : 1;
        sectionRows.add((rows.length, s));
        rows.add((s, null, gap));
        rowStarts.add(y);
        y += gap == 0 ? _firstMonthH : _monthH;
        rowEnds.add(y);
      }
      for (final r in s.section.rows) {
        rows.add((s, r, 0));
        if (r.n - 1 >= 0 && r.n - 1 < rowOfSong.length) {
          rowOfSong[r.n - 1] = rows.length - 1;
        }
        rowStarts.add(y);
        y += _songRowH;
        rowEnds.add(y);
      }
    }
    final seconds = tracks.fold<int>(0, (a, t) => a + t.seconds);
    _rowsInput = tracks;
    _rowsSort = sort;
    _rowsDescending = descending;
    _rowsLocale = localeKey;
    _rowsDay = day;
    return _rowsData = _SongRowsData(
      rows: rows,
      sectionRows: sectionRows,
      rowStarts: rowStarts,
      rowEnds: rowEnds,
      totalHeight: y,
      totalSeconds: seconds,
      rowOfSong: rowOfSong,
    );
  }

  @override
  void initState() {
    super.initState();
    final app = context.appRead;
    _lastQuery = _normalizedQuery;
    widget.listFocus.addListener(_onListFocus);
    _scroll = RestoredScrollController(
      store: app.scrollMemory,
      restorationKey: _restorationKey(app),
    );
    _scroll.addListener(() {
      final max = _maxExtent > 0
          ? _maxExtent
          : _scroll.position.maxScrollExtent;
      _frac.value = max <= 0 ? 0 : (_scroll.offset / max).clamp(0.0, 1.0);
    });
  }

  void _onListFocus() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_SongsBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listFocus != widget.listFocus) {
      oldWidget.listFocus.removeListener(_onListFocus);
      widget.listFocus.addListener(_onListFocus);
    }
  }

  @override
  void dispose() {
    widget.listFocus.removeListener(_onListFocus);
    _scroll.dispose();
    _frac.dispose();
    super.dispose();
  }

  void _clearSelectionState() {
    _selection.clear();
    _cursor = null;
    _anchor = null;
    _lastTapIndex = null;
  }

  List<Track> _selectedPlayable(List<Track> tracks) => [
    for (var i = 0; i < tracks.length; i++)
      if (_selection.contains(i) && !(tracks[i].ref?.unavailable ?? false))
        tracks[i],
  ];

  void _handleRowTap(int index, Track track, VoidCallback onPlay) {
    final app = context.appRead;
    final keys = HardwareKeyboard.instance;
    final toggle = Platform.isMacOS
        ? keys.isMetaPressed
        : keys.isControlPressed;
    final range = keys.isShiftPressed;
    final now = DateTime.now();
    widget.listFocus.requestFocus();
    final last = _lastTapAt;
    if (!toggle &&
        !range &&
        _lastTapIndex == index &&
        _selection.contains(index) &&
        last != null &&
        now.difference(last) <= const Duration(milliseconds: 350)) {
      _lastTapIndex = null;
      if (!(track.ref?.unavailable ?? false)) {
        if (app.track.key == track.key) {
          app.togglePlay();
        } else {
          onPlay();
        }
      }
      return;
    }
    setState(() {
      if (toggle) {
        if (!_selection.add(index)) _selection.remove(index);
        _cursor = index;
        _anchor = index;
        _lastTapIndex = null;
      } else if (range) {
        final a = _anchor ?? index;
        _anchor = a;
        _selection
          ..clear()
          ..addAll([
            for (var i = math.min(a, index); i <= math.max(a, index); i++) i,
          ]);
        _cursor = index;
        _lastTapIndex = null;
      } else {
        _selection
          ..clear()
          ..add(index);
        _cursor = index;
        _anchor = index;
        _lastTapIndex = index;
        _lastTapAt = now;
      }
    });
  }

  void _scrollCursorIntoView(int songIndex) {
    final data = _visibleRowsData;
    if (data == null || !_scroll.hasClients) return;
    if (songIndex < 0 || songIndex >= data.rowOfSong.length) return;
    final rowIndex = data.rowOfSong[songIndex];
    if (rowIndex < 0 || rowIndex >= data.rowStarts.length) return;
    final pos = _scroll.position;
    if (!pos.hasContentDimensions) return;
    final top = _songsTopPad + data.rowStarts[rowIndex] - 8;
    final bottom = _songsTopPad + data.rowEnds[rowIndex] + 8;
    final viewTop = pos.pixels;
    final viewBottom = viewTop + pos.viewportDimension;
    double? target;
    if (top < viewTop) {
      target = top;
    } else if (bottom > viewBottom) {
      target = bottom - pos.viewportDimension;
    }
    if (target == null) return;
    final max = pos.maxScrollExtent;
    final clamped = target.clamp(0.0, max > 0 ? max : 0.0).toDouble();
    if ((clamped - pos.pixels).abs() < 0.5) return;
    _scroll.animateTo(
      clamped,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
    );
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (!widget.listFocus.hasFocus) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed ||
        keys.isMetaPressed ||
        keys.isAltPressed ||
        keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = e.logicalKey;
    final app = context.appRead;
    if (key == LogicalKeyboardKey.escape) {
      if (_selection.isNotEmpty) {
        setState(() {
          _selection.clear();
          _anchor = null;
          _lastTapIndex = null;
        });
        return KeyEventResult.handled;
      }
      if (_normalizedQuery.isNotEmpty) {
        widget.filter.clear();
        setState(() {});
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.enter) {
      final cur = _cursor;
      if (cur == null || cur < 0 || cur >= _visibleTracks.length) {
        return KeyEventResult.ignored;
      }
      final track = _visibleTracks[cur];
      if (!(track.ref?.unavailable ?? false)) {
        if (app.track.key == track.key) {
          app.togglePlay();
        } else {
          final start = _visiblePlayable.indexOf(track);
          if (start >= 0) {
            app.playList(_visiblePlayable, start: start, from: _fromId);
          }
        }
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final count = _visibleTracks.length;
    if (count == 0) return KeyEventResult.ignored;
    final pageRows =
        (_scroll.hasClients
                ? _scroll.position.viewportDimension / _songRowH
                : 10.0)
            .floor()
            .clamp(1, 100);
    final cur = _cursor;
    int? target;
    if (key == LogicalKeyboardKey.arrowDown) {
      target = cur == null ? 0 : cur + 1;
    } else if (key == LogicalKeyboardKey.arrowUp) {
      target = cur == null ? 0 : cur - 1;
    } else if (key == LogicalKeyboardKey.pageDown) {
      target = cur == null ? 0 : cur + pageRows;
    } else if (key == LogicalKeyboardKey.pageUp) {
      target = cur == null ? 0 : cur - pageRows;
    } else if (key == LogicalKeyboardKey.home) {
      target = 0;
    } else if (key == LogicalKeyboardKey.end) {
      target = count - 1;
    }
    if (target == null) return KeyEventResult.ignored;
    final next = target.clamp(0, count - 1);
    setState(() => _cursor = next);
    _scrollCursorIntoView(next);
    return KeyEventResult.handled;
  }

  List<String> _sortLabels(AppLocalizations l, AppState app) => [
    l.sortAddedTime,
    app.songSort == LibrarySongSort.title && app.songSortDescending
        ? l.sortTitleZA
        : l.sortTitleAZ,
    app.songSort == LibrarySongSort.artist && app.songSortDescending
        ? l.sortArtistZA
        : l.sortArtistAZ,
    app.songSort == LibrarySongSort.album && app.songSortDescending
        ? l.sortAlbumZA
        : l.sortAlbumAZ,
    app.songSort == LibrarySongSort.duration && app.songSortDescending
        ? l.sortDurationDesc
        : l.sortDurationAsc,
  ];

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    final lib = app.library;
    if (lib == null) return const SizedBox.shrink();
    if (lib.tracks.isEmpty &&
        lib.loading.contains('tracks') &&
        !lib.errors.containsKey('tracks')) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(40, 8, 40, 0),
            child: SizedBox(
              height: 40,
              child: Row(
                children: [
                  PlayPill(height: 40, enabled: false, onTap: () {}),
                  const SizedBox(width: 8),
                  SoftPill(
                    label: l.actionShuffle,
                    icon: 'shuffle',
                    enabled: false,
                    onTap: () {},
                  ),
                  const Spacer(),
                  TextTabs(
                    labels: _sortLabels(l, app),
                    selected: app.songSort.index,
                    onChanged: (i) =>
                        app.selectSongSort(LibrarySongSort.values[i]),
                  ),
                  const SizedBox(width: 16),
                  tx(l.stateLoading, 13, w: w600, c: P.faint),
                ],
              ),
            ),
          ),
          const Expanded(child: SongsSkeleton()),
        ],
      );
    }
    final empty = _emptyState(
      context,
      app,
      'tracks',
      lib.tracks.length,
      l.libraryNoSongs,
    );
    if (empty != null) return empty;
    final allTracks = _likedTracksFor(lib.tracks, app.liked);
    if (widget.likedOnly && allTracks.isEmpty) {
      if (lib.loading.contains('tracks')) {
        return _emptyAt(Notice(l.stateLoading));
      }
      return _emptyAt(
        EmptyMessage(
          title: l.libraryNoLiked,
          actions: [
            Btn(label: l.actionGoSearch, onTap: () => app.go('/search')),
          ],
        ),
      );
    }
    (_scroll as RestoredScrollController).retune(
      _restorationKey(app),
      restoreToken: '${allTracks.length}/${lib.loading.contains('tracks')}',
    );
    final query = _normalizedQuery;
    final queryChanged = query != _lastQuery;
    if (queryChanged) {
      _lastQuery = query;
      // Clear only jumps when the query becomes/changes to non-empty.
      if (query.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          _scroll.jumpTo(0);
        });
      }
    }
    final hasQuery = query.isNotEmpty;
    final sort = app.songSort;
    final descending = app.songSortDescending;
    final sorted = _sortedFor(allTracks, sort, descending);
    final tracks = _filteredFor(sorted, query);
    final sourceId = app.effectiveSourceId;
    if (queryChanged ||
        !identical(tracks, _selectionTracks) ||
        sourceId != _selectionSource) {
      _selectionTracks = tracks;
      _selectionSource = sourceId;
      _clearSelectionState();
    }
    final noMatch = hasQuery && tracks.isEmpty;
    final playable = [
      for (final track in tracks)
        if (!(track.ref?.unavailable ?? false)) track,
    ];
    final selectedPlayable = _selectedPlayable(tracks);
    final rowsData = _songRowsDataFor(
      tracks,
      l,
      sort,
      descending,
      Localizations.localeOf(context),
    );
    final rows = rowsData.rows;
    final rowStarts = rowsData.rowStarts;
    final rowEnds = rowsData.rowEnds;
    final rowsTotalH = rowsData.totalHeight;
    final seconds = rowsData.totalSeconds;
    _visibleTracks = tracks;
    _visiblePlayable = playable;
    _visibleRowsData = rowsData;
    String sectionLabel(_SongSectionEntry s) =>
        s.year == null || s.monthNum == null
        ? s.section.label
        : '${s.year}.${'${s.monthNum}'.padLeft(2, '0')}';
    int rowAtOffset(double scrollY) {
      var lo = 0, hi = rows.length - 1;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (_songsTopPad + rowEnds[mid] > scrollY) {
          hi = mid;
        } else {
          lo = mid + 1;
        }
      }
      return lo;
    }

    return Focus(
      focusNode: widget.listFocus,
      autofocus: true,
      onKeyEvent: _onKeyEvent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(40, 8, 40, 0),
            child: SizedBox(
              height: 40,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 120),
                transitionBuilder: (child, animation) =>
                    FadeTransition(opacity: animation, child: child),
                layoutBuilder: (cur, prev) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [...prev, ?cur],
                ),
                child: _selection.isEmpty
                    ? Row(
                        key: const ValueKey('songs-toolbar'),
                        children: [
                          PlayPill(
                            height: 40,
                            enabled: tracks.isNotEmpty,
                            onTap: () => app.playList(
                              playable,
                              from: _fromId,
                              shuffled: false,
                            ),
                          ),
                          const SizedBox(width: 8),
                          SoftPill(
                            label: l.actionShuffle,
                            icon: 'shuffle',
                            enabled: tracks.isNotEmpty,
                            onTap: () => app.playList(
                              playable,
                              from: _fromId,
                              shuffled: true,
                            ),
                          ),
                          const Spacer(),
                          TextTabs(
                            labels: [
                              l.sortAddedTime,
                              app.songSort == LibrarySongSort.title &&
                                      app.songSortDescending
                                  ? l.sortTitleZA
                                  : l.sortTitleAZ,
                              app.songSort == LibrarySongSort.artist &&
                                      app.songSortDescending
                                  ? l.sortArtistZA
                                  : l.sortArtistAZ,
                              app.songSort == LibrarySongSort.album &&
                                      app.songSortDescending
                                  ? l.sortAlbumZA
                                  : l.sortAlbumAZ,
                              app.songSort == LibrarySongSort.duration &&
                                      app.songSortDescending
                                  ? l.sortDurationDesc
                                  : l.sortDurationAsc,
                            ],
                            selected: app.songSort.index,
                            onChanged: (i) =>
                                app.selectSongSort(LibrarySongSort.values[i]),
                          ),
                          const SizedBox(width: 16),
                          tx(
                            hasQuery
                                ? l.countTracks(tracks.length)
                                : _hours(seconds, l),
                            13,
                            w: w600,
                            c: P.faint,
                          ),
                        ],
                      )
                    : Row(
                        key: const ValueKey('songs-bulk-bar'),
                        children: [
                          PlayPill(
                            label: l.actionPlaySelected,
                            height: 40,
                            enabled: selectedPlayable.isNotEmpty,
                            onTap: () {
                              if (selectedPlayable.isEmpty) return;
                              app.playList(
                                selectedPlayable,
                                from: _fromId,
                                shuffled: false,
                              );
                              setState(() {
                                _selection.clear();
                                _anchor = null;
                                _lastTapIndex = null;
                              });
                            },
                          ),
                          const SizedBox(width: 8),
                          SoftPill(
                            label: l.menuAddToQueue,
                            icon: 'queue',
                            enabled: selectedPlayable.isNotEmpty,
                            onTap: () {
                              if (selectedPlayable.isEmpty) return;
                              app.addAllToQueue(selectedPlayable);
                            },
                          ),
                          const SizedBox(width: 8),
                          SoftPill(
                            label: l.actionClear,
                            onTap: () => setState(() {
                              _selection.clear();
                              _anchor = null;
                              _lastTapIndex = null;
                            }),
                          ),
                          const Spacer(),
                          tx(
                            l.selectedCount(_selection.length),
                            13,
                            w: w600,
                            c: P.faint,
                          ),
                        ],
                      ),
              ),
            ),
          ),
          Expanded(
            child: noMatch
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(40, 16, 40, 0),
                    child: tx(
                      l.libraryNoMatch(widget.filter.text),
                      14,
                      w: w600,
                      c: P.faint,
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, box) {
                      final totalExtent =
                          _songsTopPad + rowsTotalH + _songsBottomPad;
                      final maxExtent = math.max(
                        0.0,
                        totalExtent - box.maxHeight,
                      );
                      _maxExtent = maxExtent;
                      final marks = <YearMark>[];
                      final seenMarks = <String>{};
                      for (final (i, s) in rowsData.sectionRows) {
                        final label = sort == LibrarySongSort.added
                            ? (s.year == null ? null : '${s.year}')
                            : s.section.label;
                        if (label == null ||
                            label.isEmpty ||
                            !seenMarks.add(label)) {
                          continue;
                        }
                        final target = i == 0
                            ? 0.0
                            : _songsTopPad + rowStarts[i];
                        final frac = maxExtent > 0
                            ? (target / maxExtent).clamp(0.0, 1.0)
                            : (rowsTotalH > 0
                                  ? (rowStarts[i] / rowsTotalH).clamp(0.0, 1.0)
                                  : 0.0);
                        marks.add((
                          label: label,
                          frac: frac,
                          hoverLabel: sectionLabel(s),
                        ));
                      }
                      return Stack(
                        children: [
                          NotificationListener<ScrollNotification>(
                            onNotification: _onScrollNotification,
                            child: ScrollEdgeFade(
                              child: ListView.builder(
                                controller: _scroll,
                                padding: const EdgeInsets.fromLTRB(
                                  32,
                                  _songsTopPad,
                                  94,
                                  _songsBottomPad,
                                ),
                                itemCount: rows.length,
                                itemExtentBuilder: (i, _) {
                                  final (_, r, gap) = rows[i];
                                  if (r != null) return _songRowH;
                                  return gap == 0 ? _firstMonthH : _monthH;
                                },
                                itemBuilder: (_, i) {
                                  final (s, r, gap) = rows[i];
                                  if (r == null) {
                                    return Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        8,
                                        gap == 0 ? 0 : 22,
                                        36,
                                        17,
                                      ),
                                      child: Row(
                                        children: [
                                          tx(
                                            s.section.label,
                                            12,
                                            w: w500,
                                            c: P.faint,
                                          ),
                                          const Spacer(),
                                          tx(
                                            s.section.count,
                                            12,
                                            w: w500,
                                            c: P.faint,
                                          ),
                                        ],
                                      ),
                                    );
                                  }
                                  final idx = r.n - 1;
                                  final track = tracks[idx];
                                  void playFrom() {
                                    final start = playable.indexOf(track);
                                    if (start < 0) return;
                                    app.playList(
                                      playable,
                                      start: start,
                                      from: _fromId,
                                    );
                                  }

                                  return FadeIn(
                                    delay: math.min(i, 12) * 25,
                                    child: _SongRowView(
                                      row: r,
                                      track: track,
                                      selected: _selection.contains(idx),
                                      cursor:
                                          _cursor == idx &&
                                          widget.listFocus.hasFocus,
                                      frozen: _scrolling,
                                      onTap: () =>
                                          _handleRowTap(idx, track, playFrom),
                                      onPlay: playFrom,
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                          Positioned(
                            right: 24,
                            top: 24,
                            child: ValueListenableBuilder(
                              valueListenable: _frac,
                              builder: (_, frac, _) => _YearScrubber(
                                frac: frac,
                                marks: marks,
                                labelAt: (f) {
                                  if (rows.isEmpty) return '';
                                  final scrollY = maxExtent > 0
                                      ? f * maxExtent
                                      : _songsTopPad + f * rowsTotalH;
                                  return sectionLabel(
                                    rows[rowAtOffset(scrollY)].$1,
                                  );
                                },
                                onPick: (f) {
                                  if (!_scroll.hasClients || maxExtent <= 0) {
                                    return;
                                  }
                                  _scroll.animateTo(
                                    (f * maxExtent).clamp(0.0, maxExtent),
                                    duration: const Duration(milliseconds: 420),
                                    curve: Curves.easeOutCubic,
                                  );
                                },
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

typedef _SongSectionEntry = ({SongSection section, int? year, int? monthNum});

class _SongRowsData {
  const _SongRowsData({
    required this.rows,
    required this.sectionRows,
    required this.rowStarts,
    required this.rowEnds,
    required this.totalHeight,
    required this.totalSeconds,
    required this.rowOfSong,
  });

  final List<(_SongSectionEntry, SongRow?, int)> rows;
  final List<(int, _SongSectionEntry)> sectionRows;
  final List<double> rowStarts;
  final List<double> rowEnds;
  final double totalHeight;
  final int totalSeconds;

  /// Visible song index (0-based) → index in [rows].
  final List<int> rowOfSong;
}

SongRow _songRow(int n, Track t) => SongRow(
  n,
  t.title,
  t.artist,
  t.album,
  addedText(t.added),
  t.dur,
  t.cover,
  contentRating: t.ref?.contentRating,
);

String _alphaKey(Track t, LibrarySongSort sort) => switch (sort) {
  LibrarySongSort.title => t.title,
  LibrarySongSort.artist => t.artist,
  LibrarySongSort.album => t.album,
  LibrarySongSort.added => '',
  LibrarySongSort.duration => '',
};

/// 按当前排序分组：按加入时间按月份分，按标题/艺人/专辑按首字母分；行号是在 [ts] 里的位置 + 1。
List<_SongSectionEntry> _songSections(
  List<Track> ts,
  AppLocalizations l,
  LibrarySongSort sort,
) {
  if (ts.isEmpty) return const [];
  if (sort == LibrarySongSort.duration) {
    return [
      (
        section: SongSection('', l.countTracks(ts.length), [
          for (final (i, t) in ts.indexed) _songRow(i + 1, t),
        ]),
        year: null,
        monthNum: null,
      ),
    ];
  }
  final out = <_SongSectionEntry>[];
  var label = '', rows = <SongRow>[];
  int? curYear, curMonth;
  void flush() {
    if (rows.isNotEmpty) {
      out.add((
        section: SongSection(label, l.countTracks(rows.length), rows),
        year: curYear,
        monthNum: curMonth,
      ));
    }
  }

  for (final (i, t) in ts.indexed) {
    final d = t.added;
    final lbl = sort == LibrarySongSort.added
        ? (d == null ? l.libraryEarlier : l.dateYearMonth(d.year, d.month))
        : sortInitial(_alphaKey(t, sort));
    if (lbl != label) {
      flush();
      label = lbl;
      curYear = sort == LibrarySongSort.added ? d?.year : null;
      curMonth = sort == LibrarySongSort.added ? d?.month : null;
      rows = [];
    }
    rows.add(_songRow(i + 1, t));
  }
  flush();
  return out;
}

/// 「加入时间」列的文字：今天、昨天、几天前、几月几日。
String addedText(DateTime? d) {
  if (d == null) return '';
  final now = DateTime.now();
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(d.year, d.month, d.day)).inDays;
  if (days <= 0) return L.timeToday;
  if (days == 1) return L.timeYesterday;
  if (days < 7) return L.timeDaysAgo(days);
  if (d.year == now.year) return L.dateMonthDay(d.month, d.day);
  return L.dateYearMonthDay(d.year, d.month, d.day);
}

String _hours(int seconds, AppLocalizations l) => seconds >= 3600
    ? l.durationHours((seconds / 3600).round())
    : l.durationMinutes((seconds / 60).round());

class _SongRowView extends StatelessWidget {
  const _SongRowView({
    required this.row,
    required this.track,
    required this.selected,
    required this.cursor,
    required this.frozen,
    required this.onTap,
    required this.onPlay,
  });
  final SongRow row;
  final Track track;
  final bool selected;
  final bool cursor;
  final bool frozen;
  final VoidCallback onTap;

  /// 从这首开始播放（整个列表进队列）。
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = row;
    final off = track.ref?.unavailable ?? false;
    final playing = app.track.key == track.key;
    final liked = app.liked.contains(track.key);
    void play() => playing ? app.togglePlay() : onPlay();
    return Tap(
      key: ValueKey('song-row-${row.n}-${track.key}'),
      onTap: onTap,
      onMenu: (p) => showMenu(context, p, trackMenu(context, track)),
      builder: (_, h, _) {
        final Color bg;
        if (selected && playing) {
          bg = P.hover;
        } else if (selected) {
          bg = P.raised;
        } else if (playing || h) {
          bg = P.surface;
        } else {
          bg = P.surface.withValues(alpha: 0);
        }
        final showMore = h || cursor || selected;
        return AnimatedContainer(
          duration: fast,
          height: 52,
          decoration: squircle(
            14,
            color: bg,
            side: cursor ? BorderSide(color: accent, width: 1) : null,
          ),
          child: Row(
            children: [
              RowIndex(
                n: s.n,
                hover: h && !off,
                current: playing,
                playing: app.playing,
                selected: selected,
                frozen: frozen,
                width: 48,
                align: Alignment.center,
                onTap: off ? null : play,
              ),
              Cover(
                s.cover,
                w: 40,
                h: 40,
                r: 8,
                fallbackText: s.album.isNotEmpty
                    ? s.album
                    : (s.title.isNotEmpty ? s.title : s.artist),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 456,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    RatedTitle(
                      s.title,
                      track.ref?.contentRating ?? s.contentRating,
                      style: ts(
                        15,
                        w: w700,
                        f: F.semi,
                        c: playing ? accent : (off ? P.faint : P.ink),
                      ),
                    ),
                    const SizedBox(height: 4),
                    LinkText(
                      joinLinks([artistLinks(app, track)]),
                      style: ts(13, w: w500, c: P.muted),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 300,
                child: LinkText(
                  albumLinks(app, track),
                  style: ts(13, w: w500, c: P.muted),
                ),
              ),
              Expanded(
                child: tx(s.added, 13, w: w500, c: P.faint),
              ),
              // 和专辑页一样：悬停出现爱心，已喜欢的歌常驻红心
              AnimatedOpacity(
                duration: fast,
                opacity: h || liked ? 1 : 0,
                child: HeartSmall(
                  liked: liked,
                  onTap: () => app.toggleLike(track),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 36,
                child: tx(
                  s.dur,
                  13,
                  w: w500,
                  c: P.faint,
                  tnum: true,
                  align: TextAlign.right,
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 28,
                height: 28,
                child: AnimatedOpacity(
                  duration: fast,
                  opacity: showMore ? 1 : 0,
                  child: IgnorePointer(
                    ignoring: !showMore,
                    child: Builder(
                      builder: (ctx) => Tap(
                        tip: context.l10n.actionMore,
                        onTap: () => menuBelow(ctx, trackMenu(context, track)),
                        builder: (_, ih, _) => Center(
                          child: Ico(
                            'more',
                            size: 16,
                            color: ih ? P.ink : P.muted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class HeartSmall extends StatelessWidget {
  const HeartSmall({
    super.key,
    required this.liked,
    required this.onTap,
    this.color,
  });
  final bool liked;
  final VoidCallback onTap;

  /// 未收藏时的颜色，默认 P.muted（专辑页传跟时长一样的颜色）
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Tap(
      tip: liked ? context.l10n.actionUnlike : context.l10n.actionLike,
      onTap: onTap,
      builder: (_, h, p) => SizedBox(
        width: 28,
        height: 28,
        child: Center(
          child: TweenAnimationBuilder<double>(
            key: ValueKey(liked),
            tween: Tween(begin: liked ? 1.4 : 0.8, end: 1),
            duration: const Duration(milliseconds: 400),
            curve: bouncy,
            builder: (_, sc, c) =>
                Transform.scale(scale: sc * (p ? 0.85 : 1), child: c),
            child: Ico(
              liked ? 'heart-filled' : 'heart',
              size: 16,
              color: liked ? dangerInk : (h ? P.ink : (color ?? P.muted)),
            ),
          ),
        ),
      ),
    );
  }
}

/// 歌曲列表右侧竖着的「水柱」刻度，跟专辑页下面那条是一套（悬停样式 D）：
/// 隆起只跟着当前位置；光标下那根水柱变成白 60% 的指针，左边写它对应的月份。
/// A year label on the Songs vertical scrubber rail, positioned at the
/// scroll fraction [frac] where that year's songs begin.
typedef YearMark = ({String label, double frac, String hoverLabel});

/// A laid-out year label on the Songs vertical rail.
typedef PlacedYearMark = ({YearMark mark, int tick, double top, double bottom});

/// 歌曲列表右侧竖着的「水柱」刻度，跟专辑页下面那条是一套（悬停样式 D）：
/// 隆起只跟着当前位置；光标下那根水柱变成白 60% 的指针，左边写它对应的月份。
class _YearScrubber extends StatefulWidget {
  const _YearScrubber({
    required this.frac,
    required this.onPick,
    this.marks = const [],
    this.labelAt,
  });
  final double frac;

  /// Year markers from newest to oldest, each carrying the scroll fraction
  /// where that year's songs begin.
  final List<YearMark> marks;
  final ValueChanged<double> onPick;

  /// 滚动位置 [0, 1] 处的时间，写在指针旁边。
  final String Function(double frac)? labelAt;

  @override
  State<_YearScrubber> createState() => _YearScrubberState();
}

class _YearScrubberState extends State<_YearScrubber> {
  Offset? _hoverPos;
  // Kept after leaving so the pointer is drawn in place while fading out
  Offset _lastPos = Offset.zero;
  late List<PlacedYearMark> _placed;

  @override
  void initState() {
    super.initState();
    _placed = YearTicksPainter.layoutMarks(widget.marks);
  }

  @override
  void didUpdateWidget(_YearScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.marks, widget.marks)) {
      _placed = YearTicksPainter.layoutMarks(widget.marks);
    }
  }

  ({int tick, double frac, YearMark? mark}) _resolve(Offset local) {
    if (local.dx >= YearTicksPainter.right) {
      for (final p in _placed) {
        if (local.dy >= p.top - 2 && local.dy <= p.bottom + 2) {
          return (tick: p.tick, frac: p.mark.frac, mark: p.mark);
        }
      }
    }
    final tick = ((local.dy - 1.5) / YearTicksPainter.step).round().clamp(
      0,
      YearTicksPainter.n - 1,
    );
    for (final p in _placed) {
      if (p.tick == tick) {
        return (tick: tick, frac: p.mark.frac, mark: p.mark);
      }
    }
    return (tick: tick, frac: YearTicksPainter.fracForTick(tick), mark: null);
  }

  @override
  Widget build(BuildContext context) {
    final cur = YearTicksPainter.tickForFrac(widget.frac);
    final resolved = _resolve(_lastPos);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onHover: (e) => setState(() => _hoverPos = _lastPos = e.localPosition),
      onExit: (_) => setState(() => _hoverPos = null),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) => widget.onPick(_resolve(d.localPosition).frac),
        onVerticalDragUpdate: (d) =>
            widget.onPick(YearTicksPainter.fracForY(d.localPosition.dy)),
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: _hoverPos != null ? 1 : 0),
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          builder: (_, t, _) => CustomPaint(
            size: const Size(44, YearTicksPainter.railHeight),
            painter: YearTicksPainter(
              cur: cur,
              hover: resolved.tick,
              hoverT: t,
              hoverLabel: t > 0
                  ? (resolved.mark?.hoverLabel ??
                        widget.labelAt?.call(
                          YearTicksPainter.fracForTick(resolved.tick),
                        ) ??
                        '')
                  : '',
              ink: P.dark ? white : darkInk,
              placedMarks: _placed,
            ),
          ),
        ),
      ),
    );
  }
}

class YearTicksPainter extends CustomPainter {
  YearTicksPainter({
    required this.cur,
    required this.ink,
    this.hover = -1,
    this.hoverT = 0,
    this.hoverLabel = '',
    this.placedMarks = const [],
  });
  final int cur, hover;
  final double hoverT;
  final String hoverLabel;
  final Color ink;
  final List<PlacedYearMark> placedMarks;

  static const n = 56;
  static const step = 9.786;
  static const railHeight = n * step;
  static const right = 20.0;
  static const _labelGap = 6.0;

  static int tickForFrac(double frac) =>
      (frac.clamp(0.0, 1.0) * (n - 1)).round().clamp(0, n - 1);

  static double yForTick(int tick) => tick * step + 1.5;

  static double fracForTick(int tick) =>
      n > 1 ? (tick / (n - 1)).clamp(0.0, 1.0) : 0.0;

  static double fracForY(double y) =>
      n > 1 ? ((y - 1.5) / ((n - 1) * step)).clamp(0.0, 1.0) : 0.0;

  /// Section labels repeat across scroll positions and rebuilds, so a small
  /// LRU covers all of them; [TicksPainter] has its own at font size 11.
  static final _yearLabels = _TickTextCache(192);

  static List<PlacedYearMark> layoutMarks(List<YearMark> marks) {
    final placed = <PlacedYearMark>[];
    for (final m in marks) {
      final tick = tickForFrac(m.frac);
      final cy = yForTick(tick);
      final tp = _yearLabels.layout(m.label, w600, white, fontSize: 10);
      final len = tp.width;
      final top = (cy - len / 2)
          .clamp(0.0, math.max(0.0, railHeight - len))
          .toDouble();
      final bottom = top + len;
      if (placed.any(
        (p) => top < p.bottom + _labelGap && bottom > p.top - _labelGap,
      )) {
        continue;
      }
      placed.add((mark: m, tick: tick, top: top, bottom: bottom));
    }
    return placed;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final strong = Paint()..color = ink;
    final peak = yForTick(cur);
    final faded = Paint();
    for (var i = 0; i < n; i++) {
      final y = i * step;
      final d = y + 1.5 - peak;
      var w = 5 + 12 * math.exp(-(d * d) / (2 * 26 * 26));
      var a = 0.28;
      if (i == cur) {
        w = 17;
        a = 1;
      } else if (i == hover) {
        w += (17 - w) * hoverT;
        a += (0.6 - a) * hoverT;
      }
      canvas.drawRSuperellipse(
        RSuperellipse.fromRectAndRadius(
          Rect.fromLTWH(right - w, y, w, 3),
          const Radius.circular(1.5),
        ),
        i == cur ? strong : (faded..color = ink.withValues(alpha: a)),
      );
    }
    final tri = Path()
      ..moveTo(right - 26, peak - 5)
      ..lineTo(right - 26, peak + 5)
      ..lineTo(right - 21, peak)
      ..close();
    canvas.drawPath(tri, strong);
    // 指针旁的时间，写在三角形那一列：右对齐、和水柱垂直居中
    if (hoverT > 0 && hover != cur && hoverLabel.isNotEmpty) {
      final tp = _yearLabels.layout(
        hoverLabel,
        w600,
        ink.withValues(alpha: 0.9 * hoverT),
        maxLines: 1,
      );
      tp.paint(
        canvas,
        Offset(right - 21 - tp.width, yForTick(hover) - tp.height / 2),
      );
    }
    for (final p in placedMarks) {
      final tp = _yearLabels.layout(
        p.mark.label,
        w600,
        ink.withValues(alpha: 0.4),
        fontSize: 10,
      );
      canvas.save();
      canvas.translate(33 + tp.height, p.top);
      canvas.rotate(math.pi / 2);
      tp.paint(canvas, Offset.zero);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(YearTicksPainter old) =>
      old.cur != cur ||
      old.hover != hover ||
      old.hoverT != hoverT ||
      old.hoverLabel != hoverLabel ||
      old.ink != ink ||
      !listEquals(old.placedMarks, placedMarks);
}

// ═════════════ 歌单 ═════════════

int _playlistTab = 0;

class _PlaylistTabs extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    return Row(
      children: [
        TextTabs(
          labels: [l.actionAll, l.libraryCreatedByMe, l.libraryCollected],
          selected: _playlistTab,
          onChanged: (i) => app.update(() => _playlistTab = i),
        ),
        if (app.effectiveSourceId == 'local') ...[
          const SizedBox(width: 16),
          Btn(
            key: const ValueKey('playlist-import-m3u'),
            label: l.menuImportM3u,
            icon: 'plus',
            size: BtnSize.s,
            onTap: () => importPlaylistM3u(context),
          ),
        ],
      ],
    );
  }
}

class _PlaylistsBody extends StatefulWidget {
  const _PlaylistsBody();

  @override
  State<_PlaylistsBody> createState() => _PlaylistsBodyState();
}

class _PlaylistsBodyState extends State<_PlaylistsBody> {
  final _controllers = <int, RestoredScrollController>{};

  RestoredScrollController _controllerFor(AppState app, int tab) =>
      _controllers.putIfAbsent(
        tab,
        () => RestoredScrollController(
          store: app.scrollMemory,
          restorationKey: scrollRestoreKey([
            'library',
            app.sourceId,
            'playlists',
            'filter',
            tab,
            'grid',
          ]),
        ),
      );

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    final lib = app.library;
    if (lib == null) return const SizedBox.shrink();
    final source = app.sourceId;
    final all = [
      for (final p in app.playlists)
        (
          card: PlaylistCard(
            p.id,
            p.name,
            p.mine
                ? (p.trackCount > 0
                      ? l.countTracks(p.trackCount)
                      : l.libraryCreatedByMe)
                : (p.owner.isEmpty ? l.libraryCollected : p.owner),
            p.imageUrl,
            p.mine,
          ),
          playlist: p,
        ),
    ];
    final empty = _emptyState(
      context,
      app,
      'playlists',
      all.length,
      l.libraryNoPlaylists,
    );
    if (empty != null) return empty;
    final list = all
        .where((e) => _playlistTab == 0 || (_playlistTab == 1) == e.card.mine)
        .toList();
    return LayoutBuilder(
      builder: (context, box) {
        final cw = ((box.maxWidth - 80 - 3 * 16) / 4).floorToDouble();
        final controller = _controllerFor(app, _playlistTab);
        controller.retune(
          controller.restorationKey,
          restoreToken: '${list.length}/${lib.loading.contains('playlists')}',
        );
        return AnimatedSwitcher(
          transitionBuilder: fadeOnly,
          duration: const Duration(milliseconds: 260),
          child: ScrollEdgeFade(
            key: ValueKey(_playlistTab),
            child: GridView.builder(
              controller: controller,
              padding: const EdgeInsets.fromLTRB(40, 8, 40, 120),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 4,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                childAspectRatio: cw / 314,
              ),
              itemCount: list.length,
              itemBuilder: (_, i) {
                final e = list[i];
                return FadeIn(
                  delay: math.min(i, 10) * 40,
                  dy: 16,
                  child: _PlaylistCardView(
                    card: e.card,
                    playlist: e.playlist,
                    source: source,
                    width: cw,
                    route: AppState.remoteRoute('playlist', source, e.card.id),
                    onPlay: () => app.playPlaylist(source, e.card.id),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

class _PlaylistCardView extends StatelessWidget {
  const _PlaylistCardView({
    required this.card,
    required this.playlist,
    required this.source,
    required this.width,
    required this.route,
    required this.onPlay,
  });
  final PlaylistCard card;
  final m.Playlist playlist;
  final String source;
  final double width;
  final String route;
  final Future<void> Function() onPlay;

  @override
  Widget build(BuildContext context) {
    final app = context.appRead;
    final p = card;
    return ListenableBuilder(
      listenable: CoverColors.instance,
      builder: (context, _) {
        // 卡片底色和文字颜色都从封面提取
        final pal = CoverColors.instance.peek(p.cover) ?? CoverPalette.fallback;
        final fg = pal.onCard;
        return Tap(
          onTap: () => app.go(route),
          onMenu: (pos) => showMenu(
            context,
            pos,
            remotePlaylistMenu(context, source, playlist, meta: p.meta),
          ),
          builder: (_, h, _) => AnimatedSlide(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            offset: Offset(0, h ? -6 / 314 : 0),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 240),
              width: width,
              height: 314,
              padding: const EdgeInsets.all(8),
              decoration: squircle(
                24,
                color: pal.card,
                shadows: [
                  BoxShadow(
                    color: ba(h ? 0.6 : 0),
                    blurRadius: 40,
                    offset: const Offset(0, 18),
                    spreadRadius: -10,
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(18),
                    child: SizedBox(
                      height: 206,
                      width: double.infinity,
                      child: AnimatedScale(
                        scale: h ? 1.04 : 1,
                        duration: const Duration(milliseconds: 400),
                        curve: Curves.easeOutCubic,
                        child: _art(p.cover, 48),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                tx(p.title, 20, w: w800, f: F.semi, c: fg),
                                const SizedBox(height: 6),
                                tx(
                                  p.meta,
                                  12,
                                  w: w600,
                                  c: fg.withValues(alpha: 0.7),
                                ),
                              ],
                            ),
                          ),
                          Tap(
                            tip: context.l10n.actionPlay,
                            onTap: onPlay,
                            builder: (_, hh, pp) => PressScale(
                              pressed: pp,
                              hover: hh,
                              up: 1.1,
                              child: Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  color: pal.darkText ? darkInk : white,
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: Ico(
                                  'play',
                                  size: 20,
                                  color: pal.darkText ? white : darkInk,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

// ═════════════ Artists: list ═════════════

class _ArtistsBody extends StatefulWidget {
  const _ArtistsBody();

  @override
  State<_ArtistsBody> createState() => _ArtistsBodyState();
}

class _ArtistsBodyState extends State<_ArtistsBody> {
  late final ScrollController _scroll;

  String _restorationKey(AppState app) =>
      scrollRestoreKey(['library', app.sourceId, 'artists', 'list']);

  /// Rows are keyed so a re-sorted or refreshed list moves a row with its artist
  /// instead of rebinding the row (and its image) to a different artist.
  static String _key(LibraryArtist a) => a.id.isNotEmpty ? a.id : a.name;

  /// Real avatars for artists whose list cover fell back to a track/album cover.
  /// The artist page behind each lookup is cached, so a row is fetched once, not
  /// on every visit. Concurrent requests are bounded so fast scrolling does not
  /// flood the source with artist-detail requests.
  static const _maxAvatarRequests = 4;
  final _avatars = <String, String>{};
  final _avatarLoading = <String>{};
  final _avatarQueue = <(String, DataReq<m.ArtistPage>)>[];

  String _coverOf(AppState app, LibraryArtist a) {
    if (a.hasAvatar || a.id.isEmpty) return a.cover;
    final source = app.sources[app.sourceId];
    if (source == null || !source.can(Op.artist)) return a.cover;
    final key = '${app.sourceId}/${a.id}';
    final cached = _avatars[key];
    if (cached != null) return cached.isNotEmpty ? cached : a.cover;
    final req = DataReq.artist(app.sourceId, a.id);
    final peeked = app.peekData(req);
    if (peeked != null) {
      final url = peeked.artist.imageUrl;
      _avatars[key] = url;
      return url.isNotEmpty ? url : a.cover;
    }
    if (_avatarLoading.contains(key) ||
        _avatarQueue.any((entry) => entry.$1 == key)) {
      return a.cover;
    }
    _avatarQueue.add((key, req));
    scheduleMicrotask(_drainAvatars);
    return a.cover;
  }

  void _drainAvatars() {
    if (!mounted) {
      _avatarQueue.clear();
      return;
    }
    final app = context.appRead;
    while (_avatarLoading.length < _maxAvatarRequests &&
        _avatarQueue.isNotEmpty) {
      final (key, req) = _avatarQueue.removeAt(0);
      _avatarLoading.add(key);
      unawaited(() async {
        try {
          final page = await app.getData(req);
          if (!mounted) return;
          setState(() => _avatars[key] = page.artist.imageUrl);
        } catch (_) {
          _avatars[key] = '';
        } finally {
          _avatarLoading.remove(key);
          if (mounted) _drainAvatars();
        }
      }());
    }
  }

  @override
  void initState() {
    super.initState();
    final app = context.appRead;
    _scroll = RestoredScrollController(
      store: app.scrollMemory,
      restorationKey: _restorationKey(app),
    );
  }

  @override
  void dispose() {
    _avatarQueue.clear();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final lib = app.library;
    if (lib == null) return const SizedBox.shrink();
    final empty = _emptyState(
      context,
      app,
      'artists',
      lib.artists.length,
      context.l10n.libraryNoArtists,
    );
    if (empty != null) return empty;
    final artists = lib.artists;
    (_scroll as RestoredScrollController).retune(
      _restorationKey(app),
      restoreToken: artists.length,
    );
    final indexOfKey = {for (final (i, a) in artists.indexed) _key(a): i};
    return ScrollEdgeFade(
      child: ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(32, 16, 122, 200),
        itemCount: artists.length,
        itemExtent: 56,
        findChildIndexCallback: (key) =>
            key is ValueKey<String> ? indexOfKey[key.value] : null,
        itemBuilder: (context, i) {
          final a = artists[i];
          final subtitle = a.weight <= 0
              ? ''
              : lib.tracks.isEmpty
              ? context.l10n.countAlbums(a.weight)
              : context.l10n.countSongs(a.weight);
          return _ArtistRowView(
            key: ValueKey(_key(a)),
            artist: a,
            cover: _coverOf(app, a),
            subtitle: subtitle,
            selected: a.name == app.track.artist,
          );
        },
      ),
    );
  }
}

/// One artist in the library list: round cover, name, song or album count; opens the artist page.
class _ArtistRowView extends StatelessWidget {
  const _ArtistRowView({
    super.key,
    required this.artist,
    required this.cover,
    required this.subtitle,
    required this.selected,
  });
  final LibraryArtist artist;

  /// The avatar or fallback cover to show (see _ArtistsBodyState._coverOf).
  final String cover;
  final String subtitle;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final route = artist.route;
    return Tap(
      onTap: route.isEmpty ? null : () => context.appRead.go(route),
      onMenu: (pos) => showMenu(
        context,
        pos,
        remoteArtistMenu(
          context,
          context.appRead.sourceId,
          id: artist.id,
          name: artist.name,
          cover: cover,
          subtitle: subtitle,
          route: route,
        ),
      ),
      builder: (_, h, p) => AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: squircle(
          14,
          color: h || selected ? P.surface : P.surface.withValues(alpha: 0),
        ),
        child: Row(
          children: [
            PressScale(
              pressed: p,
              hover: h,
              up: 1.06,
              child: SizedBox(
                width: 44,
                height: 44,
                child: ClipOval(child: _art(cover, 18)),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  tx(
                    artist.name,
                    15,
                    w: w700,
                    f: F.semi,
                    c: selected ? accent : P.ink,
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    tx(subtitle, 13, w: w500, c: P.muted),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 封面；没有封面时是一块带音符的底色。
Widget _art(String cover, double icon) {
  Widget placeholder() => ColoredBox(
    color: P.dark ? wa(0.08) : ba(0.06),
    child: Center(
      child: Ico('music', size: icon, color: P.faint),
    ),
  );
  if (cover.isEmpty) return placeholder();
  return LayoutBuilder(
    builder: (context, box) {
      final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2;
      final w = box.maxWidth.isFinite && box.maxWidth > 0
          ? (box.maxWidth * dpr).ceil()
          : null;
      final h = box.maxHeight.isFinite && box.maxHeight > 0
          ? (box.maxHeight * dpr).ceil()
          : null;
      return Image(
        image: ResizeImage.resizeIfNeeded(
          w,
          w == null ? h : null,
          coverImage(
            cover,
            px: w == null || h == null ? w ?? h : math.max(w, h),
          ),
        ),
        width: box.maxWidth.isFinite ? box.maxWidth : null,
        height: box.maxHeight.isFinite ? box.maxHeight : null,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        // Lists recycle rows: gapless playback would keep the previous row's cover on screen
        // until the new one finishes downloading, which reads as the wrong artist's artwork.
        gaplessPlayback: false,
        frameBuilder: (_, child, frame, _) =>
            frame == null ? placeholder() : child,
        errorBuilder: (_, _, _) => placeholder(),
      );
    },
  );
}
